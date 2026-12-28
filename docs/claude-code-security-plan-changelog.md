# Security Plan Changelog

A record of every correction and upgrade made to
[`claude-code-security-plan.md`](claude-code-security-plan.md) and the
accompanying implementation files, in chronological order.

Split out of that document in #132, where the entries had reached 71% of it:
a reader wanting the current threat model scrolled past three times as much
history. The plan keeps an index of numbers and titles; the records are here.
Nothing was summarised or removed in the move.

---

### Change 1 — Installation Method Corrected

**Affects:** Phase 1, Dockerfile in Phase 2.1

**What changed:**
The original plan used `npm install -g @anthropic-ai/claude-code` in both
the host installation instructions and the Dockerfile. This was replaced with
the native installer in Phase 1:

```bash
curl -fsSL https://claude.ai/install.sh | bash
```

**Why:** The npm installation method has been officially deprecated by
Anthropic. The native installer produces a self-contained binary that requires
no Node.js runtime, starts faster, and has a more stable auto-updater.

**Note on the Dockerfile:** The native installer proved unreliable in the
Docker build context (see Change 3 below), so the Dockerfile ultimately
retains the npm method. The deprecation applies to host installations;
inside a controlled Dockerfile environment, npm remains functional and
installs to a predictable, standard location.

---

### Change 2 — Host Installation Reframed

**Affects:** Phase 1

**What changed:**
The original plan stated the host installation was "required even if you
later run it primarily inside containers." This was corrected. The host
installation serves exactly one purpose: running the one-time OAuth
authentication flow. It is not required for sandboxed operation itself.

**Why:** The Dockerfile installs Claude Code inside the container image,
which is the actual installation used for all work. The only reason to
install on the host is to obtain credentials that are then injected into
containers as environment variables.

---

### Change 3 — Dockerfile Base Image Changed

**Affects:** Phase 2.1 (Dockerfile)

**What changed:**
The base image was changed from `ubuntu:24.04` to `debian:bookworm-slim`,
and the installation method inside the Dockerfile was kept as npm (not the
native installer). The final working Dockerfile:

```dockerfile
FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y \
    curl git nodejs npm \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g @anthropic-ai/claude-code

ARG HOST_UID=1000
RUN groupadd -r claude-agent && \
    useradd -r -g claude-agent -m -d /home/claude-agent \
    -u $HOST_UID claude-agent

WORKDIR /workspace
RUN chown claude-agent:claude-agent /workspace

USER claude-agent
CMD ["claude"]
```

**Why — two compounding issues discovered during implementation:**

*Issue A:* The native installer placed the `claude` binary in
`/root/.local/bin/`, which is not on the `PATH` of the `claude-agent`
user. The container started but immediately failed with
`executable file not found in $PATH`. The npm method installs to
`/usr/local/bin/claude`, which is always on `PATH` for all users.

*Issue B:* Ubuntu 24.04 pre-creates a user with UID 1000 named `ubuntu`
(a Canonical convention for cloud images). Attempting to create
`claude-agent` at the same UID failed with `useradd: UID 1000 is not unique`.
Debian slim images do not pre-create any UID 1000 user, so the conflict
does not exist.

**Security posture:** Unchanged. Debian bookworm is the upstream base for
Ubuntu; all the same security properties apply. The slim variant has a
smaller attack surface due to fewer pre-installed packages.

---

### Change 4 — `--add-host` Flag Removed

**Affects:** Phase 2.4

**What changed:**
The original plan mentioned Docker's `--add-host` flag as a mechanism for
restricting network connections. This was removed and corrected.

**Why:** `--add-host` adds static entries to a container's `/etc/hosts`
file — it is a DNS convenience tool, not a firewall. It does not prevent
connections to any destination. The section now clearly states that real
outbound restriction requires either `iptables` rules or the Squid proxy.

---

### Change 5 — Network Section Clarified

**Affects:** Phase 2.4, new Phase 2.5

**What changed:**
The network setup section was restructured to clarify that the Docker
network (`claude-net`) is created once and shared across all projects.
Per-project variation lives in the Squid allowlist rules, not in separate
networks. A new Phase 2.5 was added as a bridge to the companion
*Squid Proxy Implementation Guide*.

**Why:** The original text was ambiguous about whether a new network should
be created per project, which would have been unnecessarily complex and
architecturally incorrect.

---

### Change 6 — Entrypoint Script Added (then Superseded)

**Affects:** Phase 2.1 (Dockerfile), start.sh

**What changed:**
During implementation, Claude Code could not write to mounted project files
because the bind-mounted files were owned by the host Fedora user, while
the container process ran as `claude-agent` — a different user. An
entrypoint script was introduced to `chown` the workspace at container
startup:

```bash
#!/bin/bash
chown -R claude-agent:claude-agent /workspace
exec su -s /bin/bash claude-agent -c "$(printf '%q ' "$@")"
```

This was subsequently superseded by Change 3 (UID matching), which
eliminates the ownership mismatch at the design level rather than
patching it at runtime. The entrypoint script is no longer needed
and is not present in the final Dockerfile.

**Why the `chown` approach failed:** The host system runs rootless Docker
(enabled by `sudo usermod -aG docker $USER` on Fedora). In rootless mode,
`root` inside the container maps to the unprivileged host user outside it
via Linux user namespaces. A process cannot `chown` files to a UID that
falls outside its mapped user namespace range, so the operation failed
with `Operation not permitted`.

---

### Change 7 — UID Matching via Build Argument

**Affects:** Phase 2.1 (Dockerfile), build command

**What changed:**
The Dockerfile now accepts a `HOST_UID` build argument and creates
`claude-agent` with that exact UID. The image must be built passing
the host user's UID:

```bash
docker build \
  --build-arg HOST_UID=$(id -u) \
  -t claude-sandbox \
  ~/.claude-sandbox/
```

**Why:** When `claude-agent` inside the container and the user outside it
share the same UID, the Linux kernel treats them as the same owner for
filesystem permission purposes. The bind-mounted project files are already
owned by the correct UID from the container's perspective, requiring no
`chown`, no `sudo`, and no privilege escalation of any kind. This is the
architecturally correct solution — aligning identities rather than granting
extra permissions to work around a mismatch.

**STRIDE mapping:** This change strengthens **Elevation of Privilege (E)**
controls by removing the need for any root operations at container startup,
and it removes the `sudo` availability that was an unintended weakening of
the non-root user control.

---

### Change 8 — Git Safe Directory Behaviour Documented

**Affects:** Phase 6 (Operational Habits) — informational

**What changed:**
No file was modified, but the following operational knowledge was
established during troubleshooting and should be understood:

Git refuses to operate on repositories where the directory owner does not
match the running user (a security feature introduced in Git 2.35.2).
With the UID-matching fix from Change 7 in place, this warning should
not appear. If it does appear, it indicates the image was built without
the correct `HOST_UID`, and the image should be rebuilt rather than
approving the `git config --global --add safe.directory` workaround
Claude Code proposes.

**Security reasoning:** The `git config safe.directory` command addresses
a symptom rather than the cause and persists a configuration change. The
`chmod -R a+w` command that Claude Code also proposed as a workaround
should always be refused — it makes host files world-writable permanently,
weakening **Tampering (T)** controls on your actual Fedora filesystem.

---

### Change 9 — Domain-Specific Toolchain Added to Images
**Affects:** Phase 2 (all sub-sections). Date: 2026-04-09.

**What changed:**
The original plan used a single minimal Dockerfile containing only
`curl`, `git`, `nodejs`, `npm`, and Claude Code. The implementation
files were upgraded to include a full professional toolchain:

- LaTeX (TeX Live): `texlive-latex-extra`, `texlive-fonts-recommended`,
  `texlive-science`, `latexmk`
- Python: `python3`, `python3-pip`, `python3-venv`
- CMake and C++ build tools: `cmake`, `build-essential`, `libgtest-dev`,
  `ninja-build`, `pkg-config`
- Cryptographic / HSM stack: `openssl`, `libssl-dev`, `p11-kit`,
  `p11-kit-modules`, `softhsm2`, `gnutls-bin`
- Database: `sqlite3`, `libsqlite3-dev`
- Version control: `gh` (GitHub CLI, via official apt repository)

GTest requires a separate compilation step on Debian because
`libgtest-dev` ships source only. This is handled at image build time
via `cmake --build` and `cmake --install`.

**Why:** The single minimal image was sufficient for the original
proof-of-concept but did not support real project work. The toolchain
addition was the first step toward the image hierarchy introduced in
Change 10.

**Security posture:** Unchanged. Additional packages increase the
image's attack surface marginally, but all containers remain non-root,
capability-dropped, and network-restricted.

---

### Change 10 — Single Image Replaced by Domain-Specific Image Hierarchy
**Affects:** Phase 2 (restructured entirely). Date: 2026-04-09.

**What changed:**
The single `claude-sandbox` image was replaced by a four-image hierarchy:

```
debian:bookworm-slim
    └── claude-base
            ├── claude-crypto
            ├── claude-systems
            └── claude-research
```

The directory layout changed from a single `Dockerfile` to a structured
set of directories, each with its own `Dockerfile`:

```
~/.claude-sandbox/
├── build.sh
├── start.sh
├── ARCHITECTURE.md
├── base/Dockerfile
├── crypto/Dockerfile
├── systems/Dockerfile
└── research/Dockerfile
```

`start.sh` was updated to accept a second argument selecting the image:
`./start.sh <project_dir> [base|crypto|systems|research]`. It validates
the image name and confirms the image exists before running.

`build.sh` was added to build all images in dependency order, or a
named target plus its dependencies.

Web projects (Vite, Vitest, TypeScript) use `claude-base` directly
because those tools are project-level `devDependencies` installed via
`npm install` in `/workspace` — no separate image is needed.

**Why:** The monolithic image bundled LaTeX, a C++ toolchain, an HSM
stack, and a Python runtime into every container regardless of what the
project actually needed. This violated the principle of least privilege
at the image level: a web project had no reason to carry a PKCS#11
module, and a cryptography project had no reason to carry TeX Live.
Separate images reduce the per-container attack surface and make the
dependency manifest of each container type explicit and auditable.

**ARG inheritance note:** Docker `ARG` values do not inherit across
`FROM`. Each child Dockerfile redeclares `ARG HOST_UID=1000` explicitly.
Omitting this causes the child image to silently use UID 1000 regardless
of the value passed at build time — a silent misconfiguration with no
build error.

**STRIDE mapping:** The hierarchy strengthens **Information Disclosure (I)**
by reducing what tooling is present in any given container. A prompt
injection in a web project cannot invoke PKCS#11 operations because the
relevant libraries are not installed in `claude-base`.

---

### Change 11 — SoftHSM2 Permission and Config Bugs Fixed
**Affects:** `crypto/Dockerfile`. Date: 2026-04-09.

**What changed:**
Two bugs in the initial SoftHSM2 setup were identified and corrected.

**Bug 1 — Wrong group ownership.**
The initial implementation added `claude-agent` to the `root` group to
grant access to the SoftHSM2 token directory. This was replaced with
the correct pattern: add `claude-agent` to the `ods` group (which
`softhsm2` creates on Debian for exactly this purpose), and set the
token directory to `root:ods 0770`. This is structurally identical to
the fix for the same error on a Fedora host machine, documented in
`softhsm2-token-init-error.md`.

**Bug 2 — Missing `SOFTHSM2_CONF`.**
The initial implementation did not set `SOFTHSM2_CONF`. Without it,
`softhsm2-util` falls back to a hardcoded path that may not exist,
producing: `ERROR: Failed to enumerate object store`. The fix uses
Docker's `ENV` instruction rather than a shell `export` because `ENV`
persists into every subsequent build layer and into the running
container. A shell `export` survives only the single `RUN` command
it appears in.

The config file is now written explicitly in the Dockerfile so its
content is auditable from source rather than depending on whatever the
package installer created.

**STRIDE mapping:** Bug 1 fix strengthens **Elevation of Privilege (E)**
by removing an unnecessarily broad group membership. Bug 2 fix is
correctness rather than security, but auditable configuration is a
**Repudiation (R)** control.

---

### Change 12 — Inline Shell Comments Removed from RUN Instructions
**Affects:** All Dockerfiles. Date: 2026-04-09.

**What changed:**
All `#` comments that appeared inside `RUN` command chains (within
backslash-continued lines) were moved above their respective `RUN`
blocks as Dockerfile-level comments.

**Why:** The shell continuation character `\` at the end of a line
means the shell treats the next line as a continuation of the same
command. A `#` character in that context does not reliably start a
comment — behavior varies by shell and context, and commands following
the comment can be silently dropped without a build error. Dockerfile
comments (lines beginning with `#` outside a `RUN`) are parsed by
Docker before any shell is involved and are unambiguously safe.

**Security posture:** No functional change. This is a correctness and
reliability fix that prevents silent command omission during builds.

### Change 13 — Interpreter-Presence Health Check Added to Entrypoint
**Affects:** `base/entrypoint.sh`, `global-claude/CLAUDE.md`, `ARCHITECTURE.md`. Date: 2026-07-04.

**What changed:**
A venv-interpreter presence check was added to `base/entrypoint.sh`, running after the
global-layer injection and before `exec "$@"` on every session start. The check scans
`/workspace` for `.venv` directories (up to `maxdepth 3`) and attempts to execute each
discovered `bin/python3*` binary with `-c ""`. A failure logs a `WARNING` block with the
broken symlink target and a remediation hint; the session continues regardless (warn-only).

Two policy documents were updated in parallel: `global-claude/CLAUDE.md` received an
"Interpreter discipline" section instructing Claude not to create venvs or build artifacts
against ephemerally-installed interpreters; `ARCHITECTURE.md` received a "Boundary with
Strategy A" note at the end of the Strategy B section clarifying that Strategy B is for
evaluation only, not for building durable artifacts.

**Why:** A Python 3.12 venv created during a Strategy B session (`store-transfer-report`,
2026-06-22) persisted to `/workspace`. The next session started from the unmodified
`claude-base` image (Python 3.11 only), leaving the venv's symlink chain broken. The failure
was silent — no existing control surfaced the mismatch until three failed task attempts
localized it. This change converts that silent state into a one-line, timestamped log entry
at a deterministic point on every session start.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Repudiation (R)** | Entrypoint stdout log for interpreter-path mismatches, surfaced at the same deterministic point as the global-layer merge log. Converts a silent multi-step-diagnosis failure into a logged event. |

No other STRIDE category is affected. The check is read-only, introduces no new privilege,
no new mount, and no new attack surface.

### Change 14 — CMake and Node.js Native Addon Staleness Checks Added to Entrypoint
**Affects:** `base/entrypoint.sh`, `ARCHITECTURE.md`. Date: 2026-07-06.

**What changed:**
Two additional staleness checks were added to `base/entrypoint.sh`, running after the
interpreter-presence check (Change 13) and before `exec "$@"` on every session start.

1. **CMake build directory check (Tier 1):** scans `/workspace` for `CMakeCache.txt` files
   (up to `maxdepth 4`). For each, reads the `CMAKE_C_COMPILER:FILEPATH=` and
   `CMAKE_CXX_COMPILER:FILEPATH=` entries via `grep` and tests whether those paths are
   executable with `test -x`. A missing or non-executable compiler path logs a `WARNING` block
   with the cache file path, the stale entry, and a `rm -rf` remediation hint.

2. **Node.js native addon check (Tier 2):** scans `/workspace` for `.node` files under
   `node_modules/` (up to `maxdepth 5`). Each discovered file triggers a presence warning
   noting that the addon is ABI-version-dependent and may fail to load if the Node.js version
   in the image has changed. This is a presence warning, not a correctness assertion — full ABI
   verification would require executing the addon or invoking `readelf`, which introduces
   either untrusted code execution or an unacceptable image surface increase.

Both checks are warn-only (consistent with Change 13) and run in all images universally.
`ARCHITECTURE.md` was updated to document all three artifact check tiers and to formally record
the `ldd` hard architectural limit as Tier 3.

**Why:** Same root cause as Change 13: a path-dependent workspace artifact outlives the
container state it was built against. CMake caches encode absolute compiler paths captured at
configure time; a compiler installed ephemerally (Strategy B) leaves those paths dangling.
Node.js native addons encode the ABI version of the Node binary used to compile them; an image
upgrade silently breaks addons compiled against the prior ABI. Neither failure produces a clear
"rebuild me" message at the point of use — both are now surfaced at session start.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Repudiation (R)** | Entrypoint stdout log for stale CMake toolchain paths and native addon presence, surfaced at the same deterministic session-start point as Changes 12–13. |
| **Tampering (T)** | CMake check reads `CMakeCache.txt` via `grep` with `IFS= read -r`; path values are passed only to `test -x` and `echo` — neither interprets shell metacharacters. No injection risk from crafted `FILEPATH` values. |

No other STRIDE categories are affected. No new privilege, no new mount, no execution of
workspace-resident code.

---

### Change 15 — Squid Network Egress Proxy Actually Implemented
**Affects:** Phase 2.8–2.9, §5 (STRIDE Coverage Map, delta only). Date: 2026-08-04.

**What changed:**
Phase 2.9 and the companion *Squid Proxy Implementation Guide* described a Squid-based
network egress allowlist, but neither `squid/Dockerfile` nor `squid/squid.conf` was ever
committed to the sandbox repository, and `start.sh` had no proxy lifecycle, no
`HTTP_PROXY`/`HTTPS_PROXY` injection, and no reference to Squid at all — Layer 4 of the
five-layer defense described in §3 was a no-op against the tracked tree. This was closed:
`squid/` is now committed, `build.sh` builds `claude-squid` as a new target, and `start.sh`
starts the proxy before the main container, injects the proxy environment variables into it,
and guarantees teardown via `trap ... EXIT` regardless of how the session ends. Full design
and rationale: `docs/designs/0012-squid-proxy-integration.md`.

Two hardening decisions beyond what Phase 2.8–2.9 originally specified:

- **Fail-closed proxy startup.** If `claude-squid` fails to start, the session aborts rather
  than falling back to unrestricted egress. A control that silently degrades to absent on its
  own failure is the anti-pattern this plan has consistently avoided elsewhere (see Change 12).
- **Non-root, capability-dropped proxy container.** The proxy runs as the `proxy` system
  account (uid/gid 13, a standard Debian `base-passwd` account) rather than root, with
  `--cap-drop=ALL`/`--security-opt=no-new-privileges` on its own invocation — consistent with
  the treatment already given to every other container in this architecture.

**Why:** Surfaced by `test_squid_isolation.bats` (Group 3, S-1–S-3) failing at `setup_file()`
because the files it depends on did not exist in the tracked tree. Network egress allowlisting
is named in §3 and Phase 2.8 as the primary control against Information Disclosure via
exfiltration; until this change, that control was documentation only.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Information Disclosure (I)** | Squid allowlist actually built, wired into `build.sh`/`start.sh`, and enforced via `HTTP_PROXY`/`HTTPS_PROXY` injection — previously documented but not present in the tracked tree. Residual, accepted risk: any allowlisted domain remains a potential blind exfiltration channel, since Squid sees only the CONNECT tunnel for HTTPS, not its contents. |
| **Repudiation (R)** | Squid access log (`access_log stdio:/dev/stdout combined`) actually active and captured by Docker's default log driver, joining the Docker and Claude Code session logs named in Phase 5. |
| **Elevation of Privilege (E)** | Non-root execution inside the proxy container; `--cap-drop=ALL`/`--security-opt=no-new-privileges` on the proxy's own runtime invocation. Not present in the original guide. |
| **Denial of Service (D)** | Fail-closed proxy startup is a deliberate, bounded availability cost accepted in exchange for not silently degrading the egress control on proxy failure. |

No other STRIDE category in §5 changes as a result of this work.

---

### Change 16 — Container Engine Migrated from Docker to Rootless Podman/WSL2
**Affects:** Scope, Phase 5 (Audit Logging), §5 (STRIDE Coverage Map, delta only). Date: 2026-08-10.

**What changed:**
`build.sh` and `start.sh` now route every build/run invocation through `$ENGINE`
(default `podman`, rootless under WSL2; `ENGINE=docker` selects Docker instead — fully
supported as a fallback). Three changes travel with the engine swap:

- **Runtime UID matching for the Podman path.** The main session container now adds
  `--userns=keep-id:uid=1000,gid=1000` under Podman, remapping the image's fixed
  `claude-agent` UID onto the actual invoking host UID at run time. The Docker path is
  unchanged — it still matches UID at build time via `HOST_UID` (Change 7).
- **Explicit, size-capped log drivers on both containers, both engines.**
  `--log-driver json-file --log-opt max-size=... --log-opt max-file=...` is now present
  on the proxy container (closing the hygiene gap noted but not implemented in
  `0012-squid-proxy-integration.md` §6.2-R/§9) and on the main session container (closing
  the gap between this document's Phase 5 and the tracked `start.sh`, noted in the same
  Squid SDD passage). Pinned to `json-file` on both engines deliberately, rather than
  relying on differing per-engine defaults.
- **`base/Dockerfile`'s `FROM debian:bookworm-slim` is now digest-pinned**, closing the
  repo-wide gap the Squid SDD deferred to this migration (§5.1).

Full design and rationale: `docs/designs/0025-podman-migration.md`.

**Why:** Podman is daemonless — no root-owned `dockerd` process runs on the host, unlike
even "rootless" Docker's typical desktop configuration. This closes a root-daemon attack
surface this document did not previously address. The Squid sibling-container proxy
pattern (`claude-proxy-$$` on `claude-net`) had never been exercised under anything but
Docker's bridge network; `0012-squid-proxy-integration.md` §7.4 explicitly flagged this as
unvalidated, not merely unmigrated, and deferred its resolution to this change. It is now
confirmed: `ENGINE=podman bats tests/` passes in full, including
`test_squid_isolation.bats` S-1–S-3 under `slirp4netns`.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added or changed |
|---|---|
| **Spoofing (S)** | Sibling-container name resolution for `claude-proxy-$$` confirmed functional under `slirp4netns` (`test_squid_isolation.bats` S-1–S-3 green under `ENGINE=podman`) — previously an open, explicitly unvalidated question. |
| **Tampering (T)** | No change. `squid.conf` remains baked into the image at build time; out of scope for this migration. |
| **Repudiation (R)** | Explicit `--log-driver`/`--log-opt` now present on both the proxy and the main session container, on both engines — closes two previously-flagged gaps (see "What changed"). |
| **Information Disclosure (I)** | No change to the allowlist mechanism itself; confirmed to still hold under the new networking backend by the same S-1–S-3 gate. |
| **Denial of Service (D)** | Fail-closed proxy startup unchanged. Residual, not yet closed: `--memory`/`--cpus` enforcement on the main container depends on cgroups v2 delegation under rootless Podman, which is not exercised by the automated suite — manual confirmation (attempt to exceed `--memory`, observe an OOM-kill) is a tracked action item, not yet performed. **Resolved — see Change 17**, which found this gap genuinely present and fixed it. **Change 18** found and closed a second, narrower gap in the same area: Podman's own OOM *reporting* (not enforcement) is unreliable under this host's cgroup layout. |
| **Elevation of Privilege (E)** | Primary contribution of this change: no root-owned daemon process on the host. `--cap-drop=ALL`/`--security-opt=no-new-privileges` retained unchanged on both containers, on both engines — under rootless Podman these now defend against within-namespace capability gain rather than a host-root escape, which rootless execution already prevents structurally. Runtime UID matching via `--userns=keep-id` (Podman path only) replaces build-time `HOST_UID` matching (Change 7) for that path only; the Docker path is unchanged. |

No other STRIDE category in §5 changes as a result of this work.

---

### Change 17 — cgroups v2 Memory Delegation Gap Found and Fixed
**Affects:** Change 16 (Denial of Service row), `BUILDING.md`. Date: 2026-08-11.

**What changed:**
Change 16 flagged, but had not yet confirmed, that `--memory`/`--cpus` enforcement on
the main session container depends on cgroups v2 delegation under rootless Podman. The
operator ran the manual smoke test that entry called for (exceed `--memory=100m`,
expect an OOM-kill) and reproduced exactly the predicted failure mode: the process was
killed (`exit 137`), but `podman inspect --format '{{.State.OOMKilled}}'` reported
`false`.

Root cause: WSL2's default `user@.service` does not delegate the `memory` cgroup
controller down to the user's own session by default — present in
`/sys/fs/cgroup/cgroup.controllers` (machine-wide availability) but absent from
`/sys/fs/cgroup/user.slice/user-<uid>.slice/cgroup.subtree_control` (delegated
availability). Without delegation, the container's own `memory.max` is never actually
wired up; the SIGKILL that was observed came from a different, unscoped boundary, which
is also why it was never recorded against the container's own cgroup. `BUILDING.md`'s
original Podman-prerequisites check only verified machine-wide availability — necessary
but not sufficient — and has been corrected to check the actual delegation chain.

Fix: a `Delegate=memory pids cpu io` drop-in for `user@.service`
(`/etc/systemd/system/user@.service.d/delegate.conf`), requiring a full WSL2 restart to
take effect (documented in `BUILDING.md`).

**Why:** `--memory`/`--cpus` silently becoming no-ops is a Denial-of-Service-relevant
regression from the Docker path's previously-working behavior, and — more subtly — a
resource limit that Podman's own tooling reports as never having fired is exactly the
kind of silently-degraded control this plan has consistently treated as unacceptable
elsewhere (Change 12, `0012-squid-proxy-integration.md` §6.3).

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Denial of Service (D)** | `--memory`/`--cpus` enforcement on the main session container now actually holds under rootless Podman/WSL2, closing the item Change 16 left open. Regression-tested going forward by `tests/test_runtime_posture.bats` R-6, so environment drift (e.g. a delegation drop-in lost across a host rebuild) is caught by `bats tests/` rather than requiring another manual smoke test. |

No other STRIDE category in §5 changes as a result of this work.

---

### Change 18 — Podman's `conmon` OOM Marker File Written to the Wrong Directory
**Affects:** Change 16 and Change 17 (Denial of Service row), `tests/test_runtime_posture.bats`. Date: 2026-08-13.

**What changed:**
After the Change 17 delegation fix, the operator re-ran R-6 and it still failed — but on
a different assertion than before, indicating a different underlying cause. Diagnosis
this time ruled *enforcement* fully in:

- `memory.max` on the container's actual leaf cgroup
  (`.../user@<uid>.service/user.slice/libpod-<id>.scope/container/memory.max`) correctly
  reflects the configured `--memory` limit.
- Kernel `dmesg` records a genuine `Memory cgroup out of memory: Killed process ...`
  entry for the offending process, with `anon-rss` consistently pinned near the
  configured limit — airtight, engine-independent proof the kernel enforced it.

But `podman inspect --format '{{.State.OOMKilled}}'` remains `false`. Investigating why
turned up an unrelated-looking clue: an empty file literally named `oom` appearing in
the operator's working directory after every R-6 run. That file is the actual
mechanism Podman uses for OOM bookkeeping — `conmon` (the per-container monitor
process) watches the container's `memory.events` file itself, and when it observes
`oom_kill` increment, it writes an empty `oom` marker file as a record of that; `podman
inspect`/`wait` later check for that marker's presence at the container's expected
exit/state directory to populate `.State.OOMKilled`. So `conmon` **did** correctly
detect the kill — the marker file being created at all is proof of that. The bug is
that under this host's rootless setup, the marker lands in `conmon`'s own current
working directory (wherever `podman run` was invoked from) rather than the container's
real exit/state directory, so Podman's own inspect logic checks the correct path,
finds nothing there, and reports `false`. This is a path-resolution bug in *where the
evidence gets written*, not a failure to detect the OOM, and not a cgroups delegation
issue — no further delegation configuration fixes it (Change 17's fix was already
correct and complete).

Fix: `tests/test_runtime_posture.bats` R-6 no longer asserts on `.State.OOMKilled`.
It asserts only on `exit 137`, the one signal already confirmed (via `dmesg`) to
reliably indicate a genuine cgroup-triggered kill in this environment.

**Why:** Chasing further cgroups configuration would not have closed this gap — the
kernel enforcement was already correct, and the failure was purely in where `conmon`
happened to write its own bookkeeping file. Asserting on a summary field that's proven
unreliable under this host's layout would make R-6 either permanently red (masking a
passing control) or, worse, tempt a future change to weaken the test to "pass" rather
than reflecting reality. Asserting on the kernel-verified signal instead keeps the test
meaningful. Same rationale as the R-2 fix earlier on this branch: prefer ground truth
(kernel state, `/proc`) over an engine's own inspect metadata whenever the two diverge.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Denial of Service (D)** | No change to the actual control — `--memory` enforcement was already correct (Change 17), and `conmon` does correctly detect the OOM kill. This closes a test-fidelity gap: R-6 now asserts on a signal (kernel exit code, cross-checked manually via `dmesg`) that is actually reliable under this host's cgroup layout, instead of a Podman-reported field left stale by a `conmon` marker-file path bug. |

No other STRIDE category in §5 changes as a result of this work.

---

### Change 19 — Podman SELinux Mount-Labeling Gap on `/workspace`
**Affects:** Change 16 (`start.sh` mount invocations), `docs/designs/0025-podman-migration.md` §6.2 (Tampering) and §9, `BUILDING.md`, `tests/test_runtime_posture.bats`. Date: 2026-08-14.

**What changed:**
An operator reported that from inside a running session, `/workspace` and every file
under it were unreadable and unwritable — `ls`, `stat`, `cat`, and the Write tool's temp
file all failed with `EACCES`, even though the path was owned by `claude-agent` (uid
1000) with mode `0755`. Investigation found the operator's host filesystem is `btrfs`
mounted with the `seclabel` option — SELinux is enforcing at the kernel level. Podman
does not automatically relabel bind-mounted host directories: unless a mount is
explicitly relabeled, it keeps its original SELinux context, and the container's
type-enforcement policy denies access to it regardless of correct POSIX bits — a
mandatory-access-control layer that sits above standard Unix permissions and is
invisible to `stat`/`ls -la`.

`start.sh`'s three `--mount type=bind,...` invocations (`/workspace`,
`/run/claude-global`, `/run/claude-overlay`) have never carried a relabel option — the
mount block is byte-identical from before Change 16 through the merged Podman
migration. This was a latent gap the whole time; it simply never mattered under the
prior Docker-only default, and only became symptomatic once Change 16 flipped the
default engine to Podman on an SELinux-enforcing host. `0025-podman-migration.md` never
analyzed volume labeling as a Docker→Podman delta, so it wasn't caught in that review.

Fix: `start.sh` now appends `,relabel=shared` to all three `--mount type=bind,...`
strings, gated on `ENGINE=podman` (Docker's `--mount` has no relabel suboption — only
the legacy `-v host:container:z` syntax does — so the Docker fallback path is
unchanged). `shared` (Podman's `:z`) was chosen over `private` (`:Z`): `GLOBAL_BASE`/
`GLOBAL_OVERLAY` are mounted by every concurrent session by design, and `/workspace`
itself can be mounted by two sessions against the same project directory — `private`
relabeling assigns an exclusive MCS category per container and is documented to
invalidate a prior container's access when a second container relabels the same host
path, which `shared` avoids. On a host where SELinux isn't enforcing, Podman's relabel
logic is a no-op, so this is safe to apply unconditionally under `ENGINE=podman`.

**Why:** `EACCES` on the project root makes the sandbox entirely unusable, not merely
less secure — this is a fail-shut usability break masquerading as a permissions bug,
discovered only because an operator happened to be running on an SELinux-enforcing
host. `relabel=shared` does have a real cost worth stating plainly: it drops these
paths to the generic, non-exclusive `container_file_t` context, removing SELinux
MCS-based isolation between claude-sandbox sessions and any other container on the
host also using shared context. This is accepted because SELinux MCS separation was
never the primary isolation boundary for these paths — `--cap-drop=ALL`, non-root
execution, `--security-opt no-new-privileges`, and per-session mount namespacing
already do that work (§3, Layered Defense Architecture); SELinux relabeling here
restores basic access, it doesn't newly rely on SELinux as the load-bearing control.

**Residual, not yet closed:** the Scope section above lists rootless Docker on Fedora
(also commonly SELinux-enforcing) as a fully supported fallback via `ENGINE=docker`.
The same underlying bug is presumed to still be present on that path — Docker's
`--mount` has no equivalent to `relabel=`, so fixing it would mean diverging the
mount-construction mechanism per engine (e.g. switching Docker to the legacy `-v
...:z` form). Tracked as an open question in `0025-podman-migration.md` §9, not fixed here.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Tampering (T)** | Bind mounts are now genuinely accessible under Podman on SELinux-enforcing hosts, closing an unintended over-restriction. Trade-off: `relabel=shared` removes SELinux MCS-based isolation on these specific paths from other shared-context containers on the host — accepted per the "Why" rationale above, since capability-drop/non-root/no-new-privileges/mount-namespacing remain the primary boundary. Regression-tested going forward by `tests/test_runtime_posture.bats` R-7/R-8 (skipped, not silently passed, on non-SELinux-enforcing hosts). |
| **Denial of Service (D)** | Restores basic sandbox availability on affected hosts; not a new DoS control. |

No other STRIDE category in §5 changes as a result of this work. The Docker-path
residual noted above remains open.

---

### Change 20 — Commit-msg Hook Drift Detection at Session Start
**Affects:** `base/entrypoint.sh`, `global-claude/skills/commit-hook-setup/SKILL.md`. Date: 2026-09-02.

**What changed:**
The commit-msg hook branch in `base/entrypoint.sh` no longer skips whenever a hook
is already present. It now compares the installed `/workspace/.git/hooks/commit-msg`
against the shipped copy in `~/.claude/hooks/` and logs one of three outcomes: `OK`
when they match, a `WARNING` block when they differ, or an install when none exists.
The check remains warn-only — a difference is never resolved automatically, and the
existing hook is never replaced or deleted.

A missing-source branch was added alongside it. The previous `cp` was unguarded, so
with the global layer absent — a state the entrypoint warns about and continues past
during injection — `set -euo pipefail` aborted the script before `exec "$@"` and the
container failed to start. That path now warns and continues.

Content comparison was chosen over a version marker in the hook. A marker has to be
remembered on every edit, and one that was not bumped is indistinguishable from a
hook that is current — the failure mode this change exists to close, reintroduced one
level up. The entrypoint deliberately does not classify what a difference means:
distinguishing a stale hook from a deliberate local customisation requires running it,
which is what the probes in the commit-hook-setup skill do.

**Why:** the hook shipped in the global layer was widened to reject tool-generated
attribution as a class rather than one literal trailer (issue #45). Because the
entrypoint installed only into repositories that had never had a hook, that fix
reached none of the repositories already using one, and no signal existed that a
copy was stale. This repository was itself an instance: its installed hook predated
the change, accepted a `Generated with ...` footer, and nothing detected it.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Repudiation (R)** | Divergence between the shipped and installed commit-msg hook is surfaced as a logged event at a deterministic point on every session start, at the same place as the global-layer merge log. Converts an indefinitely silent state into a one-line record. |
| **Denial of Service (D)** | The unguarded `cp` on the install path could abort the entrypoint before `exec "$@"` when the global layer was absent, preventing container start. Guarded; the entrypoint's warn-only contract now holds across every branch of this check. |

No other STRIDE category is affected. The check reads two files and writes nothing;
it introduces no new mount, no new privilege, and no new network surface.

**Residual, not yet closed:**
- The entrypoint detects *difference*, not *correctness*. A hook identical to the
  shipped one is reported `OK` regardless of what that shipped hook enforces.
- An operator with a deliberately customised hook is warned on every session start.
  A warning that is expected is a warning that gets ignored, which degrades the
  control for exactly the users who understood it.
- Both the entrypoint and the setup skill assume hooks live at `.git/hooks/`. Git's
  `core.hooksPath` redirects them elsewhere, in which case the file being compared
  is not the file git runs. Unset in this repository; undetected if set. Closed by Change 21.
- `git commit --no-verify` bypasses the hook entirely. This control governs the
  hook's contents, never its invocation.

---

### Change 21 — Hooks Directory Resolved Instead of Assumed
**Affects:** `base/entrypoint.sh`, `global-claude/skills/commit-hook-setup/SKILL.md`. Date: 2026-09-02.

**What changed:**
Both the entrypoint check added in Change 20 and the setup skill's probes hardcoded
`/workspace/.git/hooks`. They now resolve the directory git will actually use, via
`git rev-parse --git-path hooks`, and fall back to reporting "not a git repository"
only when that resolution fails. The entrypoint additionally logs the resolved path
whenever it is not the default, so an operator who redirected hooks can see which
file was inspected.

**Why:** the hardcoded path missed two shapes, both silently, and the first was
worse than a miss.

With `core.hooksPath` set, the previous code installed a hook at
`.git/hooks/commit-msg` — a file git never executes — and reported success, while
the hook git does run was left unexamined. That is not a gap in coverage but a
false assurance: the log said the control was in place.

In a linked worktree or submodule, `.git` is a file holding a `gitdir:` pointer
rather than a directory. The `[ -d /workspace/.git ]` test therefore concluded
there was no repository and skipped the entire check, printing "No .git directory
found" at an operator standing in one. This required no misconfiguration; any
operator running the sandbox against a worktree got unenforced commits and a
message explaining why that was expected.

Both were verified against the previous implementation before the change and
against the new one after.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control added |
|---|---|
| **Repudiation (R)** | The drift check introduced in Change 20 now inspects the file git executes rather than a path assumed to be it, so its `OK` and `WARNING` records describe the enforcing artifact. Previously an `OK` could refer to a file with no bearing on any commit. |
| **Tampering (T)** | Partially offsetting, and recorded rather than glossed: the install path now writes to a directory derived from repository configuration instead of a fixed literal. A repository whose `core.hooksPath` points outside itself will have the hook installed there. Bounded by the container's existing posture — non-root, `--cap-drop=ALL`, no writes outside what `claude-agent` can reach — and by the operator having chosen to mount that repository. |

No other STRIDE category is affected.

**Residual, not yet closed:**
- `git commit --no-verify` still bypasses hooks entirely, whatever path they live
  at. This governs which file is inspected, never whether git consults it.
- The two remaining residuals from Change 20 stand: the check compares contents
  and cannot judge correctness, and an operator with a deliberately customised
  hook is warned every session.

---

### Change 22 — Deny List Moved to the Path Claude Code Actually Reads
**Affects:** `settings.json` → `.claude/settings.json`, `tests/test_global_layer.bats`,
`check-auto-memory.sh`. Date: 2026-09-04.

**What changed:**
This repository's `permissions.deny` list lived at `settings.json` in the repository
root. Claude Code reads project-scope settings from `<project>/.claude/settings.json`;
`/workspace/.claude/` did not exist, and no other mechanism injected those rules. The
file has been moved to `.claude/settings.json`. Its contents are unchanged.

Phase 3 above already gave the correct location, so this was a placement defect in this
repository rather than a wrong instruction. It affects only this repository: a mounted
project that followed Phase 3 was always enforced.

**Why:** the third layer of the defense architecture was inert, and the coverage map in
§5 counted it as present. Found while running the settings-scope gate for the auto-memory
seeding design, where two probe arms carrying an identical rule at the two paths produced
opposite outcomes — denied at `.claude/settings.json`, not denied at the repository root.
Reproduced 2026-09-04 from the shipped `deny-path` probe in a `start.sh` session, so the
finding does not rest on the one-off run that surfaced it.

**Why the existing checks did not catch it:**
G-6 asserted that `Write(/run/*)` appeared in the file. That assertion cannot fail when
the file is somewhere nothing loads it, because it never asks whether anything does. The
smoke test in `docs/plans/0003-global-layer-injection-v1.md` §Phase 6 Test 6 would
have caught it, but a write to `/run/claude-global` also fails at the OS level against
the readonly mount, so a pass there did not distinguish the application gate from the
mount. Presence was read as function, twice.

G-6 now asserts the location as well as the content, and fails if a root-level copy
reappears. `./check-auto-memory.sh deny-path` covers the half G-6 structurally cannot:
it drives real turns to establish which path is enforced. The two are a pair, and the
defect survived because only the weaker one existed.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control restored |
|---|---|
| **Information Disclosure (I)** | `Bash(curl *)`, `Bash(wget *)`, `Bash(nc *)`, `Bash(ssh *)` and `Bash(scp *)` are now refused at the application layer for sessions mounting this repository. Previously the Squid allowlist was the only gate on egress from this project — one layer where §5 recorded two. |
| **Tampering (T)** | `Write(../*)`, `Write(/run/*)`, `Bash(rm -rf *)`, `Bash(git remote *)` and `Bash(git push *)` likewise. The mount scope and the readonly bind on `/run/claude-*` were carrying this alone. |

No category is newly exposed: this restores a layer rather than adding one, and no
control was removed. The interval during which it was inert is bounded by the layers
that were in force throughout — Squid's egress allowlist, `--cap-drop=ALL`, non-root,
`no-new-privileges`, and the mount scope. Defense in depth did its job; the accounting
of it did not.

**Operational consequence, stated because it is new behaviour:**
these rules have never actually applied to a session in this repository. From this
change on they do, and `Bash(git push *)` and `Bash(git remote *)` are among them —
pushing and remote manipulation are operator actions taken outside the container. This
is the list working as written, not a regression to be worked around.

The contents were kept byte-for-byte rather than revised in the same change, deliberately.
The list was authored in May against a mechanism that never ran it, so there is no
operating experience behind any individual rule yet. What stays, what goes and what is
missing is to be decided from observed friction once the rules actually bite — an
evidenced change later, not a pre-emptive one now.

**Residual, not yet closed:**
- `deny-path` needs credentials, so it cannot run in `bats tests/` or in CI. It is an
  operator-run diagnostic, and nothing forces it to be re-run after a Claude Code
  upgrade changes which paths are loaded.
- G-6 still checks one rule (`Write(/run/*)`) as a proxy for the whole list. A rule
  deleted from the file individually would not fail it.
- No check confirms that the rules are enforced for the *mounted project* in a live
  session; `deny-path` establishes the property in a scratch directory instead.

---

### Change 23 — Documented Credential Flow Replaced With the Real One
**Affects:** this document (Phases 1 and 4), `docs/user-guide.md`. Date: 2026-09-04.

**What changed:**
Phase 1 said host credentials "will be injected into containers as environment
variables (see Phase 4), so you never need to re-authenticate per session", and
Phase 4 gave `--env ANTHROPIC_API_KEY` as the mechanism. Neither describes this
project. `start.sh` passes only `GH_TOKEN`; `~/.claude` is not mounted; containers
run `--rm`. A session is authenticated because a human logged into it from inside
the container, and that login does not survive the session.

Phase 4 now says so, and keeps the API-key path as an explicitly-not-taken option
with its trade recorded. Phase 1 is retitled optional, since obtaining a host
credential was its stated purpose and that credential reaches nothing. The user
guide gains an "Authenticating a session" section, which it had no equivalent of.

**Why:** the documented flow read as implemented, so work built against it failed
at the point of use — `check-auto-memory.sh deny-scope` was written to require
`ANTHROPIC_API_KEY` and turned out to be unrunnable (issue #75, fixed in 358c5b0
by reusing a live session's login). Documentation that describes a mechanism the
project does not have is not merely stale; it is actively load-bearing for anyone
building on it.

**STRIDE mapping (delta only):**

No control changed, so no category moves. Recording what is true does alter one
line of the §5 map's reading: **Information Disclosure (I)** is better than the old
text implied, not worse — no long-lived Anthropic credential exists in container
environment state, because the flow that would have put it there was never built.

**Residual, not yet closed:**
- Per-session login is friction with no mitigation offered here. Removing it means
  adopting the API-key path, which is a Case E change to the launch path.
- Nothing tests these claims. That `start.sh` passes only `GH_TOKEN` is asserted by
  reading it, and a future change adding a credential to the launch path would not
  fail anything. Compare Change 22: the same shape of gap, one layer up.

---

### Change 24 — Planning-Research Tier Added to the Squid Allowlist
**Affects:** §3 (Layer 4), §5 (STRIDE Coverage Map, delta only), `squid/squid.conf`,
`tests/test_squid_isolation.bats`. Date: 2026-09-07. Issue #91.

**What changed:**
Three `dstdomain` entries added to `squid/squid.conf` under a new
`planning-research` tier — `arxiv.org`, `datatracker.ietf.org`,
`www.rfc-editor.org` — with `tests/test_squid_isolation.bats` S-7/S-8/S-9
asserting each reaches `TCP_TUNNEL/200`. No mechanism is new: same
`dstdomain` exact-match discipline, same shared config, no `dstdom_regex`,
no per-profile split.

**Why:** `swe-prior-art-research` owns `docs/planning/prior-art.md` in the
ADR 002 contract and is the only research skill wired into it. Its
primary/technical source tier was unreachable — `WebFetch` against a cited
paper or RFC was refused at the proxy — while `WebSearch` kept working,
because it executes server-side and never transits this container's network
stack (already recorded as F-6 in `0035-auto-memory-seeding-step-zero.md`). The
skill could discover sources and not read them.

Two claims from the draft design behind this work were probed and
**disproved**; recorded here so they are not carried forward:

- **`claude.ai` is not required and was not added.** The draft held that
  `WebFetch`'s domain-safety preflight calls `claude.ai/api/web/domain_info`,
  that the missing entry denies it, and that this likely broke `WebFetch` for
  every URL. `claude.ai` is indeed proxy-refused — and a `WebFetch` against
  the allowlisted `code.claude.com` succeeded anyway, returning full page
  content. The preflight is not a hard gate from inside this container.
- **`docs.anthropic.com` is not broken.** An observed `Socket is closed`
  against it did not reproduce; the same URL returns a clean 301 to
  `code.claude.com`, and the apex redirects to `platform.claude.com`. Both
  targets are already allowlisted. Transient failure, not a config gap.

The same probing established, against the prior assumption, that `WebFetch`'s
content retrieval **does** transit `HTTP_PROXY`/`HTTPS_PROXY`: a fetch of
`arxiv.org` before this change returned `proxy refused the connection`. That
is what makes `squid.conf` the correct control point for this gap.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control changed |
|---|---|
| **Information Disclosure (I)** | Three new blind-tunnel exfiltration channels, in the same accepted-risk class already recorded for the reference tier in Change 15 and `0012-squid-proxy-integration.md` §6.2-I: Squid sees only the CONNECT tunnel for HTTPS, so it restricts destination, never content. This is an incremental addition to an accepted risk, not a new category. It is stated rather than left implicit because "three more domains" is exactly the increment that accumulates without review. |
| **Repudiation (R)** | Unchanged and still one-sided. Fetches to the new domains appear in the Squid access log; the `WebSearch` queries that found them do not, and cannot, because that tool never reaches this container. Widening what is fetchable therefore widens the fetch log without widening the search log — the visibility gap named in §5 gets proportionally larger, not smaller. Nothing here closes it. |

No other STRIDE category changes: no new surface is writable, no privilege
boundary moves, no failure mode is introduced, and the proxy's fail-closed
startup is untouched.

**Residual, not yet closed:**
- **Exclusions are policy, not mechanism.** HN, Stack Overflow, Reddit,
  LinkedIn, X, `dl.acm.org` and `ieeexplore.ieee.org` are excluded by a
  comment in `squid.conf` and by nobody having added them. Default-deny means
  an *unlisted* domain is refused, so the exclusion holds today — but a future
  entry added by mistake fails no test. The suite asserts what is reachable,
  never what must stay unreachable.
- **Nothing constrains which allowed domain a session fetches.** Squid gates
  the destination; it cannot distinguish retrieving a paper from posting to an
  attacker-controlled path on the same host. Pre-existing, and the reason the
  draft design proposed an application-layer gate — see the next item.
- **`WebSearch` remains ungated and unlogged locally.** The
  `PreToolUse`-hook layer intended to close it is not built, and the draft's
  schema for it does not hold: `permissions.allow` merges across settings
  scopes rather than being overridden by managed settings, so a managed
  allow-list pre-approves rather than restricts. The key that would close it,
  `allowManagedPermissionRulesOnly`, is managed-scope-only and all-or-nothing
  — enabling it makes managed settings the sole source of permission rules and
  would silently drop the deny block Change 22 moved into `.claude/settings.json`.
  That needs its own Case E design pass, not an increment on this one.
- **Claude Code is unpinned** (`base/Dockerfile`, `npm install -g
  @anthropic-ai/claude-code`, no version). Any settings-schema behaviour
  verified for that future design would be verified against whatever npm
  served at last build.

---

### Change 25 — `bats` Added to the Base Image and Pinned in Both Places
**Affects:** §5 (STRIDE Coverage Map, delta only), `base/Dockerfile`,
`.github/workflows/ci.yml`, `BUILDING.md`, `tests/test_docs_integrity.bats`.
Date: 2026-09-17. Issue #118.

**What changed:**
`base/Dockerfile` gains a layer installing `bats-core` to `/usr/local`: the
tag `v1.14.0` is cloned for speed, then the resolved `HEAD` is compared
against a pinned commit, so a moved tag fails the build instead of silently
changing the version. `.github/workflows/ci.yml` replaces an unpinned
`git clone --depth 1` of the default branch with the same pinned commit.
D-10 asserts the two pins agree. `BUILDING.md` points at `base/Dockerfile`
for the values rather than repeating them, so there is no third literal.

**Why:**
Two independent problems, fixed together because fixing one alone makes the
other worse.

`bats` was a host-only prerequisite, so a session could verify a check's
logic only by extracting its helper functions and calling them directly —
which exercises the `awk` and `sed` and none of the bats wiring, tags, or
reporting. 34 of 68 tests need no container engine and no image; those now
run from inside a session. The concrete failure this removes: while adding
P-0c, four negative-control probes against deliberately broken templates all
reported nothing, because the extraction harness had not exported
`TEMPLATE_DIR` and every check passed over an empty set. Real bats sets it at
the top of the file. That error was caught only because four probes going
silent at once is implausible, which is not a mechanism.

Separately, CI installed whatever the default branch held at run time. The
version behind a given green run was never recorded, and the gate could
change without anyone touching this repository. An image has to pin to be
reproducible at all, so pinning only the image would have made it stricter
than the authoritative gate — the two would drift by construction.

**Which image, and why `base` rather than a profile image:**
`base/Dockerfile` reaches every session and every profile, at the cost of
carrying a shell test framework in the crypto and research images, which
will not use it. A profile image (`systems/`) would sit beside `cmake`,
`clang` and `lcov` and stay outside Case E's literal trigger — but `start.sh`
defaults to `base`, so this repository would have to be registered under that
profile to run its own suite, pulling a C++ toolchain to run shell tests, and
crypto and research sessions would still have none. The cost of the chosen
option is image size. The cost of the alternative is that the capability is
missing exactly where it is wanted.

Worth naming rather than leaving implicit: a profile `Dockerfile` governs what
a container process can do just as `base/Dockerfile` does, but Case E's trigger
list names only the latter. Either the list is incomplete or the omission is
deliberate, and nobody has said which. This change does not settle it.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control changed |
|---|---|
| **Spoofing (S)** | **Improved.** §5's Spoofing row names "pin dependency versions" as its control, and CI was violating it: an unpinned default-branch clone piped into `sudo ./install.sh`. An upstream compromise, or a force-push to that branch, would have executed attacker-controlled code as root on the runner and baked an arbitrary `bats` into the image, with nothing recording which version ran. Pinning to a commit closes the substitution path. It does not close trust in the object itself — see residual. |
| **Elevation of Privilege (E)** | **No change.** `bats` is Bash scripts installed root-owned under `/usr/local`, with no setuid bit and no daemon. The container already ships `bash`, `python3` and `npm`, so no new interpreter class appears; the process running it is still `claude-agent`, and `/usr/local` is not writable at runtime. |
| **Tampering (T)** | **No change at runtime.** The install happens at build time as root, before `USER claude-agent`. Nothing new is writable by the session. |

No other category changes: no network surface is added at runtime (the clone
is a build-time operation on the host, outside the sandbox, so the Squid
allowlist does not govern it and is untouched), no privilege boundary moves,
and no resource limit is affected.

**Residual, not yet closed:**
- **A commit pin is not signature verification.** Trust reduces to "GitHub
  served the correct object for this SHA". Git's SHA-1 object naming is the
  integrity mechanism, and nothing here verifies a maintainer signature or a
  release attestation. This is strictly better than an unpinned branch and
  strictly weaker than a verified artifact.
- **Nothing observes that the built image actually contains that commit.**
  D-10 compares two literals in two files; confirming the installed `bats` is
  the pinned one requires running the built image, which is engine-gated and
  therefore outside CI. The pin is asserted, not observed — the same shape of
  gap as #113, one layer down.
- **A distro-package install still diverges.** `BUILDING.md` continues to
  offer `apt-get install bats`, which is a different version. Tolerable for
  local iteration, and stated there, but it means "passes locally" and
  "passes in CI" are not the same claim.
- **Claude Code in the same file remains unpinned**, as recorded under
  Change 24. This change pins a test framework and leaves the agent itself
  floating; the asymmetry is deliberate only in that it was out of scope.
- **Image size grows for every profile**, including the two that will never
  invoke it.

---

### Change 26 — Per-Project Encrypted Credential Store
**Affects:** §4 (Phase 4, rewritten), §5 (STRIDE Coverage Map, delta only),
`start.sh`, `creds.sh`, `.gitignore`, `BUILDING.md`,
`tests/test_config.bats`. Date: 2026-09-21. Issue #129.

**What changed:**
`start.sh` no longer takes its credentials from whatever the launching shell
holds. A per-project file, encrypted with `age` to a single X25519 identity
and named for the SHA-256 of the resolved `PROJECT_DIR`, is decrypted on the
host at launch; each `KEY=value` is exported into `start.sh`'s own process and
forwarded by name. The identity is passphrase-wrapped at rest and is unwrapped
only into a file descriptor — never a variable, never a file. `creds.sh`
manages the store. The ambient `GH_TOKEN` path is untouched.

**Why:**
One credential, unscoped, unencrypted, and with nowhere to put a second. The
container's exposure was never the problem and is deliberately unchanged; the
problem was the source. See
`docs/planning/0129-encrypted-credential-store/scope.md` §Problem statement.

**Where the store lives, and why it moved:**
The Planning scope put it at `credentials/` inside this repository,
gitignored. Design rejected that. `$PROJECT_DIR` is bind-mounted at
`/workspace`, and opening a session on claude-sandbox itself — routine — makes
the repository the project, so the store would be mounted and read by the
agent's own Bash tool: ciphertext, wrapped identity and the project index
together. `.gitignore` governs tracking, not mounting. The store now defaults
outside the repository, and `start.sh` aborts if the resolved store lies
inside the project directory.

**On Case E:** `start.sh` is on none of Case E's four trigger paths, so this
is Case C and the STRIDE analysis here is owed rather than triggered — Phase 4
described a `GH_TOKEN`-only flow that this change falsifies. Whether the
trigger list should name `start.sh`, which decides what enters a container's
environment, is the same open question Change 25 raised one layer down about
profile `Dockerfile`s. This change does not settle it either.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control changed |
|---|---|
| **Information Disclosure (I)** | **Improved, on the host side only.** Credentials leave the operator's shell environment and shell history and sit encrypted at rest under a passphrase-wrapped identity. Scoping per project also bounds what one session can reach: a compromised session sees that project's credentials, not everything the shell happened to export. **Unchanged inside the container** — see residual. |
| **Tampering (T)** | **Improved.** A credential file that has been altered fails to decrypt, and a decrypt failure aborts the launch rather than starting a session with partial or absent credentials. Silence remains only for a project that has no file at all, which is the pre-existing contract. |
| **Elevation of Privilege (E)** | **Improved, marginally, against operator error.** Decrypted names are exported into `start.sh`'s own process before it invokes the engine, so a credential named `PATH`, `LD_PRELOAD` or `ENGINE` would change how the launcher runs. Both `start.sh` and `creds.sh` refuse a denylist of such names, and C-20 fails if the two lists drift. This is a control against mistakes, not against an attacker: a hostile store implies a compromised host, which is out of scope. |
| **Spoofing (S)** | **No change.** No new authentication path. The identity authenticates nothing; it only decrypts. |

No other category changes: no new mount, no new network surface, no change to
`base/entrypoint.sh` or to any image, and the container's interface is the
same named environment variables it already received.

**Residual, not yet closed:**
- **The agent can still read every injected value.** `echo $NAME` reaches it
  and `podman inspect` shows it. This is not a regression — `GH_TOKEN` has had
  this exposure for as long as it has existed — but encryption at rest closes
  nothing here, and the artifacts say so rather than implying otherwise. The
  structural fix is proxy substitution, where the proxy holds the credential
  and the container never does; it is a named follow-up, not this change.
- **The identity is a single point of failure.** Losing it, or forgetting the
  passphrase, makes the whole store unrecoverable rather than merely leaked.
  The only mitigation is a backup procedure a person must actually perform;
  `creds.sh init` refuses to finish without printing it, which is a prompt,
  not a guarantee.
- **The tiering policy is prose, not a check.** Nothing stops an operator
  storing an org-wide token that the policy places in tier Never. The
  enforcement ladder's rung-2 problem, and known as such.
- **The divergence from mainstream container-secrets guidance is argued, not
  neutral.** OWASP prefers file mounts to environment variables. That guidance
  assumes a human attacker with daemon access; here the adversary is the
  process inside the container, for which a mounted file is worse. The
  reasoning is written down precisely because the conclusion looks wrong
  against the standard advice.
- **Seven new tests join the `hostonly` tier**, which does run in CI. The 34
  engine-gated tests that do not are still #101's problem.
- **The real `age` path is unexercised by the suite.** Every new test drives a
  stub, because `age` is a host dependency CI does not have. Encrypt-decrypt
  round-tripping is verified by hand, not by a gate.

---

### Change 27 — Unused Profiles Retired, Their Allowlist Entries and SQLite Removed
**Affects:** §2 (image hierarchy, 2.1, 2.2, 2.4, 2.5, 2.6, 2.7), Quick
Reference Card, `squid/squid.conf`, `base/Dockerfile`, `build.sh`,
`start.sh`, `config.sh`, `tests/`, `.github/workflows/container.yml`.
Date: 2026-11-09. Issue #189.

**What changed:**
The `systems` and `research` profiles were retired. `squid/squid.conf` lost
the four hosts that served only them: `en.cppreference.com`, `cmake.org`,
`ctan.org` and `tug.org`. `sqlite3` and `libsqlite3-dev` were removed from
`claude-base`. Python's `sqlite3` module is unaffected, because
`libsqlite3-0` is a dependency of `python3`.

**Why:** Neither profile is in use. The allowlist is shared by every session,
so their hosts were reachable from sessions that never needed them. The design
and its alternatives are in `docs/designs/0189-profile-realignment-and-layout.md`.

**STRIDE mapping (delta only):** as recorded in
`docs/designs/0189-profile-realignment-and-layout.md §STRIDE impact`.
Information Disclosure improves: four fewer blind-tunnel destinations, the
accepted-risk class Change 24 describes, shrunk rather than grown. Tampering
improves marginally: fewer packages in the root image. No other category
changes.

**Residual, not yet closed:**
- **The allowlist is still global, not per profile.** `www.openssl.org`
  serves only `crypto` and is reachable from every session. Composition work
  that adds profiles makes this residual larger, not smaller.

---

### Change 28 — CMake Staleness Check Removed From the Entrypoint
**Affects:** `profiles/base/entrypoint.sh`, `ARCHITECTURE.md`,
`docs/user-guide.md`, `docs/designs/0007-workspace-artifact-staleness.md`.
Date: 2026-11-11. Issue #193.

**What changed:**
The CMake build-directory check that Change 14 added to the entrypoint is
removed. The entrypoint no longer searches `/workspace` for `CMakeCache.txt`
or reads the compiler paths those files record. The interpreter check and
the Node.js native addon check from Changes 13 and 14 are unchanged.

**Why:** The check guarded caches configured against a compiler inside the
image. Change 27 retired the last profile that shipped one. Neither
`claude-base` nor `claude-crypto` installs a C or C++ compiler, so no cache
the check could flag can be produced in a session.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Control removed |
|---|---|
| **Repudiation (R)** | The session-start record of stale CMake toolchain paths that Change 14 added is gone. No profile can produce the condition it recorded. |
| **Tampering (T)** | Slight improvement: the entrypoint no longer parses a workspace-controlled file. A crafted `CMakeCache.txt` can no longer put text into the session-start log, the residual that §6.2 of `docs/designs/0007-workspace-artifact-staleness.md` accepted. |

No other STRIDE category is affected. No privilege, mount, or egress changes.

**Residual, not yet closed:**
- A profile that ships a C or C++ compiler again has to bring the check back
  with it. Its design is still §5.1 of
  `docs/designs/0007-workspace-artifact-staleness.md`.

---

### Change 29 — Rust Profile and the `crypto-rust` Combination Added
**Affects:** §2 (image hierarchy, 2.1, 2.3a), `profiles/rust/Dockerfile`,
`squid/squid.conf`, `config/config.sh`, `build.sh`, `start.sh`, `tests/`,
`.github/workflows/container.yml`.
Date: 2026-11-13. Issue #199.

**What changed:**
A `rust` profile adds a pinned Rust toolchain (rustc, cargo, clippy, rustfmt)
and `gcc`/`libc6-dev`, which rustc links with. `crypto-rust` is the first
committed combination: `rust` built on `crypto`. `squid/squid.conf` gains
`index.crates.io` and `static.crates.io`, which cargo fetches crates from,
and `doc.rust-lang.org` in the reference tier.

**Why:** Rust work needs a toolchain newer than Debian bookworm's rustc 1.63,
and crate fetches need the registry hosts. Authorization for the allowlist
change was granted before implementation.

**How the toolchain is trusted:** `rustup-init` is fetched by exact version
and checked against a pinned SHA-256. The toolchain is pinned by exact
version, and rustup checks each component against the SHA-256 in that
release's manifest, fetched over TLS from `static.rust-lang.org`. rustup
verifies no signature, so TLS to that host is the trust root for the
toolchain. Both pins are taken from `rust-lang/docker-rust` at the commit the
Dockerfile names. These fetches happen at build time, on the host's network,
not through Squid.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Change |
|---|---|
| **Information Disclosure (I)** | Three more blind-tunnel destinations, in the accepted-risk class of Change 24. `static.crates.io` is the notable one: it serves arbitrary published crate files, so it is a large surface to hide a lookup in, though not a place a session can write to. Like `www.openssl.org`, all three are reachable from every session, not only `rust` ones. |
| **Tampering (T)** | Build time: two new sources of image content, `static.rust-lang.org` (rustup-init, pinned by hash; the toolchain, pinned by version and manifest hash) and Debian's `gcc`. Session time: `cargo build` runs `build.rs` scripts and proc macros of every dependency, which is arbitrary code from crates.io executing as `claude-agent`. It gets no more than the agent already has, but it is a new path for third-party code into a session, comparable to `npm install` lifecycle scripts and `pip install` of an sdist, both already reachable. |
| **Elevation of Privilege (E)** | No change. `RUSTUP_HOME` and the tool binaries are root-owned, so a session cannot replace the toolchain; a compiler adds no privilege under `--cap-drop=ALL` and `no-new-privileges`. |

Spoofing, Repudiation and Denial of Service are unaffected. No mount,
capability or runtime-flag changes. `crates.io` itself, `static.rust-lang.org`
and `docs.rs` are deliberately not allowlisted; the comment beside the
entries in `squid/squid.conf` gives each reason.

**Change 28's residual:** that residual asked a profile shipping a C or C++
compiler to bring the CMake check back. `rust` ships `gcc` but not `cmake`,
so the condition the check recorded, a `CMakeCache.txt` configured against a
compiler in the image, still cannot be produced in a session. The trigger is
now `cmake`, not a compiler. Cargo needs no equivalent: its fingerprints
include the rustc version, so a toolchain bump rebuilds `target/` by itself.

**Residual, not yet closed:**
- **The allowlist is still global.** Change 27's residual grows by three hosts.
- **Direct egress bypasses the allowlist.** On 2026-11-19 a container started with the
  session's flags reached a refused host directly with `curl --noproxy '*'`.
  `claude-net` routes outbound traffic, so Squid filters only clients that
  honor `HTTPS_PROXY`. This predates Change 29, but the `build.rs` and proc
  macro path in the Tampering row above is exactly such a client. It is
  tracked as its own Case E issue, #200.

**Verified after the first draft:** the crates.io hosts were taken from
cargo's documented behaviour. On 2026-11-19 the operator ran `cargo fetch`
in a `rust` session and read Squid's access log: `index.crates.io` and
`static.crates.io` tunnelled and nothing was refused. S-11 now asserts it,
and R-9 asserts the Elevation of Privilege row; neither has yet run on a
runner.

---

### Change 30 — Sessions Reach the Internet Only Through the Proxy
**Affects:** §2.8, §2.9, `start.sh`, `tests/`, `.github/workflows/`,
`BUILDING.md`, `README.md`, `docs/user-guide.md`, `docs/squid-proxy-guide.md`.
Date: 2026-11-27. Issue #200.

**What changed:**
`claude-net` becomes an internal network, with no route out. A second
network, `claude-egress`, is a plain bridge. `start.sh` starts the proxy on
`claude-egress` and connects it to `claude-net`, so the proxy is the only
member of both; sessions join `claude-net` only. `start.sh` refuses to
launch when `claude-net` is not internal or `claude-egress` is missing, and
prints the commands that fix it. The design, its alternatives and the spike
it rests on are in `docs/designs/0200-egress-only-through-the-proxy.md`.

**Why:** On 2026-11-19 a container started with the session's flags reached a
refused host directly with `curl --noproxy '*'`. Squid filtered only clients
that honored `HTTPS_PROXY`, so §2.8's claim that the allowlist stops
exfiltration was false for code that ignores the variable: code the agent
writes, `build.rs` and proc macros (Change 29), npm lifecycle scripts, raw
sockets.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Change |
|---|---|
| **Information Disclosure (I)** | The direct route closes, so egress is only through the allowlist. DNS closes where the internal network's resolver does not forward external names, observed on aardvark-dns 1.14.0 and 1.16.0, also when queried directly. On aardvark-dns 1.4.0 it forwards them, so DNS stays a way out there (#205). What remains is the blind-tunnel class through allowlisted hosts (Change 24). |
| **Repudiation (R)** | Every outbound connection now leaves an access-log line, because there is no other way out. |
| **Tampering (T)** | Third-party code run in a session can no longer fetch from arbitrary hosts. |
| **Denial of Service (D)** | A host whose `claude-net` predates this change cannot start a session until it recreates the network. Deliberate: running on it would be running without the control. |

Spoofing and Elevation of Privilege are unaffected. No image, mount,
capability or allowlist change.

**Enforced by:** S-12, from `claude-base` on `claude-net`: a direct
connection to an IP literal and to a name both fail, and a DNS query sent
straight to the network's resolver gets no answer records. Its positive
control runs the direct probes from `claude-egress`, so a host with no
internet fails S-12 instead of passing it. C-50 asserts `start.sh`'s refusals
and the order of the proxy's two networks. C-50 was seen failing on the
commit before the fix.

**Residual, not yet closed:**
- **DNS is open on aardvark-dns 1.4.0** (Ubuntu 24.04, Podman 4.9.3): the
  internal network's resolver forwards external names, and S-12 fails on
  that stack. CI runs 1.16.0 and does not show it. The version at which
  forwarding stops is not known. Tracked in #205.
- **Docker is untested.** The spike and the container tier ran on rootless
  Podman. S-12 runs on whichever engine the suite is given, so a Docker run
  would show it.
- **Squid's own resolution is not explained.** The proxy's `resolv.conf`
  lists the internal network's resolver first, and Squid still resolved
  allowlisted hosts. If that stops, Squid fails closed; the S-group would
  show it.
- **The proxy is the only bridge between the networks.** A compromise of
  Squid is a compromise of egress policy, as it already was for proxied
  traffic.
- **Sessions on `claude-net` can still reach each other**, as before
  (`docs/designs/0012-squid-proxy-integration.md` §6.2-S).

---

### Change 31 — Node 22, Documentation Checkers and the docs Profile Added
**Affects:** §2 (image hierarchy, 2.1, 2.2, 2.3b), `profiles/base/Dockerfile`,
`profiles/docs/`, `config/config.sh`, `build.sh`, `start.sh`, `tests/`,
`.github/workflows/`.
Date: 2026-12-09. Issue #208.

**What changed:**
`claude-base` replaces Debian's Node 18 with Node 22.23.5 from the official
tarball, pinned by SHA-256, and gains `markdownlint-cli2`, `html-validate`,
`miller`, `jq` and `codespell`. A `docs` profile adds pandoc, TeX Live,
Graphviz, D2, Vale, matplotlib and `mmd-check`, a Mermaid syntax check. The
design is `docs/designs/0208-documentation-tooling.md`.

**Why:** Sessions write documentation more than any other artifact, and
usually render it in the same session. Node 18 is past end of life, and the
newer checkers need Node 22.

**Mermaid is not rendered.** Rendering needs Chromium. Under the session's
flags its zygote cannot `chroot`: Podman's default seccomp profile allows
`chroot` only with `CAP_SYS_CHROOT`, which `--cap-drop=ALL` removes.
Chromium is therefore not installed, and D-18 fails the suite if anything
under `profiles/` turns its sandbox off. Rendering is tracked in #216.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Change |
|---|---|
| **Tampering (T)** | Improved for Node: an unpinned apt package becomes a tarball pinned by hash. Widened for npm in base: two more global packages are pinned by version only, so their transitive dependencies resolve at build time, the exposure `claude` already has. `mmd-check`'s 144 packages are pinned by version and integrity hash in a committed lockfile, and their install scripts do not run. D2 and Vale trust GitHub's TLS and the release asset digests, as `rust` trusts `static.rust-lang.org`. |
| **Elevation of Privilege (E)** | Widened in `docs` only: TeX and the mermaid parser read agent-written input. TeX keeps restricted shell escape and paranoid file writes (T-9). Base gains linters that run no other programs. `mmd-check` and its dependencies are root-owned. Node 22 replaces an end-of-life runtime. |
| **Denial of Service (D)** | TeX and the renderers can exhaust the session's memory and CPU limits, which are unchanged and contain the damage to the session. |

Spoofing, Repudiation and Information Disclosure are unaffected. No mount,
capability, runtime-flag or allowlist change.

**Enforced by:** T-6 (each base checker accepts a valid fixture and rejects
an invalid one), T-7 (the `docs` renderers produce output), T-8
(`mmd-check` under the session's flags, and Chromium absent), T-9 (TeX's
shell escape and file-write settings) and D-18. D-18 was seen failing on a
planted match; T-8 was seen failing three ways against a stub engine (a
checker that accepts everything, no checker, Chromium present).

**Residual, not yet closed:**
- **Transitive npm dependencies in base are unpinned**, as they already were
  for `claude`.
- **Debian packages remain unpinned**, as in every profile.
- **Mermaid rendering** waits on its own Case E decision (#216).

---

### Change 32 — Six Research and Reference Hosts Added to the Squid Allowlist
**Affects:** §2.9, `squid/squid.conf`, `tests/test_squid_isolation.bats`,
`.github/workflows/container.yml`.
Date: 2026-12-24. Issue #175.

**What changed:**
Six `dstdomain` entries. Reference tier: `www.anthropic.com`,
`agentskills.io`. Planning-research tier: `learn.microsoft.com`,
`docs.github.com`, `pmc.ncbi.nlm.nih.gov`, `aclanthology.org`. No mechanism
is new. The reasons, and why other refused hosts are left out, are in
`docs/designs/0175-local-squid-allowlist.md`, Decision 6.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Change |
|---|---|
| **Information Disclosure (I)** | Six more blind-tunnel channels for every session, in the class accepted in Change 24. |
| **Tampering (T)** | More external text reaches sessions, and with it more room for injected instructions. `learn.microsoft.com` includes a user-generated Q&A section, which the hostname cannot separate from the documentation. |

No other category changes. No mount, capability, network or runtime-flag
change.

**Enforced by:** S-13 to S-18, one per host, each asserting
`TCP_TUNNEL/200` in the access log.

**Residual, not yet closed:**
- **Allowed is not the same as readable.** `pmc.ncbi.nlm.nih.gov` returned a
  browser check on one of the two hosts tested and the article on the other.
  S-17 passes in both cases.
- **Exclusions are still policy, not mechanism**, as in Change 24.

---

### Change 33 — Local Allowlist, One Network per Session, Refused Hosts Reported
**Affects:** §2.8, §2.9, Phase 5, `start.sh`, `creds.sh`, `squid/`, `tests/`,
`.github/workflows/`, `README.md`, `BUILDING.md`, `docs/user-guide.md`,
`docs/squid-proxy-guide.md`.
Date: 2026-12-28. Issue #175.

**What changed:**
An untracked file on the host can allow more hosts for one project, or for
every project on the machine. `start.sh` validates it, mounts the matching
hosts read-only in the session's proxy, and names them at launch. Each
session gets an internal network of its own in place of the shared
`claude-net`. At exit, `start.sh` lists the hosts the proxy refused. The
design and its alternatives are in
`docs/designs/0175-local-squid-allowlist.md`.

**Why:** A project whose hosts are blocked may be moved to the host, where no
control applies. Growing the tracked list for one project opens its hosts to
every user. Per-project lists need the network change: on a shared network,
a session could use another session's proxy, and so its list.

**STRIDE mapping (delta only):**

| Threat (STRIDE) | Change |
|---|---|
| **Spoofing (S)** | Improved. Sessions no longer share a network, which closes the residual of `0012-squid-proxy-integration.md` §6.2 between sessions. Proxies still share `claude-egress`. |
| **Tampering (T)** | The proxy's policy gains a mounted part, written by the operator, limited to exact hostnames, read-only and out of the session's reach. More external text can reach a session that has local hosts. |
| **Repudiation (R)** | Improved in part. Refused hosts are reported at exit; allowed connections are still lost with the proxy container. |
| **Information Disclosure (I)** | Each local host is one more blind-tunnel channel, in the class accepted in Change 24, for the matching project only. No review applies to it. |
| **Denial of Service (D)** | An invalid line stops every launch, deliberately. Each launch also uses one subnet of the engine's pool. |

Elevation of Privilege is unaffected. No capability, user, resource limit or
session mount changes.

**Enforced by:** S-19 (another session's proxy is unreachable by name and by
address, with positive controls), S-20 (a local host is allowed on port 443
by the proxy that has it, and refused on another port, over plain HTTP and by
a proxy without it), C-50 and C-51 (the network's life cycle and the order of
the launch), C-52 to C-55 (selection, validation, location and staging of the
local file) and C-56 and C-57 (the exit report). C-50 to C-57 were seen
failing before the change they cover.

**Residual, not yet closed:**
- **A local name may resolve to a private address**, which would let a
  session reach an internal service. Left possible for internal mirrors.
- **DNS on aardvark-dns 1.4.0** is unchanged (#205).
- **A launcher killed with `SIGKILL`** leaves its proxy, its network and its
  staged host list behind. The user guide has the cleanup commands.
