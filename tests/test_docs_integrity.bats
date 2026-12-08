#!/usr/bin/env bats
# test_docs_integrity.bats — Group: Documentation Integrity
#
# Moves four doc-discipline rules from "prose someone is supposed to follow"
# to "a check that fails the build" — the enforcement-ladder jump the rest of
# this repo's conventions have not yet made. Every assertion here was chosen
# because a real instance of the failure already existed in the tree, or
# because the failure is invisible until someone clones fresh.
#
# No engine daemon is required by any test in this file — it reads tracked
# files and nothing else — so setup() does not gate on engine_available and
# lib/engine is not loaded. That is what makes these tests runnable in CI on
# a stock runner with no container tooling; see the "hostonly" tag below.
#
# What this suite deliberately does NOT catch, stated explicitly so nobody
# mistakes its coverage for more than it is:
#   - Backtick-quoted repo paths (`docs/AGENTS.md`, `profiles/base/entrypoint.sh`).
#     Six such paths in the tracked docs are illustrative examples rather
#     than real references, so checking them would produce false positives.
#     D-1 checks only markdown links; D-11 checks docs/*.md tokens, with
#     the illustrative ones exempted by name. Other directories are not
#     covered.
#   - Anchor fragments. A link to a real file with a #heading that no longer
#     exists still passes D-1.
#   - Skill references that are not backtick-quoted, including the ones in
#     a SKILL.md's own frontmatter `description` field.
#   - Skills named anywhere outside the injected global layer. ADR 002
#     names `project-feasibility` as a path owner before that skill exists,
#     which is legitimate — an ADR specifies a target state. A file that is
#     injected into a live session naming a skill that was never committed
#     is a breakage. D-2 scans only the latter.
#   - Absolute or ~-relative paths (the design skill's
#     ~/.claude/templates/... reference resolves only at container runtime).
#     That reference is not unchecked, only uncheckable from here: G-10 in
#     tests/test_global_layer.bats asserts every file under global-claude/
#     arrives at the matching ~/.claude/ path, which is what makes the
#     citation resolve in a live session. The split is engine access, not
#     coverage — G-10 needs a running container, so it cannot live in this
#     file (see the SDD §6.2 note on engine-gated setup()).
#
# Negative controls, D-10 (2026-10-09), recorded because the check was
# widened from reading ci.yml alone to every workflow that pins bats, and a
# widened check that was never observed failing on the new ground is not
# known to cover it:
#   1. baseline, ci.yml only                        -> passes
#   2. a second workflow pinning a different commit -> fails, naming that file
#   3. a workflow pinning BATS_COMMIT, no VERSION   -> fails
#   4. no workflow pinning bats at all              -> fails on the vacuity
#      guard rather than passing having compared nothing

SANDBOX_DIR="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"

# Emits one "<file> -> <link>" line per markdown link that does not resolve.
# Silence means every link is good. Runs in a subshell so the test's own
# working directory is left alone.
_unresolved_markdown_links() {
    (
        cd "$SANDBOX_DIR" || exit 1
        git ls-files '*.md' | while IFS= read -r f; do
            dir="$(dirname "$f")"
            # Strip fenced code blocks and inline code spans before looking
            # for links. Documentation about markdown quotes markdown: the
            # auto-memory design doc shows a MEMORY.md index entry inside a
            # ```markdown fence and the `- [Title](file.md) — hook` grammar
            # in a code span, neither of which is a reference to anything.
            # Flagging those is the false-positive class that gets a check
            # switched off, so it has to be excluded at the source.
            awk '/^[[:space:]]*```/ { fence = !fence; next } !fence { print }' "$f" 2>/dev/null \
            | sed 's/`[^`]*`//g' \
            | grep -oE '\]\([^)]+\)' 2>/dev/null \
            | sed -E 's/^\]\(//; s/\)$//' \
            | while IFS= read -r link; do
                case "$link" in
                    http://*|https://*|mailto:*|'#'*) continue ;;
                esac
                # Drop any #anchor and any ` "title"` suffix.
                target="${link%%#*}"
                target="${target%% *}"
                [ -z "$target" ] && continue
                [ -e "${dir}/${target}" ] || echo "${f} -> ${link}"
            done
        done
    )
}

# Tokens that look like a skill name but are not one. Every entry here is a
# deliberate exemption from D-2 and shows up as such in a diff — which is
# the point. An empty list means the rule below is currently unqualified.
_NOT_SKILL_NAMES=""

# The global layer (global-claude/) is bind-mounted into every session and
# copied into ~/.claude by profiles/base/entrypoint.sh. A skill it names that was
# never committed exists on the author's machine and nowhere else — the
# failure this check exists to make impossible.
#
# Convention enforced: any backtick-quoted kebab-case token in the global
# layer is a skill reference. An earlier, narrower version of this rule
# required the word "skill" adjacent to the name — it matched the single
# reference that existed at the time and missed every real one that arrived
# later, because skills cite each other as "Pairs with `other-skill`" and
# "Mutual exclusion with `other-skill`", not as "`other-skill` skill". A
# rule that matches only the example it was written against is not a rule.
#
# Scope is every *.md in global-claude/, not only the SKILL.md manifests:
# skills may ship a references/ subdirectory, and a name that dangles there
# is exactly as broken as one that dangles in the manifest.
#
# The broad form is viable because kebab-case in backticks is, empirically,
# how skills are named and not how anything else in these files is written.
# When that stops being true, add the token to _NOT_SKILL_NAMES above
# rather than narrowing the pattern back.
_unresolved_skill_refs() {
    (
        cd "$SANDBOX_DIR" || exit 1
        # Every Markdown file in the global layer, not just the SKILL.md
        # manifests: skills may ship a references/ subdirectory, and a
        # dangling skill name is exactly as broken there as in the manifest.
        find global-claude -name '*.md' | sort | while IFS= read -r f; do
            [ -f "$f" ] || continue
            grep -ohE '`[a-z0-9]+(-[a-z0-9]+)+`' "$f" 2>/dev/null \
            | tr -d '`' \
            | sort -u \
            | while IFS= read -r name; do
                case " ${_NOT_SKILL_NAMES} " in *" ${name} "*) continue ;; esac
                [ -f "global-claude/skills/${name}/SKILL.md" ] \
                    || echo "${f}: names skill '${name}', but global-claude/skills/${name}/SKILL.md is not committed"
            done
        done
    )
}

# ADRs are never rewritten (docs-as-code-workflow.md §3 Case D), so a
# missing or invalid Status is not a cosmetic problem — it is the field a
# reader uses to tell a live decision from a superseded one.
# A `## Corrections` section records a factual error in an ADR whose
# decisions still stand — the case ADR 010 produced, where superseding would
# have been wrong and leaving the error would have left a reader unable to
# tell whether the decisions rested on it. The `design` skill's Step 6b
# defines it.
#
# Two things are checkable: that the section sits directly below `## Status`,
# so nobody reads Context before learning it has been corrected, and that
# every entry carries an ISO date, so a correction can be placed against the
# decision it followed. P-8 is the same shape.
#
# What is not checkable, stated so this is not mistaken for more: whether a
# given correction is factual rather than a decision being quietly revised.
# That is the whole substance of the rule and it stays a reviewer's call.
#
# Negative-controlled on 2026-10-05 against ADR 010, each probe reverted:
# stripping the entry's date reported the undated entry, and inserting a
# heading between Status and Corrections reported the displacement. Both
# branches therefore fire; neither was seen to pass for the wrong reason.
_misplaced_adr_corrections() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for f in docs/adr/*.md; do
            [ -e "$f" ] || continue
            grep -q '^## Corrections' "$f" || continue

            prev="$(grep -nE '^## ' "$f" | grep -B1 ':## Corrections$' | head -1)"
            case "$prev" in
                *':## Status') ;;
                *) echo "${f}: '## Corrections' does not sit directly below '## Status' (found after '${prev#*:}')" ;;
            esac

            # Interval syntax is spelled out rather than written {4}: not
            # every awk honours intervals without a flag, and one that does
            # not would make every entry here look undated. The failure
            # would differ between a developer machine and the runner,
            # which is the class of bug this group exists to avoid.
            awk '/^## Corrections/{inb=1; next}
                 inb && /^## /{exit}
                 inb && /^\*\*/ && !/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ {
                     print FILENAME": a correction entry carries no ISO date: "$0
                 }' "$f"
        done
    )
}

_malformed_adrs() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for f in docs/adr/*.md; do
            [ -e "$f" ] || continue
            grep -qE '^# ADR [0-9]{3} — .' "$f" \
                || echo "${f}: first heading is not '# ADR NNN — <title>'"
            status_line="$(awk '/^## Status/{seen=1; next} seen && NF {print; exit}' "$f")"
            case "$status_line" in
                Proposed|Accepted|Deprecated|"Supersedes ADR "[0-9][0-9][0-9]) ;;
                *) echo "${f}: '## Status' is missing or invalid (got: '${status_line}') — expected Proposed, Accepted, Deprecated, or 'Supersedes ADR NNN'" ;;
            esac
        done
    )
}

# Regression guard for a bug that silently disabled one test in every file
# in this suite for its entire history.
#
# bats associates a "# bats test_tags=" comment with the NEXT @test it
# sees. Every file here originally placed that comment as the first line
# *inside* the test body, so each test was tagged with the previous test's
# comment and the first test of every file ended up with no tags at all —
# invisible to any --filter-tags run. That silently excluded D-1 (link
# resolution), S-1 (the core Squid allowlist assertion) and R-1 (container
# runs as non-root) from both CI and the documented fast-tier loop, while
# every run still reported green. Confirmed by counting: --filter-tags
# hostonly selected 15 of 17 tests on main.
#
# The tag comment must sit on the line above @test, which is the form
# bats-core documents.
_untagged_tests() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for f in tests/*.bats; do
            [ -f "$f" ] || continue
            grep -q '^#[[:space:]]*bats[[:space:]]*file_tags=' "$f" && continue
            awk -v file="$f" '
                /^@test / {
                    if (prev !~ /^#[[:space:]]*bats[[:space:]]+test_tags=/) {
                        line = $0; sub(/[[:space:]]*\{[[:space:]]*$/, "", line)
                        print file ": " line " -- no tag comment on the line above"
                    }
                }
                $0 !~ /^[[:space:]]*$/ { prev = $0 }
            ' "$f"
        done
    )
}

_skill_dirs_without_manifest() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for d in global-claude/skills/*/; do
            [ -d "$d" ] || continue
            [ -f "${d}SKILL.md" ] || echo "${d}: directory has no SKILL.md"
        done
    )
}

# The global layer is copied into ~/.claude in every session, but not all of
# it is read in every session. docs/designs/0003-global-layer-injection.md
# §5.2 names "Global layer size discipline" as the Denial of Service control;
# these checks are its mechanism. Each bounds one load class, because a line
# costs context only when its class loads (design 0128):
#
#   every session   CLAUDE.md (D-6) and every skill description (D-15)
#   on invocation   a skill's SKILL.md (D-16)
#   on read         templates, hook scripts, settings.json, CHANGELOG.md:
#                   unbounded on purpose, since a line nobody reads costs
#                   nothing. A template is read by the skill that names it,
#                   whose own length D-16 bounds.
#
# The SessionStart hook's output also lands in every session. It is two lines,
# printed only when a project has no user guide, and is left unbounded as
# accepted (design 0128, decision 8).
#
# D-7 used to bound the whole tree at 3000 lines. It is retired, and its ID is
# not reused: no published source supports a line count across a tree, and
# about 5% of what it counted loaded in every session
# (docs/planning/0128-global-layer-line-ceiling/prior-art.md).
#
# Every figure below is the vendor's, from
# https://code.claude.com/docs/en/memory and https://code.claude.com/docs/en/skills
# as checked on 2026-10-24, except the description total, which is policy.
# They are versioned Claude Code behaviour. If one changes, re-derive the
# constant here rather than raising it to make a failure pass.
#
#   200 lines    "target under 200 lines per CLAUDE.md file"
#   500 lines    "Keep SKILL.md under 500 lines" (frontmatter included)
#   1536 chars   the cap per entry in the skill listing; past it a
#                description is truncated and loses its trigger words
#   6000 chars   policy, chosen by the operator on 2026-10-25. The listing
#                budget is 1% of the context window. On a 200k-token window,
#                at an assumed 4 characters per token (the vendor documents
#                none), that is about 8000. 6000 leaves a quarter of that for
#                plugin and synced skills this repository cannot see.
#
# Descriptions are measured in bytes, which never undercount characters and
# need no UTF-8 locale. An em dash counts as 3, so the bound errs strict.
#
# Negative-controlled on 2026-10-26 against design's block-form description:
# padded to 1612 bytes, D-15 named the per-entry cap; padded so the total
# reached 6037 with every entry under 1536, D-15 named the budget; padded to
# 789 lines, D-16 failed. Each was reverted and both passed again.
_CLAUDE_MD_MAX_LINES=200
_SKILL_MD_MAX_LINES=500
_SKILL_DESC_MAX_BYTES=1536
_SKILL_DESC_TOTAL_MAX_BYTES=6000

_claude_md_over_ceiling() {
    (
        cd "$SANDBOX_DIR" || exit 1
        n=$(wc -l < global-claude/CLAUDE.md)
        [ "$n" -le "$_CLAUDE_MD_MAX_LINES" ] \
            || echo "global-claude/CLAUDE.md: ${n} lines exceeds the ${_CLAUDE_MD_MAX_LINES}-line ceiling"
    )
}

# A skill's description as the listing receives it: the value on the key's
# line, or a `>`/`|` block's indented lines joined with single spaces, with
# surrounding quotes removed. The same two forms D-8 accepts.
_skill_description() {
    awk '
        NR == 1                                 { if ($0 != "---") exit; next }
        $0 == "---"                             { exit }
        block && /^[ \t]+[^ \t]/                { sub(/^[ \t]+/, ""); out = out (out == "" ? "" : " ") $0; next }
        block                                   { exit }
        /^description:[ \t]*[|>][-+]?[ \t]*$/  { block = 1; next }
        /^description:[ \t]*[^ \t]/             { sub(/^description:[ \t]*/, ""); out = $0; exit }
        END {
            if (out ~ /^".*"$/ || out ~ /^\047.*\047$/) out = substr(out, 2, length(out) - 2)
            gsub(/\\"/, "\"", out)
            printf "%s", out
        }
    ' "$1"
}

_skill_descriptions_over_budget() {
    (
        cd "$SANDBOX_DIR" || exit 1
        total=0
        for f in global-claude/skills/*/SKILL.md; do
            [ -f "$f" ] || continue
            n=$(_skill_description "$f" | wc -c)
            total=$((total + n))
            [ "$n" -le "$_SKILL_DESC_MAX_BYTES" ] \
                || echo "${f}: description is ${n} bytes, past the ${_SKILL_DESC_MAX_BYTES}-character listing cap"
        done
        [ "$total" -le "$_SKILL_DESC_TOTAL_MAX_BYTES" ] \
            || echo "global-claude/skills: descriptions total ${total} bytes, over the ${_SKILL_DESC_TOTAL_MAX_BYTES}-byte budget"
    )
}

_skills_over_line_ceiling() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for f in global-claude/skills/*/SKILL.md; do
            [ -f "$f" ] || continue
            n=$(wc -l < "$f")
            [ "$n" -le "$_SKILL_MD_MAX_LINES" ] \
                || echo "${f}: ${n} lines exceeds the ${_SKILL_MD_MAX_LINES}-line ceiling"
        done
    )
}

# D-2 checks that a named skill is committed and D-4 that a skill directory
# carries a manifest. Neither reads the frontmatter, so a manifest whose
# description does not parse passed both while being, in the only sense that
# matters, absent: a skill's description is the half loaded into every
# session, and the body is deferred until something invokes it. A description
# that does not resolve is a skill that never fires.
#
# This existed. global-claude/skills/design/SKILL.md carried
#
#     description:
#     > Invoke at the beginning of any significant change ...
#
# with the block indicator unindented at column 0, so the key's value was
# empty and the trigger the Design Workflow rule in CLAUDE.md depends on was
# never in context. Fixed in #56; this is the guard.
#
# Two forms are accepted, matching what the committed skills actually use:
# text on the same line as the key, or a `>`/`|` indicator followed by at
# least one indented continuation line.
_skills_without_loadable_description() {
    (
        cd "$SANDBOX_DIR" || exit 1
        for f in global-claude/skills/*/SKILL.md; do
            [ -f "$f" ] || continue
            resolved="$(awk '
                NR == 1                            { if ($0 != "---") exit; next }
                $0 == "---"                        { exit }
                /^description:[ \t]*[|>][ \t]*$/  { block = 1; next }
                /^description:[ \t]*[^ \t]/       { print "ok"; exit }
                block && /^[ \t]+[^ \t]/          { print "ok"; exit }
                block                              { block = 0 }
            ' "$f")"
            [ "$resolved" = "ok" ] \
                || echo "${f}: description does not resolve to text — absent, empty, or an unindented block indicator"
        done
    )
}

# The global layer is authored here and read inside a different repository,
# so a repo-relative path written there resolves against the reader's tree.
# It dangles, or — worse, for an ADR number, since numbering restarts at 001
# everywhere — it resolves to a different document that happens to sit at
# the same path. ADR 005 qualifies ADR 003 decision 4 for these files and is
# what this check enforces.
#
# The discriminator is direction, and it cannot be inferred from the path.
# `docs/designs/docs-as-code-workflow.md` is correct in the design skill,
# which tells the reader to look for it in its own repository, and wrong in
# CLAUDE.md:71, which cites it as though it were always present. So the
# exemptions below are per file and path, not per path — an exemption is a
# judgment, and it shows up as one in a diff.
#
# Paths that are target-relative by construction: everything the Planning
# contract writes into the reader's own docs/planning/, and the bare
# directory names the workflow template uses to describe a layout.
_D9_ALLOWED_PREFIXES="docs/planning/"
_D9_ALLOWED_EXACT="docs/adr/ docs/designs/ docs/plans/"
# Conditional citations: the sentence around them already states that the
# reader's repository may not carry the thing being named.
_D9_ALLOWED_PAIRS="global-claude/skills/design/SKILL.md:docs/designs/docs-as-code-workflow.md
global-claude/skills/swe-prior-art-research/SKILL.md:tests/test_planning_artifacts.bats"
_D9_QUALIFIER="of the claude-sandbox project"

_cross_boundary_citations() {
    (
        cd "$SANDBOX_DIR" || exit 1
        find global-claude -name '*.md' | sort | while IFS= read -r f; do
            [ -f "$f" ] || continue

            # A path token this repository can resolve. The leading capture
            # keeps ~/.claude/... and /absolute/... from matching, so the
            # injected layer's own paths are not reported; strip that
            # character before testing the path.
            grep -noE '(^|[^~/A-Za-z0-9_.-])(docs|tests|profiles|config|squid|global-claude|templates)/[A-Za-z0-9_./-]*[A-Za-z0-9_/-]' "$f" \
            | while IFS=: read -r ln tok; do
                case "$tok" in
                    docs/*|tests/*|profiles/*|config/*|squid/*|global-claude/*|templates/*) path="$tok" ;;
                    *) path="${tok#?}" ;;
                esac
                [ -e "$path" ] || continue
                skip=""
                for pre in $_D9_ALLOWED_PREFIXES; do
                    case "$path" in "${pre}"*) skip=yes ;; esac
                done
                for ex in $_D9_ALLOWED_EXACT; do
                    [ "$path" = "$ex" ] && skip=yes
                done
                while IFS= read -r pair; do
                    [ "${f}:${path}" = "$pair" ] && skip=yes
                done <<EOF
$_D9_ALLOWED_PAIRS
EOF
                [ -n "$skip" ] && continue
                echo "${f}:${ln}: cites '${path}', which exists here and need not exist where this file is read — name the document and project instead (ADR 005)"
            done

            # An ADR number with no project qualifier names this repository's
            # ADR to a reader who has their own.
            #
            # Matched against each line joined with the one after it. A
            # line-by-line match reported "ADR 001 of the / claude-sandbox
            # project" as unqualified, because these documents are wrapped
            # at about 76 columns and the qualifier straddles the break.
            # That form is correct prose, so a check that rejects it would
            # push authors to fight the wrapping convention to satisfy the
            # tool. Found by the negative control, not by review.
            awk -v q="$_D9_QUALIFIER" '
                { line[NR] = $0 }
                END {
                    for (i = 1; i <= NR; i++) {
                        base = line[i]
                        gsub(/[ \t]+/, " ", base)
                        n = length(base)
                        joined = base " " line[i + 1]
                        gsub(/[ \t]+/, " ", joined)
                        rest = joined
                        off = 0
                        while (match(rest, /ADR [0-9][0-9][0-9]/)) {
                            start = off + RSTART
                            num = substr(rest, RSTART, RLENGTH)
                            after = substr(rest, RSTART + RLENGTH, length(q) + 1)
                            if (start <= n && after != " " q)
                                printf "%s:%d: \047%s\047 is unqualified — write \047%s %s\047 (ADR 005)\n", FILENAME, i, num, num, q
                            off = start + RLENGTH - 1
                            rest = substr(rest, RSTART + RLENGTH)
                        }
                    }
                }
            ' "$f"
        done
    )
}

# profiles/base/Dockerfile and the workflows that install bats each pin the commit they
# install. CI is the authoritative run and the image is what a session runs
# against, so the two disagreeing means a check can pass in one place and fail
# in the other for a reason neither reports — the drift #118 was filed about,
# one layer up. Nothing else compares them, and a version bump touches two
# files in different languages, which is exactly the edit that gets made once.
#
# Every workflow that pins bats is compared, not ci.yml alone. #101 adds a
# second gate that installs bats, and a second gate pinning a different commit
# is the same defect with a new filename — one this check would have been
# blind to while still reporting green.
#
# Every literal is read out of its own file rather than from a shared source: a
# shared source none of these files read would prove nothing about what is
# actually installed.
_bats_pin_mismatch() {
    (
        cd "$SANDBOX_DIR" || exit 1
        d_commit=$(awk -F= '/^ARG BATS_COMMIT=/ {print $2; exit}' profiles/base/Dockerfile)
        d_version=$(awk -F= '/^ARG BATS_VERSION=/ {print $2; exit}' profiles/base/Dockerfile)

        [ -n "$d_commit" ] || echo "profiles/base/Dockerfile: no 'ARG BATS_COMMIT=' found"
        [ -n "$d_version" ] || echo "profiles/base/Dockerfile: no 'ARG BATS_VERSION=' found"

        found=0
        for wf in .github/workflows/*.yml .github/workflows/*.yaml; do
            [ -f "$wf" ] || continue
            grep -qE '^ *BATS_COMMIT:' "$wf" || continue
            found=$((found + 1))
            c_commit=$(awk -F: '/^ *BATS_COMMIT:/ {gsub(/ /, "", $2); print $2; exit}' "$wf")
            c_version=$(awk -F: '/^ *BATS_VERSION:/ {gsub(/ /, "", $2); print $2; exit}' "$wf")

            [ -n "$c_version" ] || echo "${wf}: pins BATS_COMMIT but no BATS_VERSION"

            [ -z "$d_commit" ] || [ -z "$c_commit" ] || [ "$d_commit" = "$c_commit" ] \
                || echo "bats commit differs: profiles/base/Dockerfile pins ${d_commit}, ${wf} pins ${c_commit}"
            [ -z "$d_version" ] || [ -z "$c_version" ] || [ "$d_version" = "$c_version" ] \
                || echo "bats version differs: profiles/base/Dockerfile pins ${d_version}, ${wf} pins ${c_version}"
        done

        # Vacuity guard. If no workflow pins bats at all, every comparison
        # above is skipped and the check would pass having compared nothing.
        [ "$found" -gt 0 ] \
            || echo "no workflow under .github/workflows/ pins BATS_COMMIT"
    )
}

# D-1 checks markdown links only, but most citations of a document in this
# repository are bare paths: start.sh comments, bats file headers, prose in
# backticks. Renaming a document (#105) breaks every one of them silently.
# This check closes that gap for docs/*.md tokens in every tracked file
# outside the global layer — D-9 governs that, and its planning paths are
# target-relative by design — and outside the untracked docs/tmp/.
#
# Some unresolved tokens are deliberate: illustrative examples, or paths a
# design proposed and never created. They are exempt per file and path, as
# in D-9, so each exemption is a judgment that shows up in a diff. A rename
# that moves one of these files must move its entry too. This file is not
# scanned: the list above would report itself.
_D11_ALLOWED_PAIRS="docs/adr/003-where-a-behavioural-rule-goes.md:docs/planning/templates/scope.md
docs/designs/0006-interpreter-presence-health-check.md:docs/AGENTS.md
docs/designs/0006-interpreter-presence-health-check.md:docs/security_plan_changelog.md
docs/designs/0069-planning-skill-output-routing.md:docs/planning/templates/prior-art.md
docs/designs/0069-planning-skill-output-routing.md:docs/planning/templates/scope.md
docs/designs/0069-project-planning-skill.md:docs/plans/2026-09-planning-phase-handoff.md
docs/designs/0012-squid-proxy-integration.md:docs/claude-sandbox-memory.md
docs/designs/0047-user-guide-session-start-check.md:docs/USER_GUIDE.md
docs/designs/0007-workspace-artifact-staleness.md:docs/AGENTS.md
docs/engineering-principles-by-lifecycle-phase.md:docs/angular_commit_convention.md"

# Files that describe the Planning contract as it stood before ADR 008 moved
# its artifacts into per-run bundles. There, docs/planning/<name>.md names
# the contract path of that time, not a file in this tree, and rewriting
# them would falsify the record. Exempt for those five names only; a
# citation of an actual artifact belongs under its bundle.
_D11_FLAT_PLANNING_FILES="docs/adr/002-planning-artifact-contract.md
docs/adr/004-planning-to-design-handoff.md
docs/adr/005-citing-across-the-repo-boundary.md
docs/adr/010-what-makes-a-citation-valid.md
docs/designs/0069-planning-skill-output-routing.md
docs/designs/0069-project-feasibility-skill.md
docs/designs/0069-project-planning-skill.md
docs/claude-code-security-plan-changelog.md
squid/squid.conf"

# The naming convention in docs/designs/0105-file-naming-convention.md, as
# a check rather than as prose someone is supposed to remember. Series are
# prefixed with their tracking issue or PR number; reference documents are
# plain kebab-case. Slugs are lowercase, because a case-insensitive host
# filesystem collides names that differ only in case.
#
# ADR numbers are still a sequence, and two branches can draw the same one
# (see the design doc's Consequences). git merges 008-a.md and 008-b.md
# without a conflict, since the names differ, so a duplicate number is
# checked here rather than left for review.
_D12_EXEMPT="docs/designs/docs-as-code-workflow.md"
_D12_SLUG='[a-z0-9]+(-[a-z0-9]+)*'

_misnamed_docs() {
    (
        cd "$SANDBOX_DIR" || exit 1
        git ls-files 'docs/*.md' | grep -v '^docs/tmp/' | while IFS= read -r f; do
            case " ${_D12_EXEMPT} " in *" ${f} "*) continue ;; esac
            b="$(basename "$f")"
            case "$f" in
                docs/designs/*) re="^[0-9]{4}-${_D12_SLUG}\.md$" ;;
                docs/plans/*)   re="^[0-9]{4}-${_D12_SLUG}-v[0-9]+\.md$" ;;
                docs/adr/*)     re="^[0-9]{3}-${_D12_SLUG}\.md$" ;;
                docs/planning/*) continue ;;
                docs/*/*)       continue ;;
                *)              re="^${_D12_SLUG}\.md$" ;;
            esac
            printf '%s\n' "$b" | grep -qE "$re" || echo "${f}: name does not match ${re}"
        done
        for d in docs/planning/*/; do
            [ -d "$d" ] || continue
            b="$(basename "$d")"
            printf '%s\n' "$b" | grep -qE "^[0-9]{4}-${_D12_SLUG}$" \
                || echo "docs/planning/${b}/: bundle name does not match <NNNN>-<slug>"
        done
        git ls-files 'docs/adr/*.md' | sed -nE 's#^docs/adr/([0-9]{3})-.*#\1#p' | sort | uniq -d \
        | while IFS= read -r n; do
            echo "docs/adr/${n}-*: more than one ADR carries number ${n}"
        done
    )
}

_unresolved_doc_paths() {
    (
        cd "$SANDBOX_DIR" || exit 1
        git ls-files | grep -vE '^(global-claude|docs/tmp)/|^tests/test_docs_integrity\.bats$' | while IFS= read -r f; do
            [ -f "$f" ] || continue
            # Same leading-character capture as D-9: keeps ~/... and /abs/...
            # from matching, and is stripped before the path is tested.
            grep -noE '(^|[^~/A-Za-z0-9_.-])docs/[A-Za-z0-9_./-]*\.md' "$f" \
            | while IFS=: read -r ln tok; do
                case "$tok" in
                    docs/*) path="$tok" ;;
                    *) path="${tok#?}" ;;
                esac
                [ -e "$path" ] && continue
                printf '%s\n' "$_D11_ALLOWED_PAIRS" | grep -qxF "${f}:${path}" && continue
                case "$path" in
                    docs/planning/README.md|docs/planning/scope.md|docs/planning/prior-art.md|docs/planning/feasibility.md|docs/planning/charter.md)
                        printf '%s\n' "$_D11_FLAT_PLANNING_FILES" | grep -qxF "$f" && continue ;;
                esac
                echo "${f}:${ln}: cites '${path}', which does not exist"
            done
        done
    )
}

# The security plan (#132) and the Squid guide (#139) each keep a
# number-and-title index of their changelog, with the entries themselves in a
# separate file. Tracked files across this repository cite changes by number
# alone, including start.sh and three files under tests/, and those citations
# resolve through the index — so drift leaves the index quietly wrong rather
# than visibly broken, which is the failure D-11 cannot see: the path still
# exists, it just no longer says what the citation claims.
#
# Numbering is per document, and the two sequences are independent: both files
# have a "Change 2", and they are unrelated. Each index is therefore compared
# only against its own counterpart, never across the pair. That independence is
# the ambiguity #139 exists to make navigable, so it is asserted here rather
# than assumed.
_CHANGELOG_PAIRS="docs/claude-code-security-plan.md:docs/claude-code-security-plan-changelog.md
docs/squid-proxy-guide.md:docs/squid-proxy-guide-changelog.md"

_changelog_index_drift() {
    (
        cd "$SANDBOX_DIR" || exit 1
        printf '%s\n' "$_CHANGELOG_PAIRS" | while IFS=: read -r indexed log; do
            [ -n "$indexed" ] || continue

            if [ ! -f "$log" ]; then
                echo "${log}: missing, but ${indexed} indexes it"
                continue
            fi

            entries=$(sed -n 's/^### Change \([0-9][0-9]*\) — \(.*\)$/\1	\2/p' "$log")
            rows=$(sed -n 's/^| \([0-9][0-9]*\) | \(.*\) |$/\1	\2/p' "$indexed")

            [ -n "$entries" ] || echo "${log}: no '### Change N — Title' entries found"
            [ -n "$rows" ] || echo "${indexed}: no changelog index rows found"

            if [ -n "$entries" ] && [ -n "$rows" ]; then
                printf '%s\n' "$entries" > "${BATS_TEST_TMPDIR}/entries"
                printf '%s\n' "$rows" > "${BATS_TEST_TMPDIR}/rows"
                diff "${BATS_TEST_TMPDIR}/entries" "${BATS_TEST_TMPDIR}/rows" > /dev/null \
                    || echo "the index in ${indexed} and the entries in ${log} disagree on 'Change N — Title'"
            fi
        done
    )
}

# bats test_tags=fast, hostonly
@test "D-1: every relative markdown link in a tracked document resolves" {
    run _unresolved_markdown_links
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- unresolved markdown links ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-2: every skill named in the global layer is committed to global-claude/skills/" {
    run _unresolved_skill_refs
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- skills referenced but not committed ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-3: every ADR has a conforming heading and a valid Status" {
    run _malformed_adrs
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- malformed ADRs ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-4: every directory under global-claude/skills/ contains a SKILL.md" {
    run _skill_dirs_without_manifest
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- skill directories missing a manifest ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-5: every @test carries a tag comment on the line above it" {
    run _untagged_tests
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- tests invisible to --filter-tags ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-6: global-claude/CLAUDE.md stays within its line ceiling" {
    run _claude_md_over_ceiling
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- injected into every session; see docs/adr/003 for what earns a line ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-8: every skill's description resolves to text" {
    run _skills_without_loadable_description
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- skills whose trigger never reaches context ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-9: the global layer cites nothing that exists only in this repository" {
    run _cross_boundary_citations
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- read inside other repositories; see docs/adr/005 ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-10: the image and CI pin the same bats commit" {
    run _bats_pin_mismatch
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- a session and the authoritative gate would run different bats ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-11: every docs/ path cited outside the global layer resolves" {
    run _unresolved_doc_paths
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- a bare path D-1 cannot see; renamed or never created ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-12: documentation names follow the convention, and ADR numbers are unique" {
    run _misnamed_docs
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- see docs/designs/0105-file-naming-convention.md ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-13: every changelog index matches its changelog" {
    run _changelog_index_drift
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- citations of 'Change N' resolve through the index ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-14: every ADR correction is placed below Status and dated" {
    run _misplaced_adr_corrections
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- see the design skill, Step 6b ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-15: skill descriptions fit the listing cap and the layer's budget" {
    run _skill_descriptions_over_budget
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- every description is in context every session; see design 0128 ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-16: every SKILL.md stays within its line ceiling" {
    run _skills_over_line_ceiling
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- a SKILL.md is in context from its invocation on ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# ADR 011 decision 1 is the diagram-form criterion's home. The design skill
# carries a copy so it reaches projects that cannot read the ADR (ADR 012).
# An ADR is never rewritten, so the copy must match it: each bullet of
# decision 1, with wrapped lines joined and ** dropped, must appear in
# design/SKILL.md normalized the same way. Finding no bullets fails, so a
# moved heading cannot make the check pass over nothing.
#
# Negative-controlled on 2026-10-27: a reworded skill bullet and a deleted one
# were each named; renaming decision 1's heading in the ADR reported no
# bullets found. Each was reverted and the check passed again.
_D17_ADR="docs/adr/011-diagram-form-criterion.md"
_D17_SKILL="global-claude/skills/design/SKILL.md"

_d17_bullets() {
    awk '
        /^\*\*1\. /             { in1 = 1; next }
        in1 && /^\*\*2\. /       { exit }
        in1 && /^- /             { if (b != "") print b; b = substr($0, 3); next }
        in1 && b != "" && /^  /  { sub(/^ +/, ""); b = b " " $0; next }
        in1 && b != ""           { print b; b = "" }
        END                      { if (b != "") print b }
    ' "$1" | sed 's/\*\*//g'
}

_diagram_criterion_drift() {
    (
        cd "$SANDBOX_DIR" || exit 1
        skill="$(tr '\n' ' ' < "$_D17_SKILL" | sed 's/\*\*//g; s/  */ /g')"
        n=0
        while IFS= read -r bullet; do
            n=$((n + 1))
            case "$skill" in
                *"$bullet"*) ;;
                *) echo "${_D17_SKILL}: missing ${_D17_ADR} decision 1 bullet: ${bullet}" ;;
            esac
        done < <(_d17_bullets "$_D17_ADR")
        [ "$n" -gt 0 ] || echo "${_D17_ADR}: no decision 1 bullets found"
    )
}

# bats test_tags=fast, hostonly
@test "D-17: design's diagram-form criterion matches ADR 011 decision 1" {
    run _diagram_criterion_drift
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
        echo "--- the criterion changes only through a new ADR; see docs/adr/012 ---" >&2
        echo "$output" >&2
    fi
    [ -z "$output" ]
}

# bats test_tags=fast, hostonly
@test "D-18: nothing under profiles/ disables Chromium's sandbox" {
    # docs/planning/0208-documentation-tooling/scope.md, Constraints: no
    # runtime control is loosened to make a tool work. The reference
    # mermaid-cli image passes --no-sandbox on every run
    # (docs/planning/0208-documentation-tooling/prior-art.md, Findings), so
    # copying its configuration is the likely way this would regress.
    run grep -rn -e 'no-sandbox' "${SANDBOX_DIR}/profiles"
    if [ "$status" -eq 0 ]; then
        echo "--- Chromium must run with its sandbox ---" >&2
        echo "$output" >&2
    fi
    [ "$status" -eq 1 ]
}
