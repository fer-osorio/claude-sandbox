#!/usr/bin/env bash
# Usage: start.sh [<project_directory> | @<name>] [image]
#        start.sh --list    — registered @names, their paths, profiles, and
#                             the config layer each came from
#
# Arguments:
#   project_directory  — path to the project to mount (default: current dir)
#   @name              — a project registered in config.sh's PROJECT_PATH /
#                        PROJECT_PROFILE (and optionally extended by
#                        config.local.sh — see docs/designs/0030-named-project-registry.md)
#   image              — which sandbox image to use (default: base, or the
#                        registered project's default profile for @name);
#                        one of the profiles or combinations (COMBOS) defined
#                        in config.sh
#
# Global layer directories (relative to this script's location):
#   global-claude/        — base layer, injected into every session
#   global-<image>/       — per-profile overlay, injected when present. Never
#                           read for a combination, which is refused if any
#                           member has one (docs/designs/0194-profile-composition.md,
#                           Decision 5)
#
# GLOBAL_SKILLS (config.sh) selects which of global-claude/skills/ are
# injected; the layer is staged into a per-launch copy and that is mounted.
#
# Examples:
#   ./start.sh ~/projects/mylib crypto      — HSM / cryptography work
#   ./start.sh ~/projects/webapp            — web / Python (uses base)
#   ./start.sh @mylib                       — registry path + registry profile
#   ./start.sh @mylib base                  — registry path, profile overridden
#
# Before running this for the first time, create the proxies' network:
#   podman network create claude-egress
#   (or the same with docker, under ENGINE=docker)
# Each session also gets a network of its own, claude-net-<pid>, created and
# removed here. It has no route out and only the session and its proxy join
# it, so the proxy is the only way out and no session reaches another's. See
# docs/designs/0200-egress-only-through-the-proxy.md and
# docs/designs/0175-local-squid-allowlist.md, Decision 4.
#
# Hosts one project needs, beyond squid/squid.conf, go in a local file read
# at each launch (LOCAL_ALLOWLIST; default:
# ~/.config/claude-sandbox/allowlist):
#   [/home/me/projects/report]
#   docs.example.com        # exact hostname, HTTPS on port 443 only
#   [*]                     # every project
#   mirror.example.com
#
# Profile list, image prefix, engine default, and resource/log-driver
# settings come from config.sh (and optionally config.local.sh, gitignored,
# per-machine). Precedence: hardcoded defaults below < config.sh <
# config.local.sh < env var. See docs/designs/0028-sandbox-config-file.md.
#
# Engine:
#   ENGINE=podman (default) or ENGINE=docker selects which container engine
#   binary is invoked. See docs/designs/0025-podman-migration.md.

set -euo pipefail

SANDBOX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Layer 4 capture: preserve any pre-set env var overrides before the
# layers below can clobber them.
_ENV_ENGINE="${ENGINE:-}"
_ENV_IMAGE_PREFIX="${IMAGE_PREFIX:-}"
_ENV_MAIN_MEMORY="${MAIN_MEMORY:-}"
_ENV_MAIN_CPUS="${MAIN_CPUS:-}"
_ENV_MAIN_LOG_MAX_SIZE="${MAIN_LOG_MAX_SIZE:-}"
_ENV_MAIN_LOG_MAX_FILE="${MAIN_LOG_MAX_FILE:-}"
_ENV_PROXY_LOG_MAX_SIZE="${PROXY_LOG_MAX_SIZE:-}"
_ENV_PROXY_LOG_MAX_FILE="${PROXY_LOG_MAX_FILE:-}"
_ENV_CREDENTIALS_DIR="${CREDENTIALS_DIR:-}"
_ENV_LOCAL_ALLOWLIST="${LOCAL_ALLOWLIST:-}"
# GLOBAL_SKILLS distinguishes unset (every skill) from empty (none), so its
# capture records whether it was set rather than collapsing the two.
_ENV_GLOBAL_SKILLS_SET="${GLOBAL_SKILLS+set}"
_ENV_GLOBAL_SKILLS="${GLOBAL_SKILLS-}"

# --- Layer 1: hardcoded defaults, so this script still works if config.sh
# is missing.
ENGINE="podman"
IMAGE_PREFIX="claude"
PROFILES=(base crypto rust docs)
MAIN_MEMORY="2g"
MAIN_CPUS="2"
MAIN_LOG_MAX_SIZE="50m"
MAIN_LOG_MAX_FILE="5"
PROXY_LOG_MAX_SIZE="10m"
PROXY_LOG_MAX_FILE="3"
# Outside this repository on purpose: a store inside it would be bind-mounted
# at /workspace by any session opened on claude-sandbox itself, and be read
# directly by the agent. See docs/designs/0129-encrypted-credential-store.md
# §Store location.
CREDENTIALS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/claude-sandbox/credentials"
# Outside it for the same kind of reason: a session opened on claude-sandbox
# could write here and widen its own next launch. See
# docs/designs/0175-local-squid-allowlist.md, Decision 1.
LOCAL_ALLOWLIST="${XDG_CONFIG_HOME:-$HOME/.config}/claude-sandbox/allowlist"
# Unset means every committed skill is injected. See
# docs/adr/013-skill-selection-and-external-skills.md, decision 1.
unset GLOBAL_SKILLS

# --- Layers 2 and 3, and the project registry.
source "${SANDBOX_DIR}/lib/config.sh"

# --- Layer 4: env var wins over everything sourced above.
ENGINE="${_ENV_ENGINE:-$ENGINE}"
IMAGE_PREFIX="${_ENV_IMAGE_PREFIX:-$IMAGE_PREFIX}"
MAIN_MEMORY="${_ENV_MAIN_MEMORY:-$MAIN_MEMORY}"
MAIN_CPUS="${_ENV_MAIN_CPUS:-$MAIN_CPUS}"
MAIN_LOG_MAX_SIZE="${_ENV_MAIN_LOG_MAX_SIZE:-$MAIN_LOG_MAX_SIZE}"
MAIN_LOG_MAX_FILE="${_ENV_MAIN_LOG_MAX_FILE:-$MAIN_LOG_MAX_FILE}"
PROXY_LOG_MAX_SIZE="${_ENV_PROXY_LOG_MAX_SIZE:-$PROXY_LOG_MAX_SIZE}"
PROXY_LOG_MAX_FILE="${_ENV_PROXY_LOG_MAX_FILE:-$PROXY_LOG_MAX_FILE}"
CREDENTIALS_DIR="${_ENV_CREDENTIALS_DIR:-$CREDENTIALS_DIR}"
LOCAL_ALLOWLIST="${_ENV_LOCAL_ALLOWLIST:-$LOCAL_ALLOWLIST}"
if [ -n "$_ENV_GLOBAL_SKILLS_SET" ]; then
    GLOBAL_SKILLS="$_ENV_GLOBAL_SKILLS"
fi

# --list: the registry as both config layers leave it, before any engine
# check, so it works with no engine running.
if [ "${1:-}" = "--list" ]; then
    if [ ${#PROJECT_PATH[@]} -eq 0 ]; then
        echo "No projects registered. Add one to config.sh or config.local.sh;"
        echo "see docs/designs/0030-named-project-registry.md."
        exit 0
    fi
    _w=4
    for _name in "${!PROJECT_PATH[@]}"; do
        [ $(( ${#_name} + 1 )) -gt $_w ] && _w=$(( ${#_name} + 1 ))
    done
    printf '%-*s  %-8s  %-15s  %s\n' "$_w" NAME PROFILE ORIGIN PATH
    while IFS= read -r _name; do
        _path="${PROJECT_PATH[$_name]}"
        _note=""
        [ -d "$_path" ] || _note="  (missing)"
        printf '%-*s  %-8s  %-15s  %s%s\n' "$_w" "@${_name}" \
            "${PROJECT_PROFILE[$_name]:--}" "${PROJECT_ORIGIN[$_name]}" "$_path" "$_note"
    done < <(printf '%s\n' "${!PROJECT_PATH[@]}" | sort)
    exit 0
fi

# After --list, which reads only the registry and must keep working while a
# combination is being fixed.
validate_combos

PROJECT_ARG="${1:-$(pwd)}"
IMAGE_TAG="${2:-}"

# @name resolution — see docs/designs/0030-named-project-registry.md. Runs
# after both config layers are sourced, before the existing directory
# check below, so a resolved registry path receives exactly the
# validation an explicit path receives.
if [[ "$PROJECT_ARG" == @* ]]; then
    resolve_project_name "${PROJECT_ARG#@}"
    PROJECT_ARG="$RESOLVED_PATH"
    IMAGE_TAG="${IMAGE_TAG:-$RESOLVED_PROFILE}"
fi

PROJECT_DIR="$(realpath "$PROJECT_ARG")"
IMAGE_TAG="${IMAGE_TAG:-base}"

if ! "$ENGINE" info > /dev/null 2>&1; then
    echo "Error: $ENGINE is not reachable." >&2
    echo "Start $ENGINE and try again." >&2
    exit 1
fi

if [ ! -d "$PROJECT_DIR" ]; then
    echo "Error: '$PROJECT_DIR' is not a directory." >&2
    echo "Pass a project directory, or a registered @name; ./start.sh --list shows them." >&2
    exit 1
fi

# Local allowlist (docs/designs/0175-local-squid-allowlist.md, Decisions 1 and
# 2). Prints the hosts that apply to this project, one per line. The file is
# parsed, never handed to Squid, so a line can only add one exact hostname.
# Every line is checked, whichever project it is for, and the first invalid
# one stops the launch.
read_local_allowlist() {
    # Ranges such as a-z depend on the locale.
    local LC_ALL=C
    local file="$1" line text path number=0 applies="" why
    local host_re='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{1,63}$'
    local section_re='^\[([^]]*)\]$'

    while IFS= read -r line || [ -n "$line" ]; do
        number=$(( number + 1 ))
        # A comment starts at the line's start or after white space, so a
        # project path may hold a '#'.
        text="$(LC_ALL=C sed -E 's/(^|[[:space:]])#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//' <<< "$line")"
        [ -n "$text" ] || continue

        if [[ "$text" == \[* ]]; then
            why="a section is [*] or [/absolute/path/of/a/project]"
            if [ "$text" = "[*]" ]; then
                applies=yes
                continue
            elif [[ "$text" =~ $section_re ]] && [[ "${BASH_REMATCH[1]}" == /* ]]; then
                # A project that is not there now is not this one.
                path="$(realpath "${BASH_REMATCH[1]}" 2> /dev/null)" || path=""
                applies=no
                [ "$path" = "$PROJECT_DIR" ] && applies=yes
                continue
            fi
        elif [ "${#text}" -gt 253 ] || ! [[ "$text" =~ $host_re ]]; then
            why="a host is one exact lowercase name, such as docs.example.com: no wildcard, address, port or URL"
        elif [ -z "$applies" ]; then
            why="a host must come after a section, [*] or [/absolute/path/of/a/project]"
        else
            [ "$applies" = no ] || printf '%s\n' "$text"
            continue
        fi

        # Quoted by the shell, so control characters are shown, not sent.
        echo "Error: line ${number} of ${file} is not valid: ${text@Q}" >&2
        echo "Expected: ${why}." >&2
        return 1
    done < "$file"
}

# An absent file means no local hosts. Anything else that is not a readable
# file is a mistake, not an absence.
LOCAL_HOSTS=()
if [ -e "$LOCAL_ALLOWLIST" ] || [ -L "$LOCAL_ALLOWLIST" ]; then
    if [ ! -f "$LOCAL_ALLOWLIST" ] || [ ! -r "$LOCAL_ALLOWLIST" ]; then
        echo "Error: the local allowlist at $LOCAL_ALLOWLIST is not a readable file." >&2
        exit 1
    fi
    # Resolved first, so a symlink or a '..' cannot hide where it is.
    _list_real="$(realpath "$LOCAL_ALLOWLIST")"
    case "$_list_real" in
        "${PROJECT_DIR%/}"/*)
            echo "Error: the local allowlist at $_list_real is inside the project directory." >&2
            echo "The session could edit it and widen its own access at the next launch." >&2
            echo "Move it or set LOCAL_ALLOWLIST — see docs/designs/0175-local-squid-allowlist.md, Decision 1." >&2
            exit 1
            ;;
    esac
    _hosts="$(read_local_allowlist "$LOCAL_ALLOWLIST")" || exit 1
    [ -z "$_hosts" ] || mapfile -t LOCAL_HOSTS < <(LC_ALL=C sort -u <<< "$_hosts")
    unset _list_real _hosts
fi
# A stored credential of this name then aborts instead of changing the list.
readonly LOCAL_HOSTS

GLOBAL_OVERLAY="${SANDBOX_DIR}/global-${IMAGE_TAG}"
if is_combo "$IMAGE_TAG"; then
    # Mounting one member's overlay, or none, would silently drop the others.
    # Merging them is deferred until a profile has one.
    read -r -a _members <<< "${COMBOS[$IMAGE_TAG]}"
    for _member in "${_members[@]}"; do
        if [ -d "${SANDBOX_DIR}/global-${_member}" ]; then
            echo "Error: combination '$IMAGE_TAG' cannot start: its member '$_member' has an overlay, global-${_member}/." >&2
            echo "Overlays are not composed yet; see docs/designs/0194-profile-composition.md, Decision 5." >&2
            exit 1
        fi
    done
    unset _members _member
    GLOBAL_OVERLAY=""
elif ! printf '%s\n' "${PROFILES[@]}" | grep -qx "$IMAGE_TAG"; then
    echo "Error: unknown image '$IMAGE_TAG'." >&2
    echo "Valid options: ${PROFILES[*]}" >&2
    if [ "${#COMBOS[@]}" -gt 0 ]; then
        echo "Combinations: $(printf '%s\n' "${!COMBOS[@]}" | sort | tr '\n' ' ')" >&2
    fi
    echo "Pass one as the second argument, or add the profile to config.sh's PROFILES." >&2
    exit 1
fi

IMAGE_NAME="${IMAGE_PREFIX}-${IMAGE_TAG}"

if ! "$ENGINE" image inspect "$IMAGE_NAME" > /dev/null 2>&1; then
    echo "Error: image '$IMAGE_NAME' does not exist." >&2
    echo "Build it first with: ./build.sh $IMAGE_TAG" >&2
    exit 1
fi

if ! "$ENGINE" network inspect claude-egress > /dev/null 2>&1; then
    echo "Error: network 'claude-egress' does not exist." >&2
    echo "Create it with: $ENGINE network create claude-egress" >&2
    exit 1
fi

SQUID_IMAGE_NAME="${IMAGE_PREFIX}-squid"
if ! "$ENGINE" image inspect "$SQUID_IMAGE_NAME" > /dev/null 2>&1; then
    echo "Error: image '$SQUID_IMAGE_NAME' does not exist." >&2
    echo "Build it first with: ./build.sh squid" >&2
    exit 1
fi

GLOBAL_BASE="${SANDBOX_DIR}/global-claude"

echo "Project:  $PROJECT_DIR"
echo "Image:    $IMAGE_NAME"
echo "Network:  claude-net-$$ (internal, this session only), out only via ${SQUID_IMAGE_NAME} on claude-egress (see squid/squid.conf for allowlist)"
if [ ${#LOCAL_HOSTS[@]} -gt 0 ]; then
    _host_list="$(printf ', %s' "${LOCAL_HOSTS[@]}")"
    echo "Allowlist: tracked + ${#LOCAL_HOSTS[@]} local (${_host_list:2})"
    unset _host_list
else
    echo "Allowlist: tracked only"
fi

if [ -d "$GLOBAL_BASE" ]; then
    echo "Global:   $GLOBAL_BASE"
else
    echo "Global:   WARNING — $GLOBAL_BASE not found; session will have no global layer"
fi

if [ -d "$GLOBAL_OVERLAY" ] && [ "$IMAGE_TAG" != "base" ]; then
    echo "Overlay:  $GLOBAL_OVERLAY"
else
    echo "Overlay:  none for image '$IMAGE_TAG'"
fi

# Skill selection (ADR 013 decision 1). Resolved into an array here, before
# anything below can export a variable of the same name. A name that is not
# a committed base skill aborts: dropping it silently is the failure
# selection must not have. The overlay is selected by choosing a profile and
# is never filtered.
SELECTED_SKILLS=()
if [ -n "${GLOBAL_SKILLS+set}" ]; then
    read -r -a SELECTED_SKILLS <<< "$GLOBAL_SKILLS"
    for _skill in "${SELECTED_SKILLS[@]}"; do
        if ! [[ "$_skill" =~ ^[a-z0-9][a-z0-9-]*$ ]] || [ ! -d "${GLOBAL_BASE}/skills/${_skill}" ]; then
            echo "Error: GLOBAL_SKILLS names '$_skill', which is not a skill under ${GLOBAL_BASE}/skills/." >&2
            if [ -d "${GLOBAL_OVERLAY}/skills/${_skill}" ] && [ "$IMAGE_TAG" != "base" ]; then
                echo "It is an overlay skill; the overlay comes with the profile and is not selectable." >&2
            fi
            exit 1
        fi
    done
    unset _skill
    if [ ${#SELECTED_SKILLS[@]} -eq 0 ]; then
        echo "Skills:   none selected"
    else
        _skill_list="$(printf ', %s' "${SELECTED_SKILLS[@]}")"
        echo "Skills:   ${#SELECTED_SKILLS[@]} selected (${_skill_list:2})"
        unset _skill_list
    fi
elif [ -d "${GLOBAL_BASE}/skills" ]; then
    for _skill_dir in "${GLOBAL_BASE}"/skills/*/; do
        [ -d "$_skill_dir" ] || continue
        SELECTED_SKILLS+=("$(basename "$_skill_dir")")
    done
    unset _skill_dir
    echo "Skills:   all (${#SELECTED_SKILLS[@]})"
fi

echo ""

# SELinux relabel suboption for bind mounts, Podman path only. Without it, a
# bind-mounted host directory keeps its original SELinux context on an
# SELinux-enforcing host, and the confined container process gets EACCES on
# it regardless of correct POSIX bits (a MAC layer above standard Unix
# permissions) — see docs/claude-code-security-plan.md Change 19. "shared"
# (not "private"/:Z) because GLOBAL_BASE/GLOBAL_OVERLAY are mounted by every
# concurrent session and /workspace itself can be mounted by two sessions
# against the same project dir; "private" relabeling is exclusive per
# container and invalidates a prior container's access to the same host
# path. Trade-off: "shared" drops these paths to the generic, non-exclusive
# container_file_t context, removing SELinux MCS-based isolation from other
# shared-context containers on the host — accepted because --cap-drop=ALL,
# non-root execution, no-new-privileges, and per-session mount namespacing
# are the primary isolation boundary here, not SELinux. Docker's --mount has
# no relabel suboption (only the legacy -v ...:z syntax does), so the
# Docker fallback path is unchanged; the same underlying bug is presumed to
# still be present there on SELinux-enforcing hosts (e.g. Fedora) — tracked
# in 0025-podman-migration.md §9, not fixed here.
RELABEL_ARG=""
if [ "$ENGINE" = "podman" ]; then
    RELABEL_ARG=",relabel=shared"
fi

MOUNT_ARGS=(
    "--mount" "type=bind,source=${PROJECT_DIR},target=/workspace${RELABEL_ARG}"
)

ENV_ARGS=()
if [ -n "${GH_TOKEN:-}" ]; then
    ENV_ARGS+=("-e" "GH_TOKEN")
fi

# Per-project credentials, decrypted here on the host and forwarded by name
# exactly as GH_TOKEN is above, so no value reaches argv. Runs before the
# EXIT trap is installed below: an abort here has no proxy container to tear
# down. See docs/designs/0129-encrypted-credential-store.md, and creds.sh for
# the store's management commands.
#
# Keep this hash identical to creds.sh's hash_path, or a stored credential
# becomes unreachable at launch.
CRED_FILE="${CREDENTIALS_DIR}/$(printf '%s' "$PROJECT_DIR" | sha256sum | cut -d' ' -f1).age"

# An absent file is silence, not an error: that is what a project without
# credentials has always done, and it stays the only silent outcome here.
if [ -f "$CRED_FILE" ]; then
    # Resolved before comparing, so a symlink or a '..' inside CREDENTIALS_DIR
    # cannot walk back into the bind mount.
    CRED_DIR_REAL="$(realpath "$CREDENTIALS_DIR")"
    case "${CRED_DIR_REAL}/" in
        "${PROJECT_DIR}"/*)
            echo "Error: the credential store at $CRED_DIR_REAL is inside the project directory." >&2
            echo "It would be mounted at /workspace, where the session could read it." >&2
            echo "Move it or set CREDENTIALS_DIR — see docs/designs/0129-encrypted-credential-store.md §Store location." >&2
            exit 1
            ;;
    esac

    # A missing binary aborts rather than skipping. Skipping would be
    # indistinguishable from "this project has no credentials", which is the
    # failure docs/planning/0129-encrypted-credential-store/feasibility.md
    # §Risk inventory names.
    if ! command -v age > /dev/null 2>&1; then
        echo "Error: '$PROJECT_DIR' has stored credentials but 'age' is not installed." >&2
        echo "Install it (BUILDING.md §Prerequisites), or remove them with ./creds.sh rm." >&2
        exit 1
    fi

    # The unwrapped identity exists only as a file descriptor — never a
    # variable, never a file, never an argument.
    if ! CRED_PLAINTEXT="$(age -d -i <(age -d "${CREDENTIALS_DIR}/identity.age") "$CRED_FILE" 2> /dev/null)"; then
        echo "Error: the credential store for this project failed to decrypt." >&2
        echo "Fail-closed per docs/designs/0129-encrypted-credential-store.md §start.sh integration — aborting session." >&2
        exit 1
    fi

    # Names that would change how this script or its shell behaves rather than
    # being handed to the container. Duplicated from creds.sh's DENIED_KEYS;
    # C-20 fails if the two drift apart. This copy is the enforcement point —
    # a file written by an older creds.sh still passes through here.
    DENIED_CRED_KEYS=(
        PATH LD_PRELOAD LD_LIBRARY_PATH IFS BASH_ENV ENV SHELLOPTS BASHOPTS
        HOME HTTP_PROXY HTTPS_PROXY NO_PROXY
        ENGINE IMAGE_PREFIX CREDENTIALS_DIR LOCAL_ALLOWLIST PROFILES
        MAIN_MEMORY MAIN_CPUS MAIN_LOG_MAX_SIZE MAIN_LOG_MAX_FILE
        PROXY_LOG_MAX_SIZE PROXY_LOG_MAX_FILE
    )

    while IFS= read -r _cred_line; do
        [ -n "$_cred_line" ] || continue
        case "$_cred_line" in
            \#*) continue ;;
        esac

        _cred_key="${_cred_line%%=*}"
        if ! [[ "$_cred_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
            echo "Error: stored credential name '$_cred_key' is not a usable variable name." >&2
            echo "Fix it with ./creds.sh, then start again." >&2
            exit 1
        fi
        for _denied in "${DENIED_CRED_KEYS[@]}"; do
            if [ "$_cred_key" = "$_denied" ]; then
                echo "Error: stored credential '$_cred_key' changes how start.sh itself runs." >&2
                echo "Remove it with: ./creds.sh rm '$PROJECT_DIR' '$_cred_key'" >&2
                exit 1
            fi
        done

        export "${_cred_key}=${_cred_line#*=}"
        ENV_ARGS+=("-e" "$_cred_key")
    done <<< "$CRED_PLAINTEXT"

    unset CRED_PLAINTEXT _cred_line _cred_key _denied
fi

# Derived by walking ENV_ARGS itself, not from a list accumulated while
# parsing. ENGINE=true discards argv, so this line is the only thing a
# hostonly test can observe; deriving it from the array that is expanded at
# the engine invocation below is what stops the two disagreeing. Names only —
# a value is never printed.
CRED_NAMES=()
for (( _i = 0; _i < ${#ENV_ARGS[@]}; _i++ )); do
    [ "${ENV_ARGS[$_i]}" = "-e" ] || continue
    CRED_NAMES+=("${ENV_ARGS[$(( _i + 1 ))]}")
done
unset _i

if [ ${#CRED_NAMES[@]} -gt 0 ]; then
    _cred_list="$(printf ', %s' "${CRED_NAMES[@]}")"
    echo "Creds:    ${#CRED_NAMES[@]} injected (${_cred_list:2})"
    unset _cred_list
fi

# Both set after the credentials are exported above, so a stored credential of
# the same name cannot change them.
PROXY_NAME="claude-proxy-$$"
SESSION_NET="claude-net-$$"
# Set once this launch has created SESSION_NET, so cleanup() never removes a
# network that was already there under the same name.
SESSION_NET_CREATED=""
ALLOWLIST_STAGE=""

# The hosts the proxy refused, with counts, for the operator to review
# (docs/designs/0175-local-squid-allowlist.md, Decision 5). The names were
# chosen by whatever ran in the session, so only plain hostnames reach the
# terminal; the rest are counted. Prints nothing when nothing was refused.
report_refused_hosts() {
    # Squid's native format: field 4 is the status, field 7 host:port for a
    # CONNECT or a URL for plain HTTP, of which only the host is kept.
    "$ENGINE" logs "$PROXY_NAME" 2> /dev/null | LC_ALL=C awk '
        $4 ~ /^TCP_DENIED\// {
            name = tolower($7)
            if (sub(/^http:\/\//, "", name)) {
                sub(/[\/?#].*$/, "", name)
                if (name !~ /:[0-9]+$/) name = name ":80"
            }
            if (name ~ /^[a-z0-9.:-]+$/ && length(name) <= 260) count[name]++
            else malformed++
        }
        END {
            for (name in count) print count[name], name
            if (malformed) print 0, malformed
        }' | LC_ALL=C sort -k1,1nr -k2,2 | awk '
        NR == 1 { print ""; print "Refused by the proxy (review before allowing):" }
        $1 == 0 { malformed = $2; next }
        ++shown <= 30 { printf "%5d  %s\n", $1, $2 }
        END {
            if (shown > 30) printf "%5s  %d more hosts not shown\n", "", shown - 30
            if (malformed) printf "%5d  malformed, not shown\n", malformed
        }'
}

# Guaranteed teardown regardless of how the script exits (normal completion,
# main-container failure, or Ctrl+C) — a plain "stop after" line only runs
# on the clean-exit path and would leak the proxy container otherwise.
# Installed before the global layer is staged below, so the staging
# directory is covered too; cleanup() tolerates a proxy that never started.
cleanup() {
    local exit_code=$?
    if "$ENGINE" ps -a --format '{{.Names}}' | grep -qx "$PROXY_NAME"; then
        # Before the proxy is removed, since its log goes with it.
        report_refused_hosts \
            || echo "Warning: could not read the proxy's log; refused hosts are not reported in full." >&2
        "$ENGINE" stop "$PROXY_NAME" > /dev/null 2>&1 || true
        "$ENGINE" rm "$PROXY_NAME" > /dev/null 2>&1 || true
    fi
    # After the proxy: a network with a container on it cannot be removed.
    # Never forced, since Podman's -f would remove those containers too.
    if [ -n "$SESSION_NET_CREATED" ] \
        && ! "$ENGINE" network rm "$SESSION_NET" > /dev/null 2>&1; then
        echo "Warning: could not remove the session network '$SESSION_NET'." >&2
        echo "Remove it once nothing uses it: $ENGINE network rm $SESSION_NET" >&2
    fi
    if [ -n "${GLOBAL_STAGE:-}" ]; then
        rm -rf "$GLOBAL_STAGE"
    fi
    if [ -n "$ALLOWLIST_STAGE" ]; then
        rm -f "$ALLOWLIST_STAGE"
    fi
    exit "$exit_code"
}
trap cleanup EXIT

# The session mounts a per-launch copy of global-claude/ holding only the
# selected skills, so an unselected skill never enters the container (ADR 013
# decision 2). mktemp -d creates it 0700; cleanup() removes it.
GLOBAL_STAGE=""
if [ -d "$GLOBAL_BASE" ]; then
    GLOBAL_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/claude-global.XXXXXX")"
    for _entry in "$GLOBAL_BASE"/* "$GLOBAL_BASE"/.[!.]*; do
        [ -e "$_entry" ] || [ -L "$_entry" ] || continue
        [ "$(basename "$_entry")" = "skills" ] && continue
        cp -R "$_entry" "$GLOBAL_STAGE/"
    done
    unset _entry
    mkdir "${GLOBAL_STAGE}/skills"
    for _skill in "${SELECTED_SKILLS[@]}"; do
        cp -R "${GLOBAL_BASE}/skills/${_skill}" "${GLOBAL_STAGE}/skills/"
    done
    unset _skill
    MOUNT_ARGS+=(
        "--mount" "type=bind,source=${GLOBAL_STAGE},target=/run/claude-global,readonly${RELABEL_ARG}"
    )
fi

if [ -d "$GLOBAL_OVERLAY" ] && [ "$IMAGE_TAG" != "base" ]; then
    MOUNT_ARGS+=(
        "--mount" "type=bind,source=${GLOBAL_OVERLAY},target=/run/claude-overlay,readonly${RELABEL_ARG}"
    )
fi

# --userns=keep-id remaps the main container's baked UID 1000 (claude-agent)
# onto whatever UID is actually invoking $ENGINE, at run time — only needed
# (and only supported) under Podman. The Docker path keeps matching the host
# UID at build time via HOST_UID (see build.sh). The proxy container's only
# bind mount is world-readable, so it never needs this. See docs/designs/0025-podman-migration.md §3.A.
USERNS_ARGS=()
if [ "$ENGINE" = "podman" ]; then
    USERNS_ARGS=(--userns=keep-id:uid=1000,gid=1000)
fi

# Explicit, size-capped log drivers on both containers, pinned to the same
# driver regardless of engine rather than relying on differing defaults
# (Podman's default varies by configuration). Closes the proxy hygiene gap
# noted in 0012-squid-proxy-integration.md §6.2-R and the main-container gap noted
# in claude-code-security-plan.md Phase 5. See 0025-podman-migration.md §3.B.
# Size/count values come from config.sh (see header) — same defaults as
# before this became config-driven.
PROXY_LOG_ARGS=(--log-driver json-file --log-opt "max-size=${PROXY_LOG_MAX_SIZE}" --log-opt "max-file=${PROXY_LOG_MAX_FILE}")
MAIN_LOG_ARGS=(--log-driver json-file --log-opt "max-size=${MAIN_LOG_MAX_SIZE}" --log-opt "max-file=${MAIN_LOG_MAX_FILE}")

# The local hosts reach the proxy as a read-only copy, so editing the original
# does not change a running session. Without any, the image's own empty file
# stays in place. 0644 because the image's proxy user reads it; it holds no
# secret. The session never gets this mount.
PROXY_MOUNT_ARGS=()
if [ ${#LOCAL_HOSTS[@]} -gt 0 ]; then
    ALLOWLIST_STAGE="$(mktemp "${TMPDIR:-/tmp}/claude-allowlist.XXXXXX")"
    printf '%s\n' "${LOCAL_HOSTS[@]}" > "$ALLOWLIST_STAGE"
    chmod 0644 "$ALLOWLIST_STAGE"
    PROXY_MOUNT_ARGS=(
        "--mount" "type=bind,source=${ALLOWLIST_STAGE},target=/etc/squid/local-allowlist,readonly${RELABEL_ARG}"
    )
fi

# On a routable network, a session reaches any host by ignoring HTTPS_PROXY,
# and the allowlist binds only clients that honor it (#200). So Internal is
# read back from the network just created rather than assumed from the flag.
if ! "$ENGINE" network create --internal --label claude-sandbox=session "$SESSION_NET" > /dev/null; then
    echo "Error: could not create the session network '$SESSION_NET'." >&2
    echo "If earlier launches left networks behind, list them with:" >&2
    echo "  $ENGINE network ls --filter label=claude-sandbox=session" >&2
    exit 1
fi
SESSION_NET_CREATED=1
if [ "$("$ENGINE" network inspect "$SESSION_NET" --format '{{.Internal}}')" != "true" ]; then
    echo "Error: network '$SESSION_NET' is not internal, so the session could reach the internet without the proxy." >&2
    echo "Fail-closed per docs/designs/0200-egress-only-through-the-proxy.md — aborting session." >&2
    exit 1
fi

# The proxy starts on claude-egress, its route out, and is then connected to
# the session's network, where the session reaches it by name. A failed
# connect leaves a proxy the session cannot reach; it aborts, and cleanup()
# removes the proxy.
echo "Starting Squid proxy ($PROXY_NAME)..."
if ! "$ENGINE" run -d \
    --name "$PROXY_NAME" \
    --network claude-egress \
    --cap-drop=ALL \
    --security-opt=no-new-privileges \
    "${PROXY_MOUNT_ARGS[@]}" \
    "${PROXY_LOG_ARGS[@]}" \
    "$SQUID_IMAGE_NAME" > /dev/null; then
    echo "Error: Squid proxy failed to start." >&2
    echo "Fail-closed per docs/designs/0012-squid-proxy-integration.md §6.3 — aborting session." >&2
    exit 1
fi
if ! "$ENGINE" network connect "$SESSION_NET" "$PROXY_NAME" > /dev/null; then
    echo "Error: could not connect the Squid proxy to '$SESSION_NET'." >&2
    echo "Fail-closed per docs/designs/0012-squid-proxy-integration.md §6.3 — aborting session." >&2
    exit 1
fi

"$ENGINE" run \
    --rm \
    -it \
    --name "claude-$(basename "$PROJECT_DIR")-$(date +%s)" \
    "${MOUNT_ARGS[@]}" \
    "${ENV_ARGS[@]}" \
    --network "$SESSION_NET" \
    --env HTTP_PROXY="http://$PROXY_NAME:3128" \
    --env HTTPS_PROXY="http://$PROXY_NAME:3128" \
    --env NO_PROXY="localhost,127.0.0.1" \
    --memory="${MAIN_MEMORY}" \
    --cpus="${MAIN_CPUS}" \
    --security-opt=no-new-privileges \
    --cap-drop=ALL \
    "${USERNS_ARGS[@]}" \
    "${MAIN_LOG_ARGS[@]}" \
    "$IMAGE_NAME"
