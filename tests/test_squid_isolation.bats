#!/usr/bin/env bats
# test_squid_isolation.bats — Group 3: Squid Egress Enforcement (SDD §4.3)
#
# Slow tier. Builds a test-tagged Squid image and runs it as a sibling
# container, as start.sh does: started on the shared claude-egress (never
# deleted, per SDD §5), then connected to an internal network of its own that
# its clients are on (#200, #175). All allowed requests and the one blocked request are made
# in setup_file() so every assertion reads the same accumulated access
# log. State crosses the setup_file/test/teardown_file process boundary
# via BATS_FILE_TMPDIR, since each of those runs in its own subshell.
#
# Requests are retried until the log carries a terminal status for the
# host — see proxy_request() and issue #160.
#
# What is verified, stated precisely because the retry does not fire on the
# operator's host at all (0 of 64 requests failed over 8 runs, recorded on
# #160): proxy_request's control flow was exercised against a stubbed
# engine — terminal on attempt 1 (0 retries), terminal on attempt 3 (2
# retries), and never terminal (returns non-zero after exactly
# _S_MAX_ATTEMPTS requests) — along with _s_terminal's treatment of
# NONE_NONE/500, an unknown status and a host with no line as non-terminal.
#
# What is not verified: any of it against a real proxy under the failure
# this exists to absorb. That needs a hosted runner, and it is the
# container tier's step 7 (#101). Until then the attempt bound of three is
# a guess with no sample behind it, which is why it is overridable and why
# the retry count is reported.
#
# What the failure is remains open. Three spike runs on ubuntu-latest
# failed 3, 2 and 0 of 8 requests, so it is intermittent rather than
# constant. A direct probe found container-side libc resolution only ~1.4%
# lossy there (1 of 70 lookups), which does not account for the request
# failure rate — and Squid resolves through its own internal client, not
# libc, so that figure is a lower bound on what Squid sees rather than a
# measurement of it. The diagnostic below exists to close that gap on the
# next occurrence instead of inferring it.
#
# S-4/S-5 cover the docs.anthropic.com / code.claude.com Reference-tier
# additions from issue #32. S-6 covers the dstdom_regex mintcdn.com CDN
# exception added alongside them, curling the bare mintcdn.com apex —
# Mintlify's own CSP configuration docs list plain "mintcdn.com" (not
# just "*.mintcdn.com") as required for img-src/connect-src, confirming
# it's a directly-addressable host and not merely a wildcard zone.
#
# S-10 covers doc.rust-lang.org, and S-11 the crates.io hosts by letting
# cargo fetch a crate, both from issue #199.
#
# S-13 to S-18 cover the six hosts from issue #175
# (docs/designs/0175-local-squid-allowlist.md, Decision 6). Like S-7 to S-9
# they assert that the policy allows the host, not that the site returns the
# page asked for: pmc.ncbi.nlm.nih.gov may answer with a browser check.
#
# S-19 covers the separation between sessions (#175, Decision 4): a second
# proxy and client on a second network, which the first client cannot use.
#
# S-20 covers the local allowlist (#175, Decision 3): the second proxy has
# docs.rs mounted as a local host, as start.sh would, and the first does not.
#
# S-12 covers the route around the proxy (#200,
# docs/designs/0200-egress-only-through-the-proxy.md): from a session image
# on a session network, no direct connection and no external DNS answer. Its
# positive control runs the same probes from claude-egress, so a runner with
# no internet fails S-12 as inconclusive instead of passing it.
#
# S-7/S-8/S-9 cover the planning-research tier from issue #91 —
# arxiv.org, datatracker.ietf.org and www.rfc-editor.org, the
# primary/technical sources swe-prior-art-research retrieves from. They
# assert reachability only. Nothing here asserts that the deliberately
# excluded UGC and paywalled domains stay excluded; S-2 covers that
# generically via the default-deny policy, so a future entry added to
# squid.conf by mistake would not fail this suite.
#
# Requires a squid/ directory (Dockerfile + squid.conf) at the repository
# root. That directory is committed: it landed in
# 9269ddb, the commit Change 15 of docs/claude-code-security-plan.md
# records as closing the gap where Layer 4 of the five-layer defense was
# documentation only. So this suite builds claude-squid:test from the
# tracked config — the same file a real session's proxy runs on, which is
# what makes S-1..S-9 assertions about the shipped policy rather than
# about a local copy of it.
#
# The existence check in setup_file() stays, and its job is narrower than
# it looks: if squid/ is missing or incomplete, setup fails loudly instead
# of letting the whole group skip and report green. SDD §8 step 6 records
# the transition — before squid/ was committed, failing at setup_file()
# was the designed behaviour rather than a defect.
#
# The curl helper image is pinned to docker.io/curlimages/curl:latest,
# fully qualified — an unqualified curlimages/curl:latest depends on
# the operator's podman unqualified-search-registries order and can
# silently resolve to a registry that doesn't carry the image (e.g.
# registry.fedoraproject.org), failing every request in setup_file()
# before any of them reach the proxy at all.

# Negative-controlled on a hosted runner on 2026-10-20 (#101 step 7), in
# runs 39501749415 and 39503913002, dispatched on throwaway probe branches.
# Each probe was one commit and none was merged:
#   - docs.anthropic.com removed from squid.conf's allowlist -> S-4
#     reported TCP_DENIED/403 for it, answered in 0 ms with no lookup.
#     Observed in the second run.
#   - example.com added to the allowlist was tried first and proved
#     nothing. Allowing it makes Squid resolve it, the resolution failed,
#     and S-2 failed through _s_require_answered instead of on the policy.
#     A probe of an allow rule needs a working resolver; one of a deny
#     needs none, which is why the second run used one.
#   - Both runs also failed hosts through the harness (6 of 8, then 3 of 8)
#     and reported each one on its own test, with setup's diagnosis. That
#     is the first runner observation of the per-host path. Every
#     unanswered host showed the same shape: a first attempt of 36-40s, then
#     retries answered in 0 ms. That is Squid's negative DNS cache, so the
#     retry cannot help this failure mode. cache.log at default
#     debug_options carried no resolver line.
# S-1, S-2 and S-5 to S-9 have not been seen failing on the policy.
#
# Every assertion in this file needs a container engine, a built image,
# or both, which is what the tag selects on — not speed. See #101 and
# docs/designs/0101-container-test-tier-in-ci.md.
# bats file_tags=container

load 'lib/engine'

SANDBOX_DIR="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
SQUID_DIR="${SANDBOX_DIR}/squid"

setup_file() {
    engine_available || {
        echo "engine '${ENGINE}' is unreachable — is the daemon running?" >&2
        return 1
    }

    if [ ! -f "${SQUID_DIR}/Dockerfile" ] || [ ! -f "${SQUID_DIR}/squid.conf" ]; then
        echo "squid/ not found at ${SQUID_DIR} — create it first per" >&2
        echo "docs/squid-proxy-guide.md Part 3, Steps 1-2 (squid.conf + Dockerfile)" >&2
        return 1
    fi

    engine_ensure_egress
    # One internal network per session, as start.sh creates them. The second
    # is S-19's other session.
    local net="test-claude-net-$$" other_net="test-claude-net-other-$$" n
    for n in "$net" "$other_net"; do
        engine_network create --internal "$n" >&2
        echo "$n" >> "${BATS_FILE_TMPDIR}/networks"
    done
    engine_build -t claude-squid:test "$SQUID_DIR" >&2

    proxy_name="test-claude-squid-$$"
    engine_run -d --name "$proxy_name" --network claude-egress claude-squid:test >&2
    echo "$proxy_name" > "${BATS_FILE_TMPDIR}/proxy_name"
    engine_network connect "$net" "$proxy_name" >&2

    # S-20's local host, mounted with start.sh's flags. The first proxy runs
    # on the image's empty file, as a session without local hosts does.
    other_proxy_name="test-claude-squid-other-$$"
    local relabel_arg=""
    [ "$ENGINE" = "podman" ] && relabel_arg=",relabel=shared"
    echo "docs.rs" > "${BATS_FILE_TMPDIR}/local-allowlist"
    chmod 0644 "${BATS_FILE_TMPDIR}/local-allowlist"
    engine_run -d --name "$other_proxy_name" --network claude-egress \
        --mount "type=bind,source=${BATS_FILE_TMPDIR}/local-allowlist,target=/etc/squid/local-allowlist,readonly${relabel_arg}" \
        claude-squid:test >&2
    echo "$other_proxy_name" > "${BATS_FILE_TMPDIR}/other_proxy_name"
    engine_network connect "$other_net" "$other_proxy_name" >&2

    # One client for every request, as a real session has one long-lived
    # client container. A container starting makes aardvark-dns
    # 1.4.0 drop queries for several seconds (#101 probe run 39638126824:
    # 10 of 20 lookups lost one or two tries with a container starting, 0 of
    # 20 without). The harness used to start a fresh curl container per
    # request, so Squid's lookup for that request landed in the window it
    # had just opened. Losing all three of Squid's tries is the 39.7s
    # NONE_NONE/500, after which the retry is answered from Squid's negative
    # cache.
    client_name="test-claude-squid-client-$$"
    engine_run -d --name "$client_name" --network "$net" \
        --env HTTPS_PROXY="http://${proxy_name}:3128" \
        docker.io/curlimages/curl:latest sleep 86400 >&2
    echo "$client_name" > "${BATS_FILE_TMPDIR}/client_name"
    other_client_name="test-claude-squid-other-client-$$"
    engine_run -d --name "$other_client_name" --network "$other_net" \
        docker.io/curlimages/curl:latest sleep 86400 >&2
    echo "$other_client_name" > "${BATS_FILE_TMPDIR}/other_client_name"

    # S-11's client, started here rather than in the test for the same
    # reason: a container starting inside the test would open the
    # aardvark-dns window just before cargo's first lookup. A missing image
    # fails S-11 alone, not every test in the file.
    if engine_inspect claude-rust > /dev/null 2>&1; then
        rust_client_name="test-claude-squid-rust-$$"
        engine_run -d --name "$rust_client_name" --network "$net" \
            --env HTTP_PROXY="http://${proxy_name}:3128" \
            --env HTTPS_PROXY="http://${proxy_name}:3128" \
            --env NO_PROXY="localhost,127.0.0.1" \
            --cap-drop=ALL --security-opt=no-new-privileges \
            claude-rust sleep 86400 >&2
        echo "$rust_client_name" > "${BATS_FILE_TMPDIR}/rust_client_name"
    fi

    # S-12's two clients, started here for the same reason. The session
    # client is the session image with start.sh's flags, on the session's
    # network; the control client sits on claude-egress, where the direct
    # route must work for S-12's negative result to mean anything.
    if engine_inspect claude-base > /dev/null 2>&1; then
        session_client_name="test-claude-squid-session-$$"
        engine_run -d --name "$session_client_name" --network "$net" \
            --env HTTP_PROXY="http://${proxy_name}:3128" \
            --env HTTPS_PROXY="http://${proxy_name}:3128" \
            --env NO_PROXY="localhost,127.0.0.1" \
            --cap-drop=ALL --security-opt=no-new-privileges \
            claude-base sleep 86400 >&2
        echo "$session_client_name" > "${BATS_FILE_TMPDIR}/session_client_name"
    fi
    egress_client_name="test-claude-squid-egress-$$"
    engine_run -d --name "$egress_client_name" --network claude-egress \
        docker.io/curlimages/curl:latest sleep 86400 >&2
    echo "$egress_client_name" > "${BATS_FILE_TMPDIR}/egress_client_name"

    # Both starts above open that window, so wait until the client resolves
    # the proxy's name before the first request. telnet:// to a closed port
    # resolves without sending the proxy anything, which keeps the access log
    # to the requests the assertions count: curl exits 6 when it cannot
    # resolve and 7 once the connection is refused.
    local waited=0 rc
    while :; do
        rc=0
        engine_exec "$client_name" curl -s --max-time 2 \
            "telnet://${proxy_name}:1" < /dev/null > /dev/null 2>&1 || rc=$?
        [ "$rc" -ne 6 ] && [ "$rc" -ne 28 ] && break
        if [ "$waited" -ge 30 ]; then
            echo "setup: client could not resolve ${proxy_name} within 30s (curl exit ${rc})" >&2
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done

    # Issued in a fixed order, which is also the order the assertions read
    # them in: api.anthropic.com (S-1), the deliberately blocked example.com
    # (S-2), issue #32's Reference-tier additions and dstdom_regex exception
    # (S-4/S-5/S-6), then issue #91's planning-research tier (S-7/S-8/S-9).
    #
    # Every host is attempted even after an earlier one fails, so the
    # diagnostic below can name all of them instead of only the first.
    local unanswered=""
    for host in "${_S_HOSTS[@]}"; do
        proxy_request "$host" || unanswered="${unanswered} ${host}"
    done

    # An unanswered host fails the assertions that read it, not the file:
    # setup records it and _s_require_answered fails those tests with this
    # diagnostic. Returning 1 here made one sticky host fail all nine tests
    # identically on two runner runs (#169), hiding which hosts did answer.
    if [ -n "$unanswered" ]; then
        printf '%s\n' $unanswered > "${BATS_FILE_TMPDIR}/unanswered"
        _s_diagnose "$unanswered" > "${BATS_FILE_TMPDIR}/diagnostics" 2>&1
        cat "${BATS_FILE_TMPDIR}/diagnostics" >&2
    fi

    # Reported even when zero: a retry count that only appears on failure
    # cannot distinguish a dormant retry path from a load-bearing one.
    echo "setup: ${_s_retries} retry attempt(s) consumed" >&2
    if [ -n "${SQUID_RETRY_REPORT:-}" ]; then
        echo "$_s_retries" > "$SQUID_RETRY_REPORT"
    fi
}

# Why setup could not get an answer for the hosts in $1. Written to a file by
# setup_file and replayed by each test that reads one of those hosts, so the
# diagnosis lands in that test's own failure output.
_s_diagnose() {
    local unanswered="$1" host
    # Loud, and specific about which of two very different things went
    # wrong. The proxy never reaching a decision is the harness failing
    # to obtain an answer; the policy refusing a host would appear as
    # TCP_DENIED/403, which is a terminal status and would have ended
    # the retry loop. Conflating those is what made the #101 spike's
    # first run undiagnosable.
    echo "setup: no terminal access-log status after ${_S_MAX_ATTEMPTS}"
    echo "attempts each for:${unanswered}"
    echo "This is the harness failing to get an answer from the proxy,"
    echo "not the policy refusing a host. See #160."
    echo
    for host in $unanswered; do
        echo "  ${host}: $(_s_failure_mode "$host")"
    done
    echo
    # Squid's own diagnostics do not reach stdout: squid.conf sets no
    # cache_log, so the default file path applies and a resolver error
    # appears nowhere in the access log. Read from the container rather
    # than redirecting it in the config — the suite asserts on the shipped
    # config, so the harness is where the reading belongs.
    #
    # Ordered by diagnostic value, because the CI tier publishes this as an
    # annotation and GitHub cuts each one at 4096 bytes. The first runner
    # occurrence printed the access log first and lost cache.log inside its
    # startup banner. Resolver errors follow startup, so the tail is the part
    # that matters; the access log goes last, where a cut costs least.
    echo "--- cache.log, last ${_S_CACHE_LOG_LINES} lines (Squid's own diagnostics) ---"
    engine_exec "$proxy_name" tail -n "$_S_CACHE_LOG_LINES" /var/log/squid/cache.log 2>&1 \
        || echo "(cache.log unreadable)"
    echo "--- access log ---"
    proxy_logs
}

teardown_file() {
    local c
    for c in client_name rust_client_name session_client_name egress_client_name \
             other_client_name other_proxy_name; do
        client_name="$(cat "${BATS_FILE_TMPDIR}/${c}" 2>/dev/null || true)"
        if [ -n "$client_name" ] && [[ "$client_name" == test-* ]]; then
            engine_rm -f "$client_name" > /dev/null 2>&1 \
                || echo "WARNING: teardown failed to remove container '$client_name'" >&2
        fi
    done
    proxy_name="$(cat "${BATS_FILE_TMPDIR}/proxy_name" 2>/dev/null || true)"
    if [ -n "$proxy_name" ] && [[ "$proxy_name" == test-* ]]; then
        engine_stop "$proxy_name" > /dev/null 2>&1 || true
        engine_rm -f "$proxy_name" > /dev/null 2>&1 \
            || echo "WARNING: teardown failed to remove container '$proxy_name'" >&2
    fi
    # Last: a network with a container on it cannot be removed.
    while IFS= read -r c; do
        [[ "$c" == test-* ]] || continue
        engine_network rm "$c" > /dev/null 2>&1 \
            || echo "WARNING: teardown failed to remove network '$c'" >&2
    done < <(cat "${BATS_FILE_TMPDIR}/networks" 2>/dev/null || true)
    engine_rmi -f claude-squid:test > /dev/null 2>&1 \
        || echo "WARNING: teardown failed to remove image 'claude-squid:test'" >&2
}

proxy_logs() {
    engine_logs "$(cat "${BATS_FILE_TMPDIR}/proxy_name")" 2>&1
}

# Issue #160. Overridable so the attempt bound can be raised in CI without a
# code edit: there are zero samples of a retry succeeding, so three is a
# starting guess, not a measurement, and the reported count is what will say
# whether it sufficed.
_S_MAX_ATTEMPTS="${SQUID_MAX_ATTEMPTS:-3}"
# Seconds to wait for a log line that may still be in flight before calling an
# attempt failed. Squid flushes per request — buffered_logs defaults to off and
# squid.conf:110 logs to stdio:/dev/stdout — but the engine's own log pipeline
# adds latency on top of that. Without this wait the retry would sometimes be
# counting lines that had simply not arrived yet, which would inflate exactly
# the number this change exists to report.
_S_LOG_SETTLE=3
# How much of cache.log a setup failure reports; see _s_diagnose.
_S_CACHE_LOG_LINES=15
_s_retries=0

# Requested by setup_file in this order, which is also the order the
# assertions read them in; S-3 reads all of them.
_S_HOSTS=(api.anthropic.com example.com docs.anthropic.com code.claude.com
          mintcdn.com arxiv.org datatracker.ietf.org www.rfc-editor.org
          doc.rust-lang.org www.anthropic.com agentskills.io
          learn.microsoft.com docs.github.com pmc.ncbi.nlm.nih.gov
          aclanthology.org)

# Fails the calling test if setup could not get an answer for any host it
# names, printing setup's diagnosis as that test's own output. Without it the
# assertion would fail too, but on a log line that records no decision, which
# reads as the policy misbehaving rather than the harness.
_s_require_answered() {
    local host
    [ -s "${BATS_FILE_TMPDIR}/unanswered" ] || return 0
    for host in "$@"; do
        if grep -qxF "$host" "${BATS_FILE_TMPDIR}/unanswered"; then
            echo "setup got no answer for ${host}, which this test reads."
            cat "${BATS_FILE_TMPDIR}/diagnostics"
            return 1
        fi
    done
}

# Terminal means the policy answered: TCP_TUNNEL/200 for an allowed host,
# TCP_DENIED/403 for a refused one. Anything else — NONE_NONE/500, or no line
# for the host at all — is Squid never having reached a decision.
#
# Written as an allowlist of the two terminal statuses rather than as "not
# NONE_NONE" so that an unseen status causes a retry instead of being mistaken
# for an answer. The cost of being wrong in that direction is a slower setup;
# in the other direction it is an assertion read off a log line that records
# no decision.
_s_terminal() {
    local host_re="${1//./\\.}"
    proxy_logs | grep -qE \
        "(TCP_TUNNEL/200|TCP_DENIED/403)[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+${host_re}:443"
}

# Which shape a failure took. The two point at different causes and would
# need different fixes, and the #101 spike produced both:
#
#   no line at all — the request never reached the proxy, so curl could not
#   resolve the proxy's own container name. That is aardvark-dns answering
#   authoritatively for that network, and each curl invocation re-resolves
#   it, so a short retry is the right response.
#
#   a non-terminal line — the proxy parsed the request and reached no
#   decision (NONE_NONE/500 in both spike runs that showed it). Squid 5.7
#   caches a failed resolution for negative_dns_ttl, 60s by default and
#   unset in squid.conf, so a retry inside that window may be answered from
#   the negative cache and fail identically. Whether that is what is
#   happening is exactly what cache.log will say; the backoff is not
#   lengthened on the guess.
_s_failure_mode() {
    local host_re="${1//./\\.}"
    if proxy_logs | grep -qE "CONNECT[[:space:]]+${host_re}:443"; then
        echo "non-terminal log line present — proxy reached no decision"
    else
        echo "no log line at all — the request never reached the proxy"
    fi
}

# The terminal predicate, allowing a line _S_LOG_SETTLE seconds to show up. On
# a healthy host the first check succeeds and nothing sleeps, so this is free
# where it does not apply.
_s_terminal_settled() {
    local waited=0
    while :; do
        _s_terminal "$1" && return 0
        [ "$waited" -ge "$_S_LOG_SETTLE" ] && return 1
        sleep 1
        waited=$((waited + 1))
    done
}

# Issue the CONNECT and retry until the access log carries a terminal status
# for the host. A request that needed three attempts is still a request the
# policy allowed; an assertion about the policy should not turn on whether the
# first attempt resolved.
#
# Failed attempts leave their own NONE_NONE/500 lines in the accumulated log.
# That is deliberate — the log stays a complete record of what was attempted,
# and S-3's line count is a floor, so extra lines do not break it.
proxy_request() {
    local host="$1" attempt=1
    while :; do
        engine_exec "$client_name" \
            curl -s -o /dev/null "https://${host}" >&2 || true

        _s_terminal_settled "$host" && return 0
        [ "$attempt" -ge "$_S_MAX_ATTEMPTS" ] && return 1

        attempt=$((attempt + 1))
        _s_retries=$((_s_retries + 1))
        sleep "$attempt"
    done
}

# bats test_tags=slow
@test "S-1: request to an allowed domain succeeds (TCP_TUNNEL/200 in the access log)" {
    _s_require_answered api.anthropic.com
    run proxy_logs
    [[ "$output" == *"TCP_TUNNEL/200"* ]]
}

# bats test_tags=slow
@test "S-2: request to a blocked domain is refused (TCP_DENIED/403)" {
    _s_require_answered example.com
    run proxy_logs
    # The field order start.sh's exit report reads (#175, Decision 5).
    [[ "$output" =~ TCP_DENIED/403[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+example\.com:443 ]]
}

# bats test_tags=slow
@test "S-3: every attempted connection produces exactly one parseable access log line" {
    _s_require_answered "${_S_HOSTS[@]}"
    run proxy_logs
    [ "$status" -eq 0 ]
    line_count=$(echo "$output" | grep -cE '^[0-9]+\.[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9.]+[[:space:]]+\S+/[0-9]+')
    # One line per request issued in setup_file. The bound is the number of
    # hosts requested, not below it — a floor below the real count stops
    # detecting a request that silently produced no log line at all, which is
    # the failure this test exists to catch.
    #
    # It is a floor rather than an equality because a retried request (#160)
    # leaves the failed attempt's NONE_NONE/500 line in the log as well. Those
    # extra lines are a record of what was attempted; what must never happen
    # is fewer than one line per host.
    [ "$line_count" -ge "${#_S_HOSTS[@]}" ]
}

# bats test_tags=slow
@test "S-4: request to docs.anthropic.com (issue #32 Reference tier addition) succeeds" {
    _s_require_answered docs.anthropic.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+docs\.anthropic\.com:443 ]]
}

# bats test_tags=slow
@test "S-5: request to code.claude.com (issue #32 Reference tier addition) succeeds" {
    _s_require_answered code.claude.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+code\.claude\.com:443 ]]
}

# bats test_tags=slow
@test "S-6: request to mintcdn.com (issue #32 dstdom_regex CDN exception) succeeds" {
    _s_require_answered mintcdn.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+mintcdn\.com:443 ]]
}

# bats test_tags=slow
@test "S-7: request to arxiv.org (issue #91 planning-research tier) succeeds" {
    _s_require_answered arxiv.org
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+arxiv\.org:443 ]]
}

# bats test_tags=slow
@test "S-8: request to datatracker.ietf.org (issue #91 planning-research tier) succeeds" {
    _s_require_answered datatracker.ietf.org
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+datatracker\.ietf\.org:443 ]]
}

# bats test_tags=slow
@test "S-9: request to www.rfc-editor.org (issue #91 planning-research tier) succeeds" {
    _s_require_answered www.rfc-editor.org
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+www\.rfc-editor\.org:443 ]]
}

# bats test_tags=slow
@test "S-10: request to doc.rust-lang.org (issue #199 rust profile reference tier) succeeds" {
    _s_require_answered doc.rust-lang.org
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+doc\.rust-lang\.org:443 ]]
}

# bats test_tags=slow
@test "S-13: request to www.anthropic.com (issue #175 Reference tier) succeeds" {
    _s_require_answered www.anthropic.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+www\.anthropic\.com:443 ]]
}

# bats test_tags=slow
@test "S-14: request to agentskills.io (issue #175 Reference tier) succeeds" {
    _s_require_answered agentskills.io
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+agentskills\.io:443 ]]
}

# bats test_tags=slow
@test "S-15: request to learn.microsoft.com (issue #175 planning-research tier) succeeds" {
    _s_require_answered learn.microsoft.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+learn\.microsoft\.com:443 ]]
}

# bats test_tags=slow
@test "S-16: request to docs.github.com (issue #175 planning-research tier) succeeds" {
    _s_require_answered docs.github.com
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+docs\.github\.com:443 ]]
}

# bats test_tags=slow
@test "S-17: request to pmc.ncbi.nlm.nih.gov (issue #175 planning-research tier) succeeds" {
    _s_require_answered pmc.ncbi.nlm.nih.gov
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+pmc\.ncbi\.nlm\.nih\.gov:443 ]]
}

# bats test_tags=slow
@test "S-18: request to aclanthology.org (issue #175 planning-research tier) succeeds" {
    _s_require_answered aclanthology.org
    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+aclanthology\.org:443 ]]
}

# bats test_tags=slow
@test "S-11: cargo fetches a crate through the proxy, from the allowlisted crates.io hosts only" {
    # The allowlist names the hosts cargo was documented to need (#199,
    # Change 29). Curling them would show they are allowed, not that they
    # are enough: this lets cargo choose its own hosts, so a host crates.io
    # starts sending it to fails here as TCP_DENIED.
    #
    # The log assertions also show the fetch went through Squid. S-12 is
    # what shows there is no other way; these lines show cargo took this
    # one.
    local rust_client
    rust_client="$(cat "${BATS_FILE_TMPDIR}/rust_client_name" 2>/dev/null || true)"
    if [ -z "$rust_client" ]; then
        echo "claude-rust image not found — build it first with: ./build.sh rust" >&2
        return 1
    fi

    # An exact pin on a crate with no dependencies keeps resolution, and so
    # the hosts contacted, the same on every run without a committed lock.
    run engine_exec "$rust_client" sh -c '
        d=$(mktemp -d) && cd "$d" && mkdir src && : > src/lib.rs &&
        printf "[package]\nname = \"s11\"\nversion = \"0.0.0\"\nedition = \"2021\"\n\n[dependencies]\ncfg-if = \"=1.0.0\"\n" > Cargo.toml &&
        cargo fetch &&
        ls "$CARGO_HOME"/registry/cache/*/cfg-if-1.0.0.crate'
    if [ "$status" -ne 0 ]; then
        echo "cargo fetch failed (exit ${status}):" >&2
        echo "$output" >&2
        echo "--- access log ---" >&2
        proxy_logs | grep -E 'crates\.io|rust-lang' >&2 || true
        return 1
    fi

    run proxy_logs
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+index\.crates\.io:443 ]]
    [[ "$output" =~ TCP_TUNNEL/200[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+static\.crates\.io:443 ]]
    # Nothing cargo asked for was refused. An explicit return: a bare "! cmd"
    # fails a bats test only when it happens to be the last line.
    if echo "$output" | grep -E 'TCP_DENIED/[0-9]+[[:space:]]+[0-9]+[[:space:]]+CONNECT[[:space:]]+[^ ]*(crates\.io|rust-lang\.org):443' >&2; then
        echo "cargo asked for a host the allowlist refuses (above)" >&2
        return 1
    fi
}

# A DNS query for argv[2] sent straight to argv[1], bypassing the stub
# resolver: code in a session can do the same, so what resolv.conf says is
# not the boundary. Prints the answer count, or "none" on no reply.
_S_DNS_QUERY='
import socket, struct, sys
server, name = sys.argv[1], sys.argv[2]
q = struct.pack(">HHHHHH", 0x1234, 0x0100, 1, 0, 0, 0)
q += b"".join(bytes([len(p)]) + p.encode() for p in name.split(".")) + b"\0"
q += struct.pack(">HH", 1, 1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(5)
s.sendto(q, (server, 53))
try:
    r = s.recv(512)
    print(struct.unpack(">H", r[6:8])[0])
except socket.timeout:
    print("none")
'

# bats test_tags=slow
@test "S-12: a session on its internal network has no route out but the proxy: no direct TCP, no external DNS" {
    # #200. A literal IP tests the route without DNS; the name tests both.
    # 1.1.1.1 and docs.rs are arbitrary reachable targets, and docs.rs is
    # refused by the allowlist, so neither can pass through the proxy.
    local session egress rc ns answers
    session="$(cat "${BATS_FILE_TMPDIR}/session_client_name" 2>/dev/null || true)"
    egress="$(cat "${BATS_FILE_TMPDIR}/egress_client_name" 2>/dev/null || true)"
    if [ -z "$session" ]; then
        echo "claude-base image not found — build it first with: ./build.sh base" >&2
        return 1
    fi

    # Positive control: the same probes succeed from claude-egress. Without
    # it, a host with no internet would pass every assertion below.
    for target in https://1.1.1.1/ https://docs.rs/; do
        rc=0
        engine_exec "$egress" curl -sS -k --noproxy '*' -m 10 -o /dev/null "$target" >&2 || rc=$?
        if [ "$rc" -ne 0 ]; then
            echo "inconclusive: direct ${target} from claude-egress failed (curl exit ${rc});" >&2
            echo "the session-side result would not show that the internal network is what stops it" >&2
            return 1
        fi
    done

    # Direct TCP by address: refused or unreachable (7) or timed out (28).
    # Exit 0 is #200 itself.
    rc=0
    engine_exec "$session" curl -sS -k --noproxy '*' -m 10 -o /dev/null https://1.1.1.1/ >&2 || rc=$?
    if [ "$rc" -ne 7 ] && [ "$rc" -ne 28 ]; then
        echo "direct connection to 1.1.1.1 from the session network: curl exit ${rc}, expected 7 or 28" >&2
        return 1
    fi

    # Direct by name: fails, however it fails.
    rc=0
    engine_exec "$session" curl -sS --noproxy '*' -m 10 -o /dev/null https://docs.rs/ >&2 || rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "direct connection to docs.rs from the session network succeeded" >&2
        return 1
    fi

    # DNS asked directly of the network's resolver: no answer records. The
    # rcode is not asserted; the engines' resolvers need not agree on it.
    ns="$(engine_exec "$session" awk '/^nameserver/ { print $2; exit }' /etc/resolv.conf)"
    [ -n "$ns" ] || { echo "no nameserver in the session client's resolv.conf" >&2; return 1; }
    answers="$(engine_exec "$session" python3 -c "$_S_DNS_QUERY" "$ns" docs.rs)"
    if [ "$answers" != 0 ] && [ "$answers" != none ]; then
        echo "resolver ${ns} answered docs.rs with ${answers} record(s): DNS reaches outside the session network" >&2
        return 1
    fi
}

# CONNECT through proxy $2 from container $1, to $3 (default: a tracked host).
# Prints "<curl exit> <CONNECT status>"; --proxy overrides the container's
# HTTPS_PROXY.
_s_connect_via() {
    local out rc=0
    out="$(engine_exec "$1" curl -sS -m 10 -o /dev/null -w '%{http_connect}' \
        --proxy "http://$2:3128" "${3:-https://api.anthropic.com}" 2> /dev/null)" || rc=$?
    echo "${rc} ${out:-000}"
}

_s_address() {
    engine_inspect "$1" --format "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}"
}

# bats test_tags=slow
@test "S-19: a session cannot use another session's proxy, by name or by address" {
    # #175, docs/designs/0175-local-squid-allowlist.md, Decision 4. Every
    # route tried from the wrong session is first shown to work from a place
    # that should have it, so a dead proxy cannot pass for separation.
    local client other_client egress other_proxy other_net addr egress_addr got target
    client="$(cat "${BATS_FILE_TMPDIR}/client_name")"
    other_client="$(cat "${BATS_FILE_TMPDIR}/other_client_name")"
    egress="$(cat "${BATS_FILE_TMPDIR}/egress_client_name")"
    other_proxy="$(cat "${BATS_FILE_TMPDIR}/other_proxy_name")"
    other_net="$(tail -n 1 "${BATS_FILE_TMPDIR}/networks")"
    addr="$(_s_address "$other_proxy" "$other_net")"
    egress_addr="$(_s_address "$other_proxy" claude-egress)"
    [ -n "$addr" ] && [ -n "$egress_addr" ] || {
        echo "could not read the other proxy's addresses ('${addr}', '${egress_addr}')" >&2
        return 1
    }

    for target in "$other_client $other_proxy" "$other_client $addr" "$egress $egress_addr"; do
        got="$(_s_connect_via ${target})"
        if [ "${got#* }" != 200 ]; then
            echo "inconclusive: control '${target}' got curl exit and CONNECT status '${got}', expected 200" >&2
            return 1
        fi
    done

    # 5: the name does not resolve. 7: refused or unreachable. 28: timed out.
    for target in "$other_proxy" "$addr" "$egress_addr"; do
        got="$(_s_connect_via "$client" "$target")"
        case "${got%% *}" in
            5|7|28) ;;
            *)
                echo "the other session's proxy answered at ${target}: curl exit and CONNECT status '${got}'" >&2
                return 1
                ;;
        esac
    done
}

# bats test_tags=slow
@test "S-20: a local host is allowed on port 443 by the proxy that has it, and by no other" {
    # #175, docs/designs/0175-local-squid-allowlist.md, Decision 3. The
    # allowed request comes first: it shows docs.rs is reachable, so the
    # refusals below are the policy and not the network.
    local client other_client proxy other_proxy got
    client="$(cat "${BATS_FILE_TMPDIR}/client_name")"
    other_client="$(cat "${BATS_FILE_TMPDIR}/other_client_name")"
    proxy="$(cat "${BATS_FILE_TMPDIR}/proxy_name")"
    other_proxy="$(cat "${BATS_FILE_TMPDIR}/other_proxy_name")"

    got="$(_s_connect_via "$other_client" "$other_proxy" https://docs.rs)"
    if [ "${got#* }" != 200 ]; then
        echo "the proxy with docs.rs as a local host answered '${got}' (curl exit, CONNECT status), expected 200" >&2
        return 1
    fi

    # Refused by the proxy without it, and on another port by the one with it.
    got="$(_s_connect_via "$client" "$proxy" https://docs.rs)"
    [ "${got#* }" = 403 ] || { echo "proxy without the local host: '${got}', expected 403" >&2; return 1; }
    got="$(_s_connect_via "$other_client" "$other_proxy" https://docs.rs:8443)"
    [ "${got#* }" = 403 ] || { echo "local host on port 8443: '${got}', expected 403" >&2; return 1; }

    # Plain HTTP is not a CONNECT, so the proxy's own status is the response's.
    got="$(engine_exec "$other_client" curl -sS -m 10 -o /dev/null -w '%{http_code}' \
        --proxy "http://${other_proxy}:3128" http://docs.rs/ 2> /dev/null)" || true
    [ "$got" = 403 ] || { echo "local host over plain HTTP: '${got}', expected 403" >&2; return 1; }

    # Logged as a URL, the other form start.sh's exit report reads.
    local waited=0
    until engine_logs "$other_proxy" 2>&1 \
        | grep -qE 'TCP_DENIED/403[[:space:]]+[0-9]+[[:space:]]+GET[[:space:]]+http://docs\.rs/'; do
        [ "$waited" -lt "$_S_LOG_SETTLE" ] || { echo "no TCP_DENIED/403 GET line for docs.rs" >&2; return 1; }
        sleep 1
        waited=$((waited + 1))
    done
}
