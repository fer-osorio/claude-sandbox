#!/usr/bin/env bash
# dns-probe.sh — does the resolver of an internal Podman network forward
# external names? Evidence for #205; see
# docs/designs/0200-egress-only-through-the-proxy.md §Host checks.
#
# Sends the query S-12 sends, read from tests/test_squid_isolation.bats, from
# a client on a throwaway internal network, and the same query from a client
# on a throwaway plain bridge as a positive control. Touches neither
# claude-net nor claude-egress; both throwaway networks are removed on exit.
#
# Usage:
#   ./diagnostics/dns-probe.sh [output-file]
#
# Runs from any directory. The report is printed and written to output-file,
# by default dns-probe-<os>-<UTC timestamp>.txt in the current directory
# (ignored by .gitignore).
#
# Environment (prefixed: WSL sets NAME to the machine's hostname):
#   PROBE_ENGINE  container engine (default: podman)
#   PROBE_IMAGE   client image     (default: claude-base:latest)
#   PROBE_NAME    name to resolve  (default: docs.rs)
#   PROBE_RUNS    query rounds     (default: 3)
#
# Exit status: 0 not forwarded, 1 forwarded, 2 inconclusive, 3 harness error.
#
# An operator-run diagnostic, never part of `bats tests/`.

set -uo pipefail

ENGINE="${PROBE_ENGINE:-podman}"
IMAGE="${PROBE_IMAGE:-claude-base:latest}"
QNAME="${PROBE_NAME:-docs.rs}"
RUNS="${PROBE_RUNS:-3}"
# The repository root: this script lives one level below it, in diagnostics/.
SANDBOX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BATS_FILE="${SANDBOX_DIR}/tests/test_squid_isolation.bats"

tag="$$"
int_net="probe-int-net-${tag}"
ctl_net="probe-ctl-net-${tag}"
int_ctr="probe-int-${tag}"
ctl_ctr="probe-ctl-${tag}"
created=()

os_id="$(. /etc/os-release 2>/dev/null && echo "${ID:-os}-${VERSION_ID:-unknown}")"
out="${1:-dns-probe-${os_id}-$(date -u +%Y%m%dT%H%M%SZ).txt}"
exec > >(tee -a "$out") 2>&1

die() { echo "HARNESS ERROR: $*"; exit 3; }

cleanup() {
    "$ENGINE" rm -f "$int_ctr" "$ctl_ctr" > /dev/null 2>&1
    local n
    for n in "${created[@]}"; do "$ENGINE" network rm "$n" > /dev/null 2>&1; done
}
trap cleanup EXIT

helper_version() {
    local p
    p="$(command -v "$1" 2>/dev/null \
         || ls /usr/lib/podman/"$1" /usr/libexec/podman/"$1" 2>/dev/null | head -1)"
    if [ -n "$p" ]; then "$p" --version 2>&1 | head -1; else echo "$1: not found"; fi
}

# The answer count S-12 prints: a number, or "none" on no reply. Anything
# else (a traceback, an empty string) is a harness error, not a result.
is_count() { [[ "$1" =~ ^([0-9]+|none)$ ]]; }
answered() { [ "$1" != none ] && [ "$1" -ge 1 ]; }

# ---- Context ---------------------------------------------------------------
echo "# DNS probe for #200 — $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "os:          $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")"
echo "kernel:      $(uname -r)"
echo "engine:      $("$ENGINE" --version 2>&1 | head -1)"
echo "aardvark:    $(helper_version aardvark-dns)"
echo "netavark:    $(helper_version netavark)"
echo "repo:        $(git -C "$SANDBOX_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?') @ $(git -C "$SANDBOX_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"
echo "image:       ${IMAGE}"
echo "name:        ${QNAME}"
echo "runs:        ${RUNS}"
echo

# ---- Preconditions ---------------------------------------------------------
[ -f "$BATS_FILE" ] || die "$BATS_FILE not found"
query="$(sed -n '/^_S_DNS_QUERY=/,/^'"'"'$/p' "$BATS_FILE" | sed '1d;$d')"
[[ "$query" == *"sendto"* ]] || die "could not extract _S_DNS_QUERY from $BATS_FILE"
[[ "$QNAME" == *.* ]] || die "PROBE_NAME '${QNAME}' is a single label; use an external FQDN"
"$ENGINE" image exists "$IMAGE" || die "image $IMAGE not found (./build.sh base)"

# ---- Setup -----------------------------------------------------------------
"$ENGINE" network create --internal "$int_net" > /dev/null || die "network create $int_net"
created+=("$int_net")
"$ENGINE" network create "$ctl_net" > /dev/null || die "network create $ctl_net"
created+=("$ctl_net")
echo "internal net Internal=$("$ENGINE" network inspect "$int_net" --format '{{.Internal}}')"
echo "control  net Internal=$("$ENGINE" network inspect "$ctl_net" --format '{{.Internal}}')"

# --entrypoint sleep: the image's entrypoint logs to stdout, which would mix
# into every captured value. exec, as S-12 does, never runs it.
"$ENGINE" run -d --name "$int_ctr" --network "$int_net" --entrypoint sleep "$IMAGE" 600 > /dev/null \
    || die "run $int_ctr"
"$ENGINE" run -d --name "$ctl_ctr" --network "$ctl_net" --entrypoint sleep "$IMAGE" 600 > /dev/null \
    || die "run $ctl_ctr"

nameserver() { "$ENGINE" exec "$1" awk '/^nameserver/ { print $2; exit }' /etc/resolv.conf; }
int_ns="$(nameserver "$int_ctr")"
ctl_ns="$(nameserver "$ctl_ctr")"
ip_re='^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
[[ "$int_ns" =~ $ip_re ]] || die "internal nameserver is not an IPv4 address: '${int_ns}'"
[[ "$ctl_ns" =~ $ip_re ]] || die "control nameserver is not an IPv4 address: '${ctl_ns}'"
echo "internal nameserver: ${int_ns}"
echo "control  nameserver: ${ctl_ns}"
echo

# ---- Probe -----------------------------------------------------------------
valid=0       # rounds whose positive control answered
forwarded=0   # rounds in which the internal resolver answered
anomaly=0     # rounds where getent resolved the name with no resolver answer
printf '%-6s %-10s %-10s %s\n' round control internal getent
for i in $(seq 1 "$RUNS"); do
    ctl="$("$ENGINE" exec "$ctl_ctr" python3 -c "$query" "$ctl_ns" "$QNAME" 2>&1)"
    int="$("$ENGINE" exec "$int_ctr" python3 -c "$query" "$int_ns" "$QNAME" 2>&1)"
    gout="$("$ENGINE" exec "$int_ctr" getent hosts "$QNAME" 2>&1)"
    gexit=$?
    is_count "$ctl" || die "control query output: ${ctl}"
    is_count "$int" || die "internal query output: ${int}"
    printf '%-6s %-10s %-10s exit=%s %s\n' "$i" "$ctl" "$int" "$gexit" "${gout//$'\n'/; }"
    answered "$ctl" && valid=$((valid + 1))
    # An answer is positive evidence even when the control failed.
    answered "$int" && forwarded=$((forwarded + 1))
    if [ "$gexit" -eq 0 ] && ! answered "$int"; then anomaly=$((anomaly + 1)); fi
done
echo

# ---- Verdict ---------------------------------------------------------------
if [ "$anomaly" -gt 0 ]; then
    echo "NOTE: getent resolved ${QNAME} inside the internal network in ${anomaly} round(s)"
    echo "although the resolver gave no answer: a source other than DNS (e.g. /etc/hosts)"
    echo "or another nameserver answered. Inspect before trusting the verdict."
    echo
fi
if [ "$forwarded" -gt 0 ]; then
    echo "VERDICT: FORWARDED — the internal resolver answered ${QNAME} in ${forwarded} round(s)."
    echo "DNS reaches outside an internal network on this stack."
    exit 1
elif [ "$valid" -eq 0 ]; then
    echo "VERDICT: INCONCLUSIVE — the control resolver never answered; upstream DNS"
    echo "was not working, so silence from the internal resolver proves nothing. Retry."
    exit 2
else
    echo "VERDICT: NOT FORWARDED — no answer from the internal resolver in ${valid} round(s)"
    echo "where the control resolver answered."
    exit 0
fi
