# ── claude-base
# The root of the image hierarchy. Every other image inherits from this one.
#
# Contains only what every project type needs regardless of domain:
#   - Shell utilities and version control (git, gh)
#   - Node.js 22 and npm, from the pinned upstream tarball (Claude Code
#     runtime + web toolchains)
#   - Python 3
#   - Claude Code itself
#   - Documentation checkers: markdownlint-cli2, html-validate, miller, jq,
#     codespell
#
# Web projects use this image directly. No separate claude-web image is needed
# because Vite and Vitest are project-level devDependencies installed via
# "npm install" inside /workspace, not global tools.
#
# Build:
#   docker build --build-arg HOST_UID=$(id -u) -t claude-base ./profiles/base/
FROM debian:bookworm-slim@sha256:abd67ffcfa541b485a3dff59865ab629aa048a6c613e639d36e7456b0b229241

# ─────────────────────────────────────────────────────────────────────────────
# BUILD ARGUMENTS
# HOST_UID must match the UID of the user running Docker on the host so that
# bind-mounted project files are accessible without chown at runtime.
# ─────────────────────────────────────────────────────────────────────────────
ARG HOST_UID=1000

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 1 — APT PACKAGES
# python3-venv is included so per-project virtualenvs work out of the box.
# xz-utils unpacks the Node.js tarball in LAYER 2b.
# ─────────────────────────────────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    git \
    ca-certificates \
    gnupg \
    unzip \
    xz-utils \
    python3 \
    python3-pip \
    python3-venv \
    && rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 2 — GitHub CLI
# Not in the default Debian repos; requires the official GitHub apt keyring.
# ─────────────────────────────────────────────────────────────────────────────
RUN mkdir -p /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
       -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] \
       https://cli.github.com/packages stable main" \
       > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 2b — Node.js
# Bookworm ships Node 18, which is past end of life and older than the
# documentation tools need (>= 22.13). The official tarball is fetched by
# exact version and checked against a pinned SHA-256 from that release's
# SHASUMS256.txt; a mismatch fails the build. node, npm and npx land in
# /usr/local/bin, root-owned. To update, take the version and both hashes
# from https://nodejs.org/dist/v<version>/SHASUMS256.txt.
# See docs/designs/0208-documentation-tooling.md, Decision 1.
# ─────────────────────────────────────────────────────────────────────────────
ARG NODE_VERSION=22.23.5
RUN arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
        amd64) nodeArch=x64; \
               nodeSha256=cdeb8670a0c81f51b4dc4ac61919f9b1ad917b304bf8221eb939570663d240f8 ;; \
        arm64) nodeArch=arm64; \
               nodeSha256=2babb9eb5264860d540849f4b064a6fbdebcdc323657d9d382ce23d313fd5e09 ;; \
        *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac \
    && curl -fsSL --proto '=https' --tlsv1.2 -o /tmp/node.tar.xz \
       "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${nodeArch}.tar.xz" \
    && echo "${nodeSha256}  /tmp/node.tar.xz" | sha256sum -c - \
    && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 --no-same-owner \
    && rm /tmp/node.tar.xz \
    && node --version \
    && npm --version

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 3 — Claude Code
# npm installs to /usr/local/bin/claude — on PATH for all users.
# The native Anthropic installer targets /root/.local/bin, which is not on
# the non-root user's PATH. npm is the correct method inside a Dockerfile.
# ─────────────────────────────────────────────────────────────────────────────
RUN npm install -g @anthropic-ai/claude-code

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 3b — bats-core (test framework)
# Present so a session can run the engine-free `hostonly` tier itself instead
# of extracting helper functions and calling them directly, which exercises
# the awk and sed and none of the bats wiring, tags, or reporting.
#
# Pinned to a commit, not a branch and not a tag: a branch moves by
# definition and a tag can be moved. The tag is cloned for speed, then the
# resolved HEAD is compared against BATS_COMMIT, so a moved tag fails the
# build loudly rather than silently changing the version CI and the image
# agree on. .github/workflows/ci.yml pins the same commit, and D-10 asserts
# the two agree.
# ─────────────────────────────────────────────────────────────────────────────
ARG BATS_VERSION=v1.14.0
ARG BATS_COMMIT=eb7f42f8d608ac693d7a4b67474f6714ea68cfc5
RUN git clone --depth 1 --branch "$BATS_VERSION" \
        https://github.com/bats-core/bats-core.git /tmp/bats-core \
    && cd /tmp/bats-core \
    && test "$(git rev-parse HEAD)" = "$BATS_COMMIT" \
    && ./install.sh /usr/local \
    && cd / \
    && rm -rf /tmp/bats-core \
    && bats --version

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 3c — Documentation checkers
# Checkers for what every session writes: Markdown, HTML, CSV, JSON and
# spelling. Renderers live in the docs profile, not here.
# The npm packages are pinned to an exact version; their transitive
# dependencies resolve at build time, as for Claude Code in LAYER 3.
# See docs/designs/0208-documentation-tooling.md, Decision 2.
# ─────────────────────────────────────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
    codespell \
    jq \
    miller \
    && rm -rf /var/lib/apt/lists/*

ARG MARKDOWNLINT_CLI2_VERSION=0.24.2
ARG HTML_VALIDATE_VERSION=11.27.0
RUN npm install -g \
        "markdownlint-cli2@${MARKDOWNLINT_CLI2_VERSION}" \
        "html-validate@${HTML_VALIDATE_VERSION}" \
    && command -v markdownlint-cli2 > /dev/null \
    && html-validate --version

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 4 — Non-root user
# claude-agent is created with HOST_UID so bind-mounted project files have
# matching ownership. No chown at runtime, no privilege escalation needed.
# Child images that need additional group memberships (e.g. "ods" for HSM
# access) add them in their own layer after inheriting this user.
# ─────────────────────────────────────────────────────────────────────────────
RUN groupadd -r claude-agent \
    && useradd -r -g claude-agent -m -d /home/claude-agent \
               -u $HOST_UID claude-agent

WORKDIR /workspace
RUN chown claude-agent:claude-agent /workspace

# ─────────────────────────────────────────────────────────────────────────────
# LAYER 5 — Entrypoint script for global layer injection
# The script runs as claude-agent (non-root). COPY and chmod run here as root
# because USER claude-agent is set immediately after.
# ─────────────────────────────────────────────────────────────────────────────
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

USER claude-agent

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["claude"]
