---
status: Approved
date: 2026-12-08
phase: planning
owner: project-planning
---

# Project charter

## TL;DR

Give sessions tools to check and render documentation, and move
`claude-base` to Node 22. The evidence supports a split by cost:
checking tools in base, renderers in a `docs` profile. Mermaid rendering
depends on one unverified condition, that Chromium's sandbox runs under
the session's runtime flags.

## Recommendation

Proceed with a named condition.

- **Go now:** move `claude-base` to Node 22 and add the text checkers.
  Put pandoc, a small TeX Live scheme, Graphviz and D2 in a `docs`
  profile, listed first in any combination it joins.
- **Go after a host spike:** Mermaid rendering, only if Chromium's sandbox
  starts on both operator hosts without loosening a runtime control.
  Otherwise ship Mermaid as a parse-only check.

**What would change the answer:**
- A successful spike, with TeX Live and Chromium both proving small, makes
  putting everything in base defensible.
- A sandbox that works only with a custom seccomp profile needs its own
  Case E decision.

## Evidence

**For the recommendation:**
- No tool needs building; only their placement is new
  (`docs/planning/0208-documentation-tooling/prior-art.md §Build vs adopt`).
- Agent images leave renderers out, while documentation pipelines ship
  them as dedicated images (`docs/planning/0208-documentation-tooling/prior-art.md §Findings`).
- A heavy combination member is duplicated unless it comes first
  (`docs/planning/0208-documentation-tooling/feasibility.md §Technical`).
- The checking tools and Node 22 have high value for little work
  (`docs/planning/0208-documentation-tooling/feasibility.md §Financial`).

**Against it:**
- The operator leans toward `claude-base` because of the established
  workflow (`docs/planning/0208-documentation-tooling/scope.md §Problem statement`).
- Rendering happens in the session more often than not, so a `docs`
  profile would be needed most of the time
  (`docs/planning/0208-documentation-tooling/scope.md §Problem statement`).
- The reference Mermaid image disables Chromium's sandbox, which breaks
  `docs/planning/0208-documentation-tooling/scope.md §Constraints`. Whether this repository can do better is
  unproven (`docs/planning/0208-documentation-tooling/prior-art.md §Findings`).

## Open questions

- **Blocking Mermaid rendering only:** does Chromium's sandbox start under
  Podman's default seccomp profile with `--userns=keep-id`, on Debian
  13.7 and on Ubuntu 24.04 (`docs/planning/0208-documentation-tooling/feasibility.md §Operational`)?
- **Not blocking:** which TeX Live scheme and package list to install
  (`docs/planning/0208-documentation-tooling/feasibility.md §Risk inventory`).
- **Not blocking:** whether PlantUML's JVM is worth carrying
  (`docs/planning/0208-documentation-tooling/feasibility.md §Financial`).

## Decision

<!-- Left blank by the skill. Filled in by a person, with a date.
     Go / No-go / Deferred, and the reasoning in one or two lines.

     A recorded no-go with its reasoning is the most reusable output this
     phase produces — it stops the same idea being re-proposed from
     scratch in six months. Do not delete this file on a no-go; set its
     status and leave it. -->
