#!/usr/bin/env bash
# build.sh — Build the claude-sandbox image hierarchy.
#
# Usage:
#   ./build.sh                  — build all images
#   ./build.sh base             — build only claude-base
#   ./build.sh crypto           — build claude-base then claude-crypto
#   ./build.sh <combination>    — build claude-base, then each member of a
#                                 COMBOS entry on the previous one
#   ./build.sh squid            — build only claude-squid (no base dependency)
#   ./build.sh --no-cache       — build all images, bypassing Docker layer cache
#   ./build.sh base --no-cache  — build only claude-base, bypassing cache
#
# The base image must always be built before any child image. This script
# enforces that: building a child always rebuilds base first (it will be a
# no-op if nothing has changed, thanks to Docker layer caching).
#
# Each profile's build context is profiles/<profile>/, next to this file.
#
# Profile list, image prefix, and engine default come from config/config.sh
# (and optionally config/config.local.sh, gitignored, per-machine). Precedence:
# hardcoded defaults below < config.sh < config.local.sh < env var.
# See docs/designs/0028-sandbox-config-file.md.
#
# Engine:
#   ENGINE=podman (default) or ENGINE=docker selects which container engine
#   binary is invoked. See docs/designs/0025-podman-migration.md. HOST_UID is only
#   passed as a build-arg under Docker — the Podman path relies on the
#   Dockerfiles' baked default (1000) plus --userns=keep-id at run time
#   instead (see start.sh).

set -euo pipefail

SANDBOX_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- Layer 4 capture: preserve any pre-set env var overrides before the
# layers below can clobber them.
_ENV_ENGINE="${ENGINE:-}"
_ENV_IMAGE_PREFIX="${IMAGE_PREFIX:-}"

# --- Layer 1: hardcoded defaults, so this script still works if config.sh
# is missing.
ENGINE="podman"
IMAGE_PREFIX="claude"
PROFILES=(base crypto rust docs)
declare -A PROFILE_BASE=(
    [crypto]=base
    [rust]=base
    [docs]=base
)

# --- Layers 2 and 3.
source "${SANDBOX_DIR}/lib/config.sh"

# --- Layer 4: env var wins over everything sourced above.
ENGINE="${_ENV_ENGINE:-$ENGINE}"
IMAGE_PREFIX="${_ENV_IMAGE_PREFIX:-$IMAGE_PREFIX}"

validate_combos

is_profile() {
    local candidate="$1"
    local p
    for p in "${PROFILES[@]}"; do
        [ "$p" = "$candidate" ] && return 0
    done
    return 1
}

UID_ARG=""
if [ "$ENGINE" = "docker" ]; then
    UID_ARG="--build-arg HOST_UID=$(id -u)"
fi
NO_CACHE=""
TARGET="all"

for arg in "$@"; do
  case "$arg" in
    --no-cache) NO_CACHE="--no-cache" ;;
    *) TARGET="$arg" ;;
  esac
done

# A child profile is built on its parent's image under this IMAGE_PREFIX,
# passed as PARENT_IMAGE (docs/designs/0194-profile-composition.md). The
# Dockerfile's own default names the default prefix, so without this a
# non-default IMAGE_PREFIX built children on a stale or missing claude-base.
build_profile() {
    local profile="$1"
    local parent="${PROFILE_BASE[$profile]:-}"
    build_image "$profile" "${IMAGE_PREFIX}-${profile}" "${parent:+${IMAGE_PREFIX}-${parent}}"
}

# Builds profiles/<profile>/ as <tag>, on <parent> when one is given.
build_image() {
    local profile="$1" tag="$2" parent="${3:-}"
    local parent_arg=()
    [ -n "$parent" ] && parent_arg=(--build-arg "PARENT_IMAGE=${parent}")
    echo "→ Building ${tag}${parent:+ (${profile} on ${parent})}..."
    "$ENGINE" build $UID_ARG $NO_CACHE "${parent_arg[@]}" -t "${tag}" "${SANDBOX_DIR}/profiles/${profile}/"
}

# A combination is a chain of member builds (docs/designs/0194-profile-composition.md,
# Decision 3): base, the first member as its own profile image, then each
# later member on the previous result. The last is tagged
# ${IMAGE_PREFIX}-<combination>; with three or more members, the result
# after n members is tagged ${IMAGE_PREFIX}-<combination>:part-<n>.
build_combo() {
    local combo="$1"
    local -a members
    read -r -a members <<< "${COMBOS[$combo]}"
    local last=$(( ${#members[@]} - 1 ))
    local parent i tag

    build_profile "base"
    build_profile "${members[0]}"
    parent="${IMAGE_PREFIX}-${members[0]}"
    for (( i = 1; i <= last; i++ )); do
        if [ "$i" -eq "$last" ]; then
            tag="${IMAGE_PREFIX}-${combo}"
        else
            tag="${IMAGE_PREFIX}-${combo}:part-$(( i + 1 ))"
        fi
        build_image "${members[$i]}" "$tag" "$parent"
        parent="$tag"
    done
}

# Declared combinations in name order, one per line.
combo_names() {
    if [ "${#COMBOS[@]}" -gt 0 ]; then
        printf '%s\n' "${!COMBOS[@]}" | sort
    fi
}

# Builds a profile's base dependency first (if it has one), then the
# profile itself.
build_with_deps() {
    local profile="$1"
    local base="${PROFILE_BASE[$profile]:-}"
    [ -n "$base" ] && build_profile "$base"
    build_profile "$profile"
}

# No $UID_ARG — the Squid image creates no claude-agent-equivalent user tied
# to the host UID; it has no bind-mounted /workspace and nothing that needs
# host-UID alignment.
build_squid() {
    local tag="${IMAGE_PREFIX}-squid"
    echo "→ Building ${tag}..."
    "$ENGINE" build $NO_CACHE -t "${tag}" "${SANDBOX_DIR}/squid/"
}

case "$TARGET" in
    all)
        build_profile "base"
        for p in "${PROFILES[@]}"; do
            [ "$p" = "base" ] && continue
            build_profile "$p"
        done
        # Each rebuilds base and its first member, which the layer cache
        # makes a no-op after the loop above.
        while IFS= read -r c; do
            [ -n "$c" ] && build_combo "$c"
        done < <(combo_names)
        build_squid
        echo ""
        echo "All images built:"
        # Printed from what this script built, not from "$ENGINE images":
        # every build above already fails loudly under set -e, and parsing the
        # engine's listing couples this line to its naming. Podman shows local
        # images as localhost/<name>, so a ^-anchored grep found nothing and
        # pipefail made a fully successful build exit 1.
        for p in "${PROFILES[@]}" $(combo_names) squid; do
            echo "  ${IMAGE_PREFIX}-${p}"
        done
        ;;
    squid)
        build_squid
        ;;
    *)
        if is_profile "$TARGET"; then
            build_with_deps "$TARGET"
        elif is_combo "$TARGET"; then
            build_combo "$TARGET"
        else
            joined_profiles="$(IFS='|'; echo "${PROFILES[*]}")"
            echo "Unknown target: $TARGET"
            echo "Usage: $0 [all|${joined_profiles}|squid]"
            if [ "${#COMBOS[@]}" -gt 0 ]; then
                echo "Combinations: $(combo_names | tr '\n' ' ')"
            fi
            exit 1
        fi
        ;;
esac
