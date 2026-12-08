---
status: Approved
date: 2026-12-08
phase: planning
owner: project-feasibility
---

# Feasibility

## TL;DR

Mostly feasible. Every tool exists, and the text checkers and the Node 22
move are routine. Mermaid rendering is feasible only if Chromium's sandbox
starts under the session's runtime flags, which is unproven. Most of the
moderate effort is the security review and the choice of TeX Live scheme
and placement.

## Technical

**Proven by precedent:**
- **Text checkers, Graphviz, D2, Vale, pandoc and TeX Live:** packaged
  upstream or by Debian
  (`docs/planning/0208-documentation-tooling/prior-art.md §Findings`).
- **Node 22:** follows the signed third-party apt pattern `claude-base`
  already uses for `gh`.
- **Placement:** either option fits the profile contract (ADR 014).
  Composition rebuilds every member after the first, so a heavy `docs`
  member is cheap only when it is first in a combination
  (`docs/designs/0194-profile-composition.md §Consequences`).

**Unproven, the gating question:** whether Chromium can run with its
sandbox, which
`docs/planning/0208-documentation-tooling/scope.md §Constraints` requires.
- `start.sh` sets `--cap-drop=ALL` and `no-new-privileges`, which leaves
  user namespaces as Chromium's only sandbox route.
- Playwright makes that route work only with a custom seccomp profile.
  Adopting one is a Case E change to a runtime control, and the constraint
  may forbid it.
- If Podman's default profile already allows nested user namespaces under
  `--userns=keep-id`, nothing has to change.
- If neither route works, Mermaid can only be parse-checked, not rendered,
  until that changes.

**PlantUML** needs a JVM, which adds the same kind of weight as TeX Live.

## Operational

**Sessions cannot test any of the critical parts.** Images build only on
the operator's host, so the Chromium sandbox question, image sizes and
smoke tests can be checked only there or in CI.

**The two operator hosts may disagree.** The operator runs Podman on WSL2
Debian 13.7 and on Ubuntu 24.04. Ubuntu 24.04 restricts unprivileged user
namespaces through AppArmor by default, and GitHub's runners are Ubuntu,
so the sandbox result may differ between host and CI. A test of it may
need the `hostfidelity` tag, outside `CONTAINER_FLOOR`.

**The container tier gets slower.** It builds every image in about 157 s
(`.github/workflows/container.yml` header). Chromium or TeX Live
multiplies that, more so per combination, against a 30-minute timeout.

**Small changes are not cheap here.** Changes to `claude-base` or
`squid.conf` are Case E and need a STRIDE review.

## Financial

**Assumptions:** rendering happens in the session more often than not
(`docs/planning/0208-documentation-tooling/scope.md §Problem statement`);
the operator does all the work; as with #194 and #199, each concern is one
stacked PR series.

**Expected value is high for the checking tools and the Node 22 move:**
- They help every session.
- The work is small.
- Node 18 has reached end of life, so moving off it is overdue.

**Expected value is conditional for rendering.** Full LaTeX documents and
Mermaid are where the operator's use is. TeX Live is ordinary work.
Mermaid carries open-ended spike risk until the sandbox question is
answered.

**The convenience tools have the lowest value per unit of effort,**
PlantUML most of all because of its JVM.

**Opportunity cost:** the open #200 egress work competes for the same
Case E review time.

## Risk inventory

- **Chromium's sandbox fails under the runtime flags.** Mitigation: spike
  it on both hosts first, and ship parse-only Mermaid if it fails.
- **CI runners differ from the operator hosts.** Mitigation: tag the
  sandbox test `hostfidelity` and have the operator verify it.
- **TeX Live grows the image and slows CI.** Mitigation: a pinned small
  scheme plus named packages, never `scheme-full`.
- **A heavy `docs` member is duplicated in combinations.** Mitigation:
  list it first in every combination, or split the tools by cost.
- **Node 22 breaks Claude Code or existing npm tooling.** Mitigation: move
  Node in its own PR, behind the existing tests.
- **The D2 install script is unverified.** Mitigation: fetch the release
  archive and check it against a pinned SHA-256, as `rust` does for
  rustup-init.
- **`vale sync` needs network access in the session.** Mitigation: bake
  the styles in at build time.
- **TeX's restricted shell escape has had a CVE before.** Mitigation:
  keep the defaults, and add a smoke test that asserts `shell_escape=p`.

## Confidence by dimension

- **Technical: high**, except for the Chromium sandbox, which is
  unverified and decides whether Mermaid can be rendered at all.
- **Operational: medium.** It rests on local facts, but host versus CI
  behaviour is inferred, not measured.
- **Financial: low.** It rests on the assumptions stated in that section.
  There are no effort estimates beyond precedent.
