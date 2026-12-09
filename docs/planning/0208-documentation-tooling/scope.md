---
status: Approved
date: 2026-12-08
phase: planning
owner: project-planning
---

# Scope

## TL;DR

Give sessions tools that produce documentation clear to people (charts,
diagrams, typeset documents) and to coding agents (well-structured, clean
text). Decide whether they belong in `claude-base`, in a `docs` profile
with declared combinations like `crypto-rust`, or split between them,
informed by what others are doing.

## Problem statement

Sessions write documentation in every project, but the image has no
tooling for Markdown, Mermaid, CSV, LaTeX or HTML. Rendering happens in
the same session more often than not, and LaTeX means full documents, so
the gap is not only linting. Graphviz, D2, PlantUML, Vale and Python
charting are in scope as conveniences; the list is not closed.

The operator leans toward `claude-base`, given the established workflow.
#177 (closed for #208) found that Mermaid rendering needs Node ≥ 22.12 and
a headless Chromium. Moving `claude-base` to Node 22 is in scope.

Solved means the tool set and its placement rest on cited evidence.

## Constraints

- No runtime control is loosened to make a tool work; in particular,
  Chromium does not run with `--no-sandbox`.
- A tool needed at session time works within the Squid allowlist, or the
  allowlist change is argued as Case E.

## Non-goals

- **Designing the change.** This run produces the evidence and options a
  design cites; the design follows the charter.

## Definition of done

`prior-art.md` cites how comparable projects package documentation and
rendering tooling, and where they place it: base image, add-on layer, or
per project. `feasibility.md` weighs the placement options for size, build
and CI time, and security. `charter.md` follows as the Planning contract
requires.
