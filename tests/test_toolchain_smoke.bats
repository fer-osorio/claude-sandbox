#!/usr/bin/env bats
# test_toolchain_smoke.bats — Group 5: Profile-Specific Toolchain Smoke Tests
# (SDD §4.5). Slow tier — full toolchain compilation. Runs against the real
# production image tags, read-only (SDD §5); fixture sources are bind-mounted
# readonly, builds happen in a separate writable scratch directory.

# T-2 (systems) and T-3 (research) were retired with their profiles in
# #189; their IDs are not reused. T-3 carried this file's only recorded
# negative control (#101 step 7), so T-1 has not been seen failing on a
# runner.
#
# Every assertion in this file needs a container engine, a built image,
# or both, which is what the tag selects on — not speed. See #101 and
# docs/designs/0101-container-test-tier-in-ci.md.
# bats file_tags=container

load 'lib/engine'
load 'lib/teardown'
load 'lib/profiles'

SANDBOX_DIR="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"

setup() {
    engine_available || {
        echo "engine '${ENGINE}' is unreachable — is the daemon running?" >&2
        return 1
    }
    CONTAINER_NAME="test-claude-toolchain-$$"
}

teardown() {
    teardown_registered
}

# Runs a command inside an image on a copy of a fixture directory. The
# fixtures travel as a tar stream on stdin rather than a bind mount, so no
# SELinux relabel or userns mapping is involved, and the command may write
# next to them. ENGINE is called directly: engine_run is a function and does
# not reach the inner bash.
# Any arguments after the third are passed to the engine's run.
_run_on_fixtures() {
    local image="$1" dir="$2" cmd="$3" inner
    shift 3
    inner='d=$(mktemp -d) && tar -xf - -C "$d" && cd "$d" && '"$cmd"
    run bash -c 'dir=$1 engine=$2 name=$3 image=$4 inner=$5; shift 5
        tar -C "$dir" -cf - . | "$engine" run -i --rm --name "$name" "$@" "$image" sh -c "$inner"' \
        _ "$dir" "$ENGINE" "$CONTAINER_NAME" "$image" "$inner" "$@"
}

# Fails unless the command exits non-zero for a reason other than a missing
# or unrunnable binary (126, 127), so a rejection cannot be a tool not found.
REJECTS='rejects() { if "$@" > /dev/null 2>&1; then rc=0; else rc=$?; fi; if [ "$rc" -eq 0 ] || [ "$rc" -ge 126 ]; then echo "expected a rejection, got exit $rc: $*" >&2; return 1; fi; }'

# bats test_tags=slow
@test "T-6: base image — documentation checkers accept valid and reject invalid input" {
    # docs/designs/0208-documentation-tooling.md, Decision 2. Each valid
    # fixture runs first, which also shows the tool is installed.
    register_container "$CONTAINER_NAME"
    _run_on_fixtures claude-base "${SANDBOX_DIR}/tests/fixtures/docs/checkers" "${REJECTS}"'
        set -e
        markdownlint-cli2 good.md
        rejects markdownlint-cli2 bad.md
        html-validate -c htmlvalidate.json good.html
        rejects html-validate -c htmlvalidate.json bad.html
        mlr --icsv --ojson cat good.csv > /dev/null
        rejects mlr --icsv --ojson cat bad.csv
        jq . good.json > /dev/null
        rejects jq . bad.json
        codespell good.txt
        rejects codespell bad.txt'
    [ "$status" -eq 0 ]
}

# bats test_tags=slow
@test "T-1: crypto profile — softhsm2-util and p11-kit are functional" {
    if ! engine_inspect claude-crypto > /dev/null 2>&1; then
        echo "claude-crypto image not found — build it first with: ./build.sh crypto" >&2
        return 1
    fi

    register_container "$CONTAINER_NAME"
    run engine_run --rm --name "$CONTAINER_NAME" claude-crypto \
        sh -c "$(profile_smoke_command crypto)"
    [ "$status" -eq 0 ]
}

# bats test_tags=slow
@test "T-5: rust profile — cargo builds, lints and formats a crate offline" {
    if ! engine_inspect claude-rust > /dev/null 2>&1; then
        echo "claude-rust image not found — build it first with: ./build.sh rust" >&2
        return 1
    fi

    register_container "$CONTAINER_NAME"
    run engine_run --rm --name "$CONTAINER_NAME" claude-rust \
        sh -c "$(profile_smoke_command rust)"
    [ "$status" -eq 0 ]
}

# bats test_tags=slow
@test "T-7: docs profile — LaTeX, pandoc, Graphviz, D2, chktex, Vale and matplotlib each produce output" {
    if ! engine_inspect claude-docs > /dev/null 2>&1; then
        echo "claude-docs image not found — build it first with: ./build.sh docs" >&2
        return 1
    fi

    register_container "$CONTAINER_NAME"
    run engine_run --rm --name "$CONTAINER_NAME" claude-docs \
        sh -c "$(profile_smoke_command docs)"
    [ "$status" -eq 0 ]
}

# bats test_tags=slow
@test "T-8: docs profile — mmd-check accepts valid and rejects invalid Mermaid under the session's flags" {
    # docs/designs/0208-documentation-tooling.md, Decision 4: the sandbox
    # spike failed, so Mermaid is parse-checked, not rendered. The flags are
    # start.sh's, so a check that needed a capability would fail here.
    if ! engine_inspect claude-docs > /dev/null 2>&1; then
        echo "claude-docs image not found — build it first with: ./build.sh docs" >&2
        return 1
    fi

    local userns_args=()
    if [ "$ENGINE" = "podman" ]; then
        userns_args=(--userns=keep-id:uid=1000,gid=1000)
    fi

    register_container "$CONTAINER_NAME"
    _run_on_fixtures claude-docs "${SANDBOX_DIR}/tests/fixtures/docs/mermaid" "${REJECTS}"'
        set -e
        mmd-check good-flowchart.mmd good-sequence.mmd
        rejects mmd-check bad-syntax.mmd
        rejects mmd-check bad-type.mmd
        rejects mmd-check good-flowchart.mmd bad-syntax.mmd
        if command -v chromium > /dev/null; then echo "chromium is installed" >&2; exit 1; fi' \
        --cap-drop=ALL --security-opt=no-new-privileges "${userns_args[@]}"
    [ "$status" -eq 0 ]
}

# bats test_tags=slow
@test "T-9: docs profile — TeX keeps restricted shell escape and paranoid file writes" {
    # docs/designs/0208-documentation-tooling.md, Security impact. A
    # Debian or texmf.cnf change that widened either would pass T-7.
    if ! engine_inspect claude-docs > /dev/null 2>&1; then
        echo "claude-docs image not found — build it first with: ./build.sh docs" >&2
        return 1
    fi

    register_container "$CONTAINER_NAME"
    run engine_run --rm --name "$CONTAINER_NAME" claude-docs \
        sh -c 'echo "shell_escape=$(kpsewhich -var-value=shell_escape) openout_any=$(kpsewhich -var-value=openout_any)"'
    [ "$status" -eq 0 ]
    [[ "$output" == *"shell_escape=p openout_any=p"* ]]
}

# bats test_tags=slow
@test "T-4: every committed combination passes each member's smoke test" {
    # A later member can break an earlier one: its files and ENV values win
    # (docs/designs/0194-profile-composition.md, Consequences). B-5 shows the
    # mechanism on fixtures; this runs the real members in the real images.
    local combos
    combos="$(declared_combos)"
    if [ -z "$combos" ]; then
        skip "no combination is committed in config/config.sh"
    fi

    local name members member cmd n=0
    while read -r name members; do
        if ! engine_inspect "claude-${name}" > /dev/null 2>&1; then
            echo "claude-${name} image not found — build it first with: ./build.sh ${name}" >&2
            return 1
        fi
        for member in $members; do
            cmd="$(profile_smoke_command "$member")" \
                || { echo "no smoke command for member '${member}' in tests/lib/profiles.bash" >&2; return 1; }
            n=$(( n + 1 ))
            register_container "${CONTAINER_NAME}-${n}"
            run engine_run --rm --name "${CONTAINER_NAME}-${n}" "claude-${name}" sh -c "$cmd"
            [ "$status" -eq 0 ] || { echo "${name}: ${member}'s smoke test failed: $output" >&2; return 1; }
        done
    done <<< "$combos"
}
