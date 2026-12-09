# Documentation tooling

## Status
Accepted

## Context

#208. The planning run recorded Go, with a condition on Mermaid rendering
(`docs/planning/0208-documentation-tooling/charter.md §Decision`). This
design follows `§Recommendation` of the same file and answers its
`§Open questions`. The problem and constraints are in
`docs/planning/0208-documentation-tooling/scope.md`.

Facts from the current tree that the decisions rely on:

- `claude-base` installs `nodejs` and `npm` from Debian bookworm, which
  is Node 18 (end of life). Both `markdownlint-cli2` 0.24.2 and
  `html-validate` 11.27.0 require Node ≥ 22, and `@mermaid-js/mermaid-cli`
  12.2.0 requires ≥ 22.13.0 (`npm view`, 2026-12-08).
- `profiles/rust/Dockerfile` sets the pattern for software from outside
  Debian: fetch an exact version, check it against a pinned SHA-256, and
  fail the build on a mismatch.
- `start.sh` runs the session with `--cap-drop=ALL`,
  `--security-opt=no-new-privileges` and, under Podman,
  `--userns=keep-id`. That rules out Chromium's setuid sandbox and leaves
  only its user-namespace sandbox
  (`docs/planning/0208-documentation-tooling/feasibility.md §Technical`).
- `T-1` and `T-5` run each profile's smoke command with the engine's
  default flags, not the session's.

## Decision

1. **`claude-base` moves to Node 22, installed from the official
   tarball.**
   - Pin `NODE_VERSION=22.23.5` (LTS "Jod", released 2026-11-11), with a
     SHA-256 per architecture taken from that release's `SHASUMS256.txt`:

     | Arch | File | SHA-256 |
     |---|---|---|
     | amd64 | `node-v22.23.5-linux-x64.tar.xz` | `cdeb8670a0c81f51b4dc4ac61919f9b1ad917b304bf8221eb939570663d240f8` |
     | arm64 | `node-v22.23.5-linux-arm64.tar.xz` | `2babb9eb5264860d540849f4b064a6fbdebcdc323657d9d382ce23d313fd5e09` |

   - The tarball unpacks into `/usr/local`, root-owned. `node`, `npm` and
     `npx` land in `/usr/local/bin`, where `npm install -g` already puts
     `claude`.
   - `nodejs` and `npm` are dropped from the apt layer.
   - Install order changes: Node is installed before the `npm install -g`
     layers that depend on it.

2. **`claude-base` gains the text checkers.** These are tools a session
   uses whatever it is writing:

   | Tool | Checks | Source |
   |---|---|---|
   | `markdownlint-cli2` 0.24.2 | Markdown | npm, exact version |
   | `html-validate` 11.27.0 | HTML | npm, exact version |
   | `miller` | CSV and TSV (parse, reshape) | Debian |
   | `jq` | JSON | Debian |
   | `codespell` | Spelling in code and prose | Debian |

   - npm globals are pinned to an exact version. Their transitive
     dependencies are not, as with `claude` today (§Security impact).
   - No renderer goes into base.

3. **A new `docs` profile carries the renderers.**
   `profiles/docs/Dockerfile` follows the profile contract
   (`docs/adr/014-the-profile-contract.md`):

   | Tool | Purpose | Source |
   |---|---|---|
   | `pandoc` | Conversion between formats | Debian |
   | `texlive-latex-recommended`, `texlive-latex-extra`, `texlive-fonts-recommended`, `texlive-xetex`, `latexmk`, `chktex` | Full LaTeX documents, built and linted | Debian |
   | `graphviz` | `dot` diagrams | Debian |
   | `python3-matplotlib` | Charts, with the base image's Python | Debian |
   | D2 0.10.1 | Diagrams | GitHub release, SHA-256 pinned |
   | Vale 3.30.0 | Prose lint | GitHub release, SHA-256 pinned |

   - **TeX Live.** Named Debian packages, with no `scheme-full` and no
     `tlmgr`. A package missing from this set is added to the Dockerfile,
     not installed in a session.
   - **D2 and Vale.** SHA-256 values are the release-asset digests GitHub
     reports:

     | Asset | SHA-256 |
     |---|---|
     | `d2-v0.10.1-linux-amd64.tar.gz` | `4a1660ec19c85ff359e7345524f4707bd9884fd891daeea656f5ff8640956403` |
     | `d2-v0.10.1-linux-arm64.tar.gz` | `028c6712ea58c40a909b448f1bbfa9fead88a07f16480bee3f6ed6db53ce2c8e` |
     | `vale_3.30.0_Linux_64-bit.tar.gz` | `7405d6da97dc2484650a96fefad003f844ff968def2d7a816e6953f001ab4819` |
     | `vale_3.30.0_Linux_arm64.tar.gz` | `0ca729cfa7bf51f92033c7524a1c8ec9dfe8f6636935de0dc87d8a77ff5b0584` |

     D2's install script is not used. It verifies digests it carries
     itself (since v0.8.2), but it is a remote script run at build time.
     Pinning the digest in the Dockerfile keeps the hash under this
     repository's review.
   - **Vale styles.** None are installed. `vale sync` needs hosts that are
     not on the allowlist, and the allowlist does not change. A project
     that uses Vale commits its `StylesPath`.
   - **Configuration.** `PROFILES` gains `docs`, and `PROFILE_BASE` gains
     `[docs]=base`. No combination is committed. One added locally puts
     `docs` first, so its layers are shared with `claude-docs`
     (`docs/designs/0194-profile-composition.md §Consequences`). The
     comment above `COMBOS` says so.

4. **Mermaid rendering is gated on a sandbox spike.**
   - The spike (Implementation plan, step 4.3) runs Debian's `chromium` in
     `claude-docs` under the session's exact flags, on both operator
     hosts and in CI. It must not pass `--no-sandbox`.
   - Chromium refuses to start without a usable sandbox unless that flag
     is given. So a successful run of
     `chromium --headless --dump-dom chrome://sandbox` is the evidence,
     and the dumped page records which layers are active.
   - **If it passes:**
     - `profiles/docs/Dockerfile` adds `chromium`, fonts, and
       `@mermaid-js/mermaid-cli` 12.2.0, with `PUPPETEER_SKIP_DOWNLOAD=true`
       and `PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium`.
     - No Puppeteer configuration ships.
   - **If it fails on either host:**
     - The profile ships a parse-only check instead: `mermaid` and `jsdom`
       pinned, behind a small `mmd-check` script in `profiles/docs/`.
     - Rendering waits for its own Case E decision, for example a custom
       seccomp profile.
     - This design does not pre-approve one.
   - **If it passes on the hosts but fails in CI:** the render test is
     tagged `hostfidelity`, and the operator verifies it. This is the
     pattern R-7 and R-8 follow.

5. **PlantUML is deferred.** It brings a JVM for the lowest value per
   unit of effort in scope
   (`docs/planning/0208-documentation-tooling/feasibility.md §Financial`).
   D2 and Graphviz cover the same diagram kinds. It returns as its own
   change if a project needs it.

6. **Tests.**
   - **Container tier:**
     - `T-6`: base checkers. `markdownlint-cli2`, `html-validate`, `mlr`,
       `jq` and `codespell` each accept a valid fixture and reject an
       invalid one.
     - `T-7`: `docs` smoke. `latexmk` builds a two-page document,
       `pandoc` converts Markdown to PDF, `dot`, `d2` and `vale` run on
       fixtures, `chktex` flags a planted warning, and `matplotlib` writes
       a PNG. It is also the `docs` entry in `profile_smoke_command`, so
       `T-4` covers `docs` in any future combination.
     - `T-8`: Mermaid. Under the session's flags (`--cap-drop=ALL`,
       `no-new-privileges`, `--userns=keep-id`), it renders a fixture to
       SVG, or under Decision 4's fallback parse-checks it. It also
       asserts that `chrome://sandbox` reports the namespace sandbox.
   - **Hostonly:**
     - `D-18`: no file under `profiles/` contains `--no-sandbox`. This is
       a regression gate for the
       `docs/planning/0208-documentation-tooling/scope.md §Constraints`
       requirement, and it is negative-controlled before merge.
   - **Container tier, continued:**
     - `T-9`: TeX's restricted shell escape is the default. In
       `claude-docs`, `kpsewhich -var-value=shell_escape` is `p`.
   - **Floors:** `CONTAINER_FLOOR` and `HOSTONLY_FLOOR` rise by the
     number of tests each job selects.

## Security impact

Case E: `profiles/base/Dockerfile` changes. `squid/squid.conf` does not.

| Threat | Change |
|---|---|
| **Tampering (T)** | **Improved for Node.** It moves from an unpinned apt package to a pinned tarball and hash. **Widened for npm.** Two more global packages are pinned by version only, so their transitive dependencies resolve at build time. That is the same exposure `claude` already has. D2 and Vale trust GitHub's TLS and its asset digests, as `rust` trusts `static.rust-lang.org`. |
| **Elevation of Privilege (E)** | **Widened, in `docs` only.** It adds Chromium, a large parser of agent-written input, and TeX. Chromium runs only with its sandbox (Decision 4 and D-18). TeX keeps restricted shell escape (T-9), whose allowed commands have had a CVE before (`docs/planning/0208-documentation-tooling/prior-art.md §Findings`). Base gains only linters, which run no other programs. Node 22 replaces an end-of-life runtime. |
| **Information Disclosure (I)** | **No allowlist change.** Chromium can follow URLs written in a diagram. It does so through Squid when it honours the proxy variables, and until #200 closes, directly when it does not. The `docs` profile therefore does not count the allowlist as a control (workspace known gap). |
| **Denial of Service (D)** | **Widened, within existing limits.** Chromium and TeX can each exhaust the session's 2 GB memory and CPU limits. Those limits are unchanged and contain the damage to the session. |
| **S, R** | No change. |

**Residual.**
- Transitive npm dependencies are unpinned in base.
- Debian packages remain unpinned, as in every profile today.
- Chromium's egress depends on #200.

## Consequences

- Every session gets Node 22 and the checkers, so every profile rebuilds.
  Claude Code runs on the new Node.
- `claude-docs` is the largest image, and the container tier builds it
  on every run. Its size and build time are recorded in step 4's PR
  rather than estimated here.
- A session that needs both a toolchain and the renderers needs a local
  combination, with `docs` first.
- Mermaid rendering may not ship in this series. If it does not, the
  fallback is a parse-only check, and rendering is reopened as a new
  issue.
- Version pins need upkeep: Node, D2, Vale and three npm packages.

## Alternatives considered

- **Everything in `claude-base`.**
  - Attractive: no combinations to define, and the operator's original
    leaning.
  - Breaks: every profile and every combination carries TeX Live and
    Chromium. Each base change is Case E, and nobody else ships renderers
    in a base image
    (`docs/planning/0208-documentation-tooling/prior-art.md §Build vs adopt`).
- **Everything in `docs`, base unchanged except for Node.**
  - Attractive: smallest base change.
  - Breaks: the checkers are useful in every session, and listing `docs`
    in a combination only to lint Markdown costs the full renderer
    weight.
- **Node 22 from NodeSource's apt repository.**
  - Attractive: `apt upgrade` delivers patch releases, and the `gh`
    pattern already exists.
  - Breaks: the version floats within the major release, so two builds
    of the same commit can differ. The tarball follows the `rust` pinning
    pattern.
- **Use mermaid-cli's published image or its Puppeteer configuration.**
  - Attractive: known to work.
  - Breaks: it passes `--no-sandbox` on every run
    (`docs/planning/0208-documentation-tooling/prior-art.md §Findings`).
- **Kroki as a companion container.**
  - Attractive: one service renders every diagram kind.
  - Breaks: it adds a long-running container, a new network path, and a
    JVM. The session renders locally today.
- **TeX Live from `install-tl` with a pinned `tlmgr` repository.**
  - Attractive: current TeX Live, exact control over packages.
  - Breaks: it needs a mirror and a pinning scheme this project does not
    have. Debian's 2022 TeX Live builds full documents.

## Implementation plan

Stacked branches, one PR each, merged bottom-up.

1. `feat/0208-documentation-tooling` (this design)
   1. `docs: design for documentation tooling (#208)`
2. `build/0208-node-22`
   1. `build(base): install Node 22 from the pinned upstream tarball (#208)`
3. `feat/0208-base-checkers`
   1. `feat(base): add Markdown, HTML, CSV and JSON checkers (#208)`, with
      T-6.
4. `feat/0208-docs-profile`
   1. `feat(profiles): add the docs profile (#208)`, with config, T-7 and
      T-9.
   2. `test: forbid --no-sandbox under profiles/ (#208)`, D-18,
      negative-controlled.
   3. The Chromium spike. The operator runs it on both hosts, and the
      result goes in this PR's description. Nothing is committed.
5. `feat/0208-mermaid`
   1. `feat(docs): render Mermaid with a sandboxed Chromium (#208)`, or
      `feat(docs): parse-check Mermaid (#208)`, per the spike. With T-8.
6. `docs/0208-documentation-tooling`
   1. `ci: raise the test floors for documentation tooling (#208)`
   2. `docs: document documentation tooling (closes #208)`. Covers
      `ARCHITECTURE.md`, `docs/user-guide.md`, the security plan and a
      changelog entry.
