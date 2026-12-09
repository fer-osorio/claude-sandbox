# Docs-as-Code Workflow
**Version:** 1.0.0
**Status:** Accepted
**Scope:** `fer-osorio/claude-sandbox`

---

## 1. Introduction

### Current state

Design documentation has been produced on an ad-hoc basis: one detailed design document exists for the global layer injection feature, written during implementation. There is no standing policy for when to write a document, what format it must follow, or how documents connect to commits and GitHub Issues. No architecture decision records exist. There is no `BUILDING.md` or `ARCHITECTURE.md`. Operational knowledge — Squid proxy configuration, image build procedures, agent definitions — lives in `docs/` files without a consistent naming or format convention.

### Objective

Establish a lightweight workflow that keeps documentation and source code
in sync, version-controlled, and useful after the fact — without adding
tooling friction.

### Scope

This document covers:

- Which documents to create, and when.
- Where those documents live in the repository.
- How documents connect to commits, issues, and releases.
- How to select the right workflow for a given change.

It does not cover:

- API reference generation.
- Public-facing documentation sites.
- Team-scale review processes.

---

## 2. System Architecture

### 2.1 Top-level overview

The workflow has three layers. Each layer answers a different question.

```
┌─────────────────────────────────────────────────────┐
│  LAYER 3 — PERMANENT RECORD                         │
│  docs/adr/   docs/designs/   docs/plans/            │
│  "Why was it built this way?"                       │
├─────────────────────────────────────────────────────┤
│  LAYER 2 — IN-FLIGHT TRACKING                       │
│  Issues · Pull Requests                             │
│  "What is being changed and why?"                   │
├─────────────────────────────────────────────────────┤
│  LAYER 1 — CHANGE LOG                               │
│  Git commits (Angular convention)                   │
│  "What changed?"                                    │
└─────────────────────────────────────────────────────┘
```

Each layer is built on the one below it. A commit references an issue; an
issue references a document; a document is committed alongside the code.

### 2.2 Components

#### Tools

| Tool | Role |
|---|---|
| **Git** | Version control for both source code and documentation |
| **GitHub Issues** | Tracks motivation and design for in-flight changes |
| **GitHub CLI (`gh`)** | Terminal-native interface to Issues and Releases |
| **Markdown** | Plain-text format for all documents (rendered by GitHub) |
| **Docker** | Container build and runtime environment for sandbox images |

**Diagram form** is governed by
[ADR 011](../adr/011-diagram-form-criterion.md) decision 1 — a diagram
earns a mermaid block only where the relationship is not expressible as an
ordered list. The criterion and its trade-offs live there, not here.

#### Document types

| Type | Location | Purpose | Lifespan |
|---|---|---|---|
| **Commit message** | Git history | Records what changed | Permanent |
| **GitHub Issue** | GitHub Issues tab | Records motivation while change is in flight | Closed on merge, permanent record |
| **Implementation plan** | `docs/plans/` | Ordered steps to execute a change | Permanent after execution |
| **Design document** | `docs/designs/` | Before/after structure, trade-offs, migration path | Permanent |
| **Architecture Decision Record (ADR)** | `docs/adr/` | Single architectural decision, context, and consequences | Permanent, never deleted |
| **Planning artifact** | `docs/planning/` (opt-in) | Scope, prior-art, feasibility, and charter documents from a project's Planning phase | Permanent once scaffolded |
| **`BUILDING.md`** | Repo root | How to build and run the project locally | Living document |
| **`ARCHITECTURE.md`** | Repo root | High-level system overview | Living document |
| **User guide** | `docs/user-guide.md` | Task-oriented day-to-day usage; defers build commands to `BUILDING.md` and internals to `ARCHITECTURE.md` | Living document |
| **Security/threat model document** | `docs/` | STRIDE analysis and controls coverage for system components | Living document |
| **Operational guide** | `docs/` | Setup and operational procedures for infrastructure components | Living document |

#### Repository layout

```
repo-root/
  BUILDING.md
  ARCHITECTURE.md
  docs/
    adr/
      001-<decision-slug>.md
      002-<decision-slug>.md
    designs/
      <NNNN>-<feature-slug>.md
    plans/
      <NNNN>-<feature-slug>-v<N>.md
    <security-or-ops-guide>.md
```

`<NNNN>` is the tracking issue number, zero-padded to four digits, or the
introducing PR's number when there is no issue. Slugs are lowercase
kebab-case. ADRs keep their own sequence, and this document keeps its fixed
path. The full rule and its reasoning are in
`docs/designs/0105-file-naming-convention.md`. D-12 in
`tests/test_docs_integrity.bats` enforces it.

`docs/planning/` is not part of the default layout above — it is scaffolded
only when the injected `project-planning` skill is asked to begin planning
for this project, and its presence opts every Planning skill in the
repository into the contract `docs/adr/002-planning-artifact-contract.md`
defines, laid out per run by `docs/adr/008-per-bundle-planning-directories.md`.
Once scaffolded it holds:

```
docs/planning/
  README.md              # bundle index; one row marked Current
  <NNNN>-<slug>/
    README.md
    scope.md
    prior-art.md
    feasibility.md
    charter.md
```

See `docs/designs/0069-project-planning-skill.md` §3 for why scaffolding is
gated on an explicit request rather than happening as a side effect of
another task.

### 2.3 How components relate

```
GitHub Issue (motivation)
    │
    ├── referenced by → Git commits ("feat: ... (#12)")
    │                       │
    │                       └── closes → Issue (on merge)
    │
    └── resolved by → docs/designs/ or docs/plans/
                          │
                          └── key decision extracted to → docs/adr/
```

An ADR is the terminal artifact — it outlives the issue and the plan and
remains the authoritative record of why the system is the way it is.

**Citing.** A document is cited as `path §section`
([ADR 010](../adr/010-what-makes-a-citation-valid.md)). Code has no
sections: cite it by function, variable, comment heading or test ID, never
by line number, which goes stale on any edit above it. ADRs and planning
artifacts keep the line numbers they were written with, as records.

---

## 3. Workflow Description by Case

### Case A — Small, self-contained change

**Applies to:** `style`, `fix`, `test` (additions), `chore`, `revert`

No document required beyond the commit message. The commit message must be
sufficient to explain the change to a reader with no other context.

```
fix: <short description of what was fixed>

<What was the incorrect behavior? What caused it? What does the fix do?
One short paragraph is enough. No bullet points needed.>
```

**Artifacts produced:** commit message only.

---

### Case B — Motivated change with defined scope

**Applies to:** `feat` (contained), `refactor` (single module), `ci`, `build`

Open a GitHub Issue before writing any code. Reference it in every related
commit. Close it with the final commit.

```bash
# Open issue from terminal
gh issue create --title "<type>: <short description>"

# Commit referencing the issue
git commit -m "<type>: <what changed> (#<issue-number>)"

# Final commit closes the issue
git commit -m "docs: update BUILDING.md or ARCHITECTURE.md (closes #<issue-number>)"
```

**Artifacts produced:** GitHub Issue, commit messages.

---

### Case C — Structural change spanning multiple modules

**Applies to:** large `refactor`, multi-module `feat`, significant pipeline
redesign (`ci`, `build`)

Open a GitHub Issue. Write a design document in `docs/designs/` as the
first commit. Commit the code in small steps. Extract any binding decision
into an ADR as the final step.

```bash
gh issue create --title "<type>: <short description>"

# First commit: the design
cp draft.md docs/designs/<NNNN>-<feature-slug>.md
git add docs/designs/<NNNN>-<feature-slug>.md
git commit -m "docs: design for <feature> (#<issue-number>)"

# Code commits (one logical step per commit)
git commit -m "<type>: <step one> (#<issue-number>)"
git commit -m "<type>: <step two> (#<issue-number>)"

# Final commit: close issue, add ADR if warranted
git commit -m "docs: ADR 00N — <decision> (closes #<issue-number>)"
```

Design document structure: follow Step 6a of the injected `design` skill,
which is the single declared format. Per [ADR 007](../adr/007-shared-template-convention.md)
decision 5, a format an injected skill already carries is cited here rather
than copied.

**Artifacts produced:** GitHub Issue, `docs/designs/<NNNN>-<slug>.md`,
optionally `docs/adr/00N-<slug>.md`.

---

### Case D — Architectural decision

**Applies to:** new dependency management strategy, new language or runtime
introduced, fundamental change to build or deploy model, any decision that
will constrain the project for a long time

Open a GitHub Issue. Write an ADR directly — the ADR *is* the design
document for decisions of this weight. An implementation plan goes in
`docs/plans/` if the execution is non-trivial.

ADR format: follow Step 6b of the injected `design` skill, which is the
single declared format and carries the rationale for its mandatory
**Alternatives considered** section. Per [ADR 007](../adr/007-shared-template-convention.md)
decision 5, a format an injected skill already carries is cited here rather
than copied.

ADRs are **never rewritten for a decision**. If a decision is reversed, a
new ADR is written with status `Supersedes ADR 00N`. A factual error — a
wrong count, a mis-cited path, evidence that does not hold — appends a dated
entry to a `## Corrections` section instead, which Step 6b defines and D-14
checks. ADR 010 is the first instance and the reason the distinction exists:
its Context cited four rows as evidence that all resolve, while its
decisions were unaffected, so neither superseding it nor leaving it was
right.

**Artifacts produced:** GitHub Issue, `docs/adr/00N-<slug>.md`,
optionally `docs/plans/<NNNN>-<slug>-v<N>.md`.

---

### Case E — Container security control change

**Applies to:** Any change that matches the trigger under **Container
security control** in §6 (ADR 015).

Security-affecting changes carry an additional obligation: the impact on
the STRIDE threat model must be documented before the implementation is
merged. This applies regardless of whether the change also qualifies as
Case B, C, or D — the STRIDE analysis is additive.

1. Open a GitHub Issue as in Case B or C, depending on scope.
2. Either produce or update a design document (Case C path) that includes
   a STRIDE impact section, or, if the change is narrow, append a Change
   entry carrying a STRIDE delta to
   `docs/claude-code-security-plan-changelog.md` — and correct
   `docs/claude-code-security-plan.md` itself wherever the change makes its
   text wrong. The plan states what is true now; the changelog records what
   changed and why.
3. The STRIDE analysis must cover:
   - Which STRIDE categories are affected.
   - Which surfaces changed (added, removed, or modified).
   - What controls were added or removed.
   - Residual risk after controls are applied.

**Artifacts produced:** GitHub Issue; updated design document or security
plan section; ADR if the decision is architectural.

---

## 4. Workflow Selection Criteria

Ask the following questions in order. Stop at the first match.

```
0. Does this change match the Case E trigger under "Container
   security control" in §6?
   YES → Case E (and apply Case B/C/D on top as scope warrants).

1. Does this change cross module boundaries, introduce a new abstraction,
   or constrain future design choices?
   YES → Case D (ADR) or Case C (design doc), depending on scope.

2. Does this change have a motivation that a commit message cannot
   fully express?
   YES → Case B (Issue) or Case C (Issue + design doc).

3. Is the change self-contained, easily reversible, and self-explanatory?
   YES → Case A (commit message only).
```

As a secondary check — if the change goes wrong or needs to be revisited
in six months, will you wish you had written down your reasoning? If yes,
write a document.

---

## 5. Quick Reference

| Change type | Case | Minimum artifacts |
|---|---|---|
| Style, formatting | A | Commit message |
| Bug fix (isolated) | A | Commit message |
| Test addition | A | Commit message |
| Chore, revert | A | Commit message |
| Contained feature | B | Issue + commit messages |
| Single-module refactor | B | Issue + commit messages |
| CI/build change | B or C | Issue; + design doc if pipeline changes significantly |
| Multi-module refactor | C | Issue + design doc + optional ADR |
| Large feature | C | Issue + design doc + optional ADR |
| Architectural decision | D | Issue + ADR + optional plan |
| Container security control change (§6 trigger) | E | Issue + STRIDE analysis (design doc or security plan amendment) |

---

## 6. Definitions

**ADR (Architecture Decision Record):** A short document capturing a single
architectural decision, its context, and its consequences. Never deleted;
superseded by a new ADR when reversed.

**Container security control:** Any file that directly governs what a
container process can do, read, or write. A change triggers Case E when it
matches one of the following (ADR 015):

- any change to `profiles/base/Dockerfile`, `profiles/base/entrypoint.sh`,
  `squid/squid.conf`, or the `permissions` block in `settings.json`;
- in `start.sh`, a change to the arguments of an engine `run` command for
  the session or the proxy, to the tracked defaults those arguments are
  built from (in `start.sh` or `config/config.sh`), or to the checks it
  makes on the networks before starting anything. Argument parsing,
  `--list` and messages do not trigger it;
- in any other Dockerfile (`profiles/<name>/Dockerfile`,
  `squid/Dockerfile`), a change that adds, removes or alters a setuid or
  setgid file or a file capability; a user, a group, sudo or PAM
  configuration; the final `USER`, or write permission on a path outside
  the directories the Dockerfile itself installs into; a service started
  at container start; or a program that sets up its own sandbox, or needs
  a capability, seccomp or namespace setting the session does not already
  grant. Adding an ordinary command-line tool or bumping a pinned version
  does not trigger it.

A file that meets the definition but matches no trigger is a gap in the
trigger, to be raised as an issue, not a file outside Case E.

**Design document:** A document describing the current and target structure
of a component, the motivation for changing it, and the migration path.
Written before implementation begins.

**Docs as Code:** The practice of treating documentation with the same
discipline as source code — version-controlled, reviewed, and updated
alongside the code it describes.

**Implementation plan:** An ordered sequence of phases for executing a
change, each with a verification gate and rollback strategy.

**Infrastructure as Code (IaC):** The practice of declaring build
environments, pipelines, and runtime configuration as version-controlled
text files rather than manual procedures.

**STRIDE:** A threat-modeling framework covering Spoofing, Tampering,
Repudiation, Information Disclosure, Denial of Service, and Elevation of
Privilege. Used in `docs/claude-code-security-plan.md` to analyze the
security posture of the sandbox.
