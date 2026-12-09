# Mermaid rendering

## Status
Accepted

## Context

#216. `docs/designs/0208-documentation-tooling.md` Decision 4 gated Mermaid
rendering on a spike: Debian's `chromium` in `claude-docs`, under the
session's flags, with its sandbox active. The spike failed on the Debian
13.7 host. Chromium's zygote cannot `chroot`, because Podman's default
seccomp profile allows `chroot` only to a container holding
`CAP_SYS_CHROOT`, and `start.sh` passes `--cap-drop=ALL`. The profile
shipped the parse-only fallback, `mmd-check`, and Decision 4 left rendering
to its own decision. This is that decision.

`docs/planning/0208-documentation-tooling/scope.md §Problem statement`
says rendering happens in the same session more often than not. For
Mermaid, that is what this decision gives up.

## Decision

1. **Mermaid is rendered on the host, outside the sandbox.** A session
   writes and checks Mermaid sources; the operator renders them with a
   renderer of their choosing, or relies on a viewer that renders Mermaid
   itself. This repository ships no host renderer and no session-side one.
2. **`mmd-check` stays.** It is the only Mermaid check a session has, and
   it needs no browser.
3. **A browser-free renderer in the image is deferred.** It is reopened as
   a new issue when one renders the diagram types this repository uses
   closely enough to Mermaid's own output to replace it. Adding it would
   be a profile Dockerfile change of the ordinary kind (ADR 015), with no
   change to `start.sh`.

Nothing under `profiles/` or in `start.sh` changes, so no change here
matches the Case E trigger (ADR 015).

## Consequences

- No container control is loosened. The session's capabilities and seccomp
  profile stay as they are.
- A session cannot see a rendered Mermaid diagram, so it cannot check the
  layout, only the syntax. Layout faults surface when the operator renders.
- Rendering is a host step, and its toolchain is the operator's to pin and
  maintain. A host renderer built on Chromium runs with the host's
  privileges, outside every control this repository provides.
- `T-8` and the docs smoke test are unchanged.

## Alternatives considered

- **Grant the docs profile `CAP_SYS_CHROOT`.**
  - Attractive: one flag, and Chromium's own sandbox then starts.
  - Breaks: it loosens the session's capability set to start a program.
    Every process in that session gains the capability, not just Chromium.
- **A per-profile seccomp profile that allows `chroot`.**
  - Attractive: narrower than a capability; nothing is granted in the
    container's own user namespace.
  - Breaks: still a loosened control, owned and maintained by this
    repository against each Podman release's default. Whether the kernel
    then lets Chromium's nested user namespace `chroot` under rootless
    Podman is unverified.
- **Chromium with `--no-sandbox`.**
  - Attractive: it works under the current flags.
  - Breaks: a browser engine parsing untrusted input with its sandbox off;
    D-18 refuses it in `profiles/`.
- **A browser-free renderer now.** Deferred (Decision 3), not rejected:
  its fidelity to Mermaid's output has not been checked.
