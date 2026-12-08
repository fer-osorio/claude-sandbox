---
status: Approved
date: 2026-12-08
phase: planning
owner: swe-prior-art-research
---

# Prior art

## TL;DR

Every tool in
`docs/planning/0208-documentation-tooling/scope.md §Problem statement` is
packaged upstream, and the tools are mature. What nobody has published
is how to place them in an agent sandbox. Single-purpose images and
general-purpose agent images both omit renderers. Adopt the tools, build
the placement. The open risk is Chromium's sandbox under this repository's
runtime flags.

## Findings

**Agent images ship no documentation renderers.** OpenAI's
[`codex-universal`](https://github.com/openai/codex-universal) (Ubuntu
24.04) installs about 60 pinned apt packages and Node 18–24 through nvm,
with no TeX, pandoc, Graphviz or browser. Anthropic's reference
[`.devcontainer`](https://github.com/anthropics/claude-code/tree/main/.devcontainer)
starts from `node:20` and adds shell and firewall tools only. Both treat
documentation tooling as the project's business. Neither documents why.

**Renderers ship as single-purpose images.** These are the established
form:

- [`pandoc/latex`](https://hub.docker.com/r/pandoc/latex) is about 225 MB
  with a minimal TeX Live, extended through `tlmgr install`.
- A full TeX Live scheme is 3–4 GB
  ([kbuley/latexdevcontainer](https://hub.docker.com/r/kbuley/latexdevcontainer)).
- [`docToolchain`](https://hub.docker.com/r/doctoolchain/doctoolchain)
  (about 850 MB) and
  [`asciidoctor/docker-asciidoctor`](https://hub.docker.com/r/asciidoctor/docker-asciidoctor)
  (about 620 MB, PlantUML and Graphviz) bundle a whole documentation
  pipeline.
- [Kroki](https://github.com/yuzutech/kroki) serves diagrams over HTTP,
  with Mermaid in a separate companion container. GitLab integrates it as
  a service.

Each is a separate tool image rather than a layer in an image that serves
other purposes.

**The official Mermaid image disables Chromium's sandbox.**
[mermaid-cli](https://github.com/mermaid-js/mermaid-cli) builds on
`node:22-alpine`, installs Alpine's `chromium` with
`PUPPETEER_SKIP_DOWNLOAD`, and runs as a non-root user. Its
`puppeteer-config.json` still passes `--no-sandbox` on every run. Its
[sandbox note](https://github.com/mermaid-js/mermaid-cli/blob/master/docs/linux-sandbox-issue.md)
prefers non-root on a current kernel and offers `--no-sandbox` as a
fallback. This is the failure report that matters most here: the
reference packager chose to disable the sandbox.

**A sandboxed Chromium needs the runtime's cooperation.**
[Playwright's Docker guide](https://playwright.dev/docs/docker) runs
Chromium sandboxed only as a non-root user under a custom seccomp profile,
which is Docker's default plus user-namespace cloning. For untrusted
content it recommends that pairing. Chromium's
[Linux sandbox](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/sandbox/linux/README.md)
relies on unprivileged user namespaces, and Fedora is
[removing the setuid helper](https://bugzilla.redhat.com/show_bug.cgi?id=2483935).
`start.sh` runs with `--cap-drop=ALL` and `no-new-privileges`, which rules
out the setuid route. Whether Podman's default seccomp profile permits
nested user namespaces under `--userns=keep-id` is not established here.

**Node 22 on bookworm comes from outside Debian.** Bookworm ships 18.x,
which has reached end of life. The usual route is
[NodeSource](https://github.com/nodesource/distributions)'s signed apt
repository, the same pattern `claude-base` already uses for `gh`.

**The convenience tools are single binaries with a network caveat.**
- [D2](https://github.com/terrastruct/d2) is a Go release archive. Its
  install script checks SHA-256 digests it carries itself, since v0.8.2.
  (Corrected 2026-12-08: an earlier search excerpt said it did not.)
- [Vale](https://vale.sh/docs/topics/packages) lints offline, but
  `vale sync` fetches styles over the network.
- PlantUML needs a JVM.

**TeX's shell escape is restricted by default.** TeX Live has used
restricted `\write18` since 2009
([tex-live](https://tug.org/pipermail/tex-live/2009-July/021574.html)), and
its command list is still being trimmed (2024 commit). Restricted mode has
had a CVE before
([CVE-2016-10243](https://nvd.nist.gov/vuln/detail/CVE-2016-10243)).

## Build vs adopt

Adopt every tool from its upstream or distribution package. Build only the
placement, which has no direct precedent for this combination: a non-root,
rootless, allowlisted agent session that renders its own output.

The precedent that does exist points two ways. Agent images keep
renderers out of the base. Documentation pipelines put them in a dedicated
image, which corresponds to a profile here. Neither supports putting
Chromium or TeX Live into `claude-base`. Text checking tools have no
contrary precedent at all.

Do not adopt mermaid-cli's `puppeteer-config.json`. It is what violates
`docs/planning/0208-documentation-tooling/scope.md §Constraints`.

## Confidence

- Image sizes come from Docker Hub listings and vary by tag.
- The Podman seccomp question is unverified. Forum posts disagree, and
  only a host build can settle it.
- `pptr.dev` and `playwright.dev` were refused by the proxy. The
  Playwright claims rest on search excerpts of its documentation, not on a
  direct read.
- The finding that agent images "omit renderers" rests on two images.
