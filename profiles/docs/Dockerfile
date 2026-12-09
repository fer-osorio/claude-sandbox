# ── claude-docs
# Extends claude-base with documentation renderers: pandoc, LaTeX for full
# documents, Graphviz, D2, Vale and matplotlib, and mmd-check, a parse-only
# Mermaid check. The checkers every session needs (Markdown, HTML, CSV,
# JSON, spelling) are in claude-base; this profile adds what turns sources
# into PDFs, SVGs and PNGs.
# See docs/designs/0208-documentation-tooling.md, Decision 3.
#
# TeX Live:
#   - Named Debian packages, not scheme-full and not tlmgr. A LaTeX package
#     missing from this set is added here, never installed in a session.
#   - Restricted shell escape (shell_escape = p) is TeX Live's default and
#     is kept; T-9 asserts it.
#
# Supply chain:
#   - D2 and Vale come from their GitHub releases, fetched by exact version
#     and checked against a pinned SHA-256, the digest GitHub reports for
#     the release asset. A mismatch fails the build. To update, take the
#     version and both digests from the new release's assets.
#   - D2's install script is not used: it is a remote script run at build
#     time. The digest pinned here stays under this repository's review.
#   - mmd-check's npm dependencies are installed with `npm ci` from the
#     committed mmd-check/package-lock.json, which pins every transitive
#     package by version and integrity hash. Install scripts do not run.
#
# Mermaid is checked, not rendered. Rendering needs Chromium, whose sandbox
# cannot start under the session's flags: the default seccomp profile
# refuses chroot without CAP_SYS_CHROOT. Chromium is not installed, and
# its sandbox is never switched off (D-18). See the design, Decision 4.
#
# Network at session time: none added. Vale ships no styles, because
# `vale sync` needs hosts the allowlist does not include. A project that
# uses Vale commits its StylesPath.
#
# Build (after claude-base exists):
#   ./build.sh docs
#
# In a combination, list docs first so its layers are shared with
# claude-docs (docs/designs/0194-profile-composition.md, Consequences).
#
# Follows the profile contract (docs/adr/014-the-profile-contract.md), so it
# can also be built on another profile's image: build.sh passes the parent as
# PARENT_IMAGE. The default serves a standalone build.
ARG PARENT_IMAGE=claude-base
FROM ${PARENT_IMAGE}

# ─────────────────────────────────────────────────────────────────────────────
# BUILD ARGUMENTS
# ─────────────────────────────────────────────────────────────────────────────
ARG D2_VERSION=0.10.1
ARG VALE_VERSION=3.30.0

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 1 — Debian renderers
# lmodern is the font pandoc's default LaTeX template asks for.
# ─────────────────────────────────────────────────────────────────────────────
USER root

RUN apt-get update && apt-get install -y --no-install-recommends \
    pandoc \
    texlive-latex-recommended \
    texlive-latex-extra \
    texlive-fonts-recommended \
    texlive-xetex \
    lmodern \
    latexmk \
    chktex \
    graphviz \
    python3-matplotlib \
    && rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 2 — D2 and Vale, pinned by digest
# No SHELL override: it would persist into the next combination member.
# Each pipe below ends in sha256sum, whose status is the pipeline's.
# ─────────────────────────────────────────────────────────────────────────────
RUN arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
        amd64) d2Arch=amd64; valeArch=64-bit; \
               d2Sha256=4a1660ec19c85ff359e7345524f4707bd9884fd891daeea656f5ff8640956403; \
               valeSha256=7405d6da97dc2484650a96fefad003f844ff968def2d7a816e6953f001ab4819 ;; \
        arm64) d2Arch=arm64; valeArch=arm64; \
               d2Sha256=028c6712ea58c40a909b448f1bbfa9fead88a07f16480bee3f6ed6db53ce2c8e; \
               valeSha256=0ca729cfa7bf51f92033c7524a1c8ec9dfe8f6636935de0dc87d8a77ff5b0584 ;; \
        *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac \
    && tmp="$(mktemp -d)" \
    && curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/d2.tar.gz" \
       "https://github.com/terrastruct/d2/releases/download/v${D2_VERSION}/d2-v${D2_VERSION}-linux-${d2Arch}.tar.gz" \
    && echo "${d2Sha256}  $tmp/d2.tar.gz" | sha256sum -c - \
    && tar -xzf "$tmp/d2.tar.gz" -C "$tmp" \
    && install -m 0755 "$tmp/d2-v${D2_VERSION}/bin/d2" /usr/local/bin/d2 \
    && curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/vale.tar.gz" \
       "https://github.com/errata-ai/vale/releases/download/v${VALE_VERSION}/vale_${VALE_VERSION}_Linux_${valeArch}.tar.gz" \
    && echo "${valeSha256}  $tmp/vale.tar.gz" | sha256sum -c - \
    && tar -xzf "$tmp/vale.tar.gz" -C "$tmp" vale \
    && install -m 0755 "$tmp/vale" /usr/local/bin/vale \
    && rm -rf "$tmp" \
    && d2 --version \
    && vale --version

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 3 — mmd-check (mermaid and jsdom, locked)
# Root-owned under /usr/local/lib, so a session cannot change what it loads.
# ─────────────────────────────────────────────────────────────────────────────
COPY mmd-check/ /usr/local/lib/mmd-check/
RUN cd /usr/local/lib/mmd-check \
    && npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
    && npm cache clean --force \
    && chmod 0755 mmd-check.mjs \
    && ln -s /usr/local/lib/mmd-check/mmd-check.mjs /usr/local/bin/mmd-check \
    && printf 'flowchart TD\n  a --> b\n' > /tmp/check.mmd \
    && mmd-check /tmp/check.mmd \
    && rm /tmp/check.mmd

USER claude-agent
