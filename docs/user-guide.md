# User Guide

Practical, day-to-day usage of claude-sandbox. For build/test commands see
[`BUILDING.md`](../BUILDING.md); for internals see
[`ARCHITECTURE.md`](../ARCHITECTURE.md).

## Choosing a profile

| Profile | Use for | Adds on top of `base` |
|---|---|---|
| `base` | Web, Python, TypeScript | — |
| `crypto` | HSM / cryptography | OpenSSL, p11-kit, SoftHSM2, GnuTLS |
| `rust` | Rust | rustc, cargo, clippy, rustfmt (pinned), gcc |
| `docs` | Rendering documents | pandoc, LaTeX (latexmk, chktex), Graphviz, D2, Vale, matplotlib, `mmd-check` |

Every profile has the documentation checkers: `markdownlint-cli2`,
`html-validate`, `mlr` (CSV), `jq` and `codespell`. `docs` adds what renders
documents, and `mmd-check FILE...`, which checks Mermaid syntax. Mermaid is
rendered on the host, outside the session
([`designs/0216-mermaid-rendering.md`](designs/0216-mermaid-rendering.md)). Vale ships with no styles: a project that uses it
commits its own `StylesPath`.

Full hierarchy and rationale: [`ARCHITECTURE.md`](../ARCHITECTURE.md#image-hierarchy).

A project that needs two of them uses a **combination**: a name in
`config/config.sh`'s `COMBOS` for an ordered list of profiles, built into one
image with `./build.sh <name>` and started like a profile,
`./start.sh <project> <name>`. `config.local.sh` may add one, but not
redefine a committed one. `crypto-rust` is committed. A combination with
`docs` lists it first, so it reuses the `claude-docs` layers. See
[`ARCHITECTURE.md`](../ARCHITECTURE.md#combinations).

## Starting a session

```bash
./start.sh <project_directory> [profile]   # profile or combination; defaults to base
./start.sh @<name> [profile]               # registered project — see below
./start.sh --list                          # registered names, and where each is defined
```

If a project is registered by name in `config/config.sh` (or
`config/config.local.sh`, per-machine), `./start.sh @mylib` replaces typing the full path and
remembering its profile every time; an explicit `[profile]` still
overrides the registry's default. Register a project by adding it to
`config.sh`'s `PROJECT_PATH`/`PROJECT_PROFILE` (committed, shared with
everyone) or to `config.local.sh` (this machine only, never committed) —
`config.local.sh` can add a name `config.sh` doesn't have, but can't
redefine one that's already there. Full rationale:
[`docs/designs/0030-named-project-registry.md`](designs/0030-named-project-registry.md).

Each session is a fresh, ephemeral container: your project directory is
bind-mounted, the container runs non-root with capabilities dropped and
outbound network restricted to an allowlist (the Anthropic API, package
registries, GitHub, and a set of documentation sites; the list is
`squid/squid.conf`, and [a project can have more](#allowing-more-hosts)), and the container is removed when the session ends. Nothing
in the container's own filesystem persists to the next session — only your
project directory does. See
[`docs/claude-code-security-plan.md`](claude-code-security-plan.md) for the
full threat model and [`docs/squid-proxy-guide.md`](squid-proxy-guide.md)
for the network allowlist mechanics.

## Authenticating a session

Log in from inside the session, through Claude Code's own OAuth flow, the
first time you use it after `./start.sh`. There is no host-side step that
avoids this: `start.sh` passes no Anthropic credential into the container
and does not mount your host `~/.claude`, and the container is removed on
exit, so the login does not carry over to the next session either.

Two other kinds of credential reach a session: `GH_TOKEN`, if it is set in
your shell when you run `start.sh`, and values stored for the project with
`creds.sh`, described next.

If you have read Phase 4 of the security plan and are looking for the
`ANTHROPIC_API_KEY` flow: it is described there as an option this project
deliberately does not use. See Change 23.

## Opening a second terminal

A second shell in a running session comes from `exec`, run on the host as
the same user that ran `start.sh` (rootless Podman keeps one container store
per user, so `sudo` or another user does not see the container). Under
`ENGINE=docker`, substitute `docker` for `podman`.

```bash
podman ps --format '{{.Names}}'          # find the session container
podman exec -it <container-name> bash    # open a shell in it
```

The session container is named `claude-<project directory basename>-<unix
time>`. The list also shows the session's proxy, `claude-proxy-<pid>`; that
one is not the target.

The shell runs as `claude-agent` in `/workspace`, with the environment the
session was started with (including `HTTPS_PROXY`, `GH_TOKEN` if set, and
every value injected from the credential store; see
[Storing credentials](#storing-credentials)), on the same network,
with the same dropped capabilities and `no-new-privileges`. `exec` does not
run the entrypoint, so its session-start checks are not repeated. Omit
`-u root`: a root shell is Strategy B (see [Adding a tool](#adding-a-tool)),
not an ordinary terminal.

`exit`, Ctrl-D or closing the host terminal ends only that shell; the Claude
session keeps running. The session ends if the container is stopped or
removed (`podman stop`, `kill`, `rm -f`) or its main process is killed from
inside (`kill 1`, `pkill claude`); stopping the proxy container cuts off all
egress. The container runs with `--rm`, so ending the Claude session closes
every second terminal with it, and only what was written under `/workspace`
survives.

## Storing credentials

`creds.sh` keeps per-project secrets in an `age`-encrypted store, which
`start.sh` decrypts at launch and passes into the container by name. Assume
the agent can read every value you store
([0129 §Sensitivity tiering policy](designs/0129-encrypted-credential-store.md#sensitivity-tiering-policy)).
`age` must be installed on the host.

**Once per machine:**

```bash
./creds.sh init      # choose a passphrase, then back up identity.age
```

The store lives outside this repository, at
`~/.local/share/claude-sandbox/credentials` unless `CREDENTIALS_DIR` says
otherwise. Back up `identity.age` now, and keep the passphrase somewhere
else: without both, nothing in the store can be recovered
([0129 §Key lifecycle](designs/0129-encrypted-credential-store.md#key-lifecycle-backup-and-recovery)).

**Day to day.** `<project>` is a path or an `@name`.

```bash
./creds.sh add <project> KEY                       # prompts, echo off
pass show github/pat | ./creds.sh add @mylib GH_TOKEN
./creds.sh add @mylib GH_TOKEN --from-env GH_TOKEN
./creds.sh add @mylib KEY --value-file ./key.txt
./creds.sh list [<project> | --all]                # key names, never values
./creds.sh rm <project> [KEY]                      # one key, or all of them
./creds.sh migrate <old-path> <project>            # after moving a project
./creds.sh rotate                                  # new identity, same values
```

- A value is never taken as an argument, because `ps` and shell history
  would show it. Piping helps only when the producer is itself a store:
  `echo "$SECRET" | ./creds.sh add …` puts the secret in your history.
- Values are one line; trailing newlines are dropped.
- The passphrase is asked whenever a file has to be read: every `add` after
  a project's first, `list <project>`, `rm <project> KEY`, and every launch
  of that project. `list --all` and `rotate` ask once per project.
- A stored `GH_TOKEN` replaces the one in your shell.

**At launch** the banner's `Creds:` line names what was injected. The launch
stops instead of starting without them if the file fails to decrypt, if
`age` is missing, if a stored key name is refused, or if the store sits
inside the project directory, where the session could read it
([0129 §`start.sh` integration](designs/0129-encrypted-credential-store.md#startsh-integration)).

## Allowing more hosts

A request to a host that is not on the allowlist is refused. When a session
ends, `start.sh` lists what was refused:

```
Refused by the proxy (review before allowing):
    3  help.example.com:443
    1  docs.example.org:443
```

A refusal may be the control working: a page the session read can have told
it to contact that host. Whether the project needs the host is the question
to answer first.

If it does, add it to the local allowlist on the host,
`~/.config/claude-sandbox/allowlist`, one file for all projects on the
machine:

```
# Hosts for one project, by its absolute path
[/home/me/projects/report]
docs.example.org          # why it is needed

# Hosts for every project on this machine
[*]
mirror.example.com
```

- It takes effect at the next launch, with no rebuild. The banner's
  `Allowlist:` line names the local hosts in force.
- A host is an exact lowercase name, reachable over HTTPS on port 443 only.
  Wildcards, addresses, ports and URLs are refused, and any invalid line
  stops every launch until it is fixed.
- A section applies to that exact directory, not to the ones below it.
- `LOCAL_ALLOWLIST` names another file to use instead.
- The file cannot be inside the project directory, where the session could
  edit it and widen its own next launch.
- Every host added is also a place data can be sent, and Squid cannot see
  what is sent. Prefer documentation sites to ones that accept uploads.

A host that most users would need belongs in `squid/squid.conf` instead,
through a reviewed change. The reasons for all of this are in
[`designs/0175-local-squid-allowlist.md`](designs/0175-local-squid-allowlist.md).

## The global instruction layer

Every session gets `global-claude/CLAUDE.md` (and skills) copied into
`~/.claude/` at startup, plus a per-profile overlay (`global-<profile>/`,
if one exists) merged on top. This is how project-independent instructions
and skills reach every session without being part of any one project. The
copy is one-way and read-only from the container's perspective — edits
made inside a session never write back to the host source directories, and
sessions never see each other's copies. Full mechanism, isolation
guarantees, and STRIDE analysis: [`docs/designs/0003-global-layer-injection.md`](designs/0003-global-layer-injection.md).

To give a session only some skills, set `GLOBAL_SKILLS` to their names,
space-separated, in `config.local.sh` or the environment:

```bash
GLOBAL_SKILLS="design commit-convention" ./start.sh ~/projects/myapp
```

Unset, every skill is injected; `GLOBAL_SKILLS=""` injects none. A name
that is not a skill under `global-claude/skills/` stops the launch, and the
banner's `Skills:` line says what was injected. Overlay skills come with
the profile and are not selectable. See
[ADR 013](adr/013-skill-selection-and-external-skills.md).

## Adding a tool

Two options, covered in detail in `ARCHITECTURE.md`:

- **Strategy A (default):** add it to the relevant Dockerfile, rebuild.
  Reproducible, survives every future session.
- **Strategy B (experiment only):** `podman exec -u root` (or `docker`,
  under `ENGINE=docker`) into a running
  container to try something without committing to it. Disappears when the
  container exits — never build a persistent artifact against it. See
  [`ARCHITECTURE.md`](../ARCHITECTURE.md#strategy-b--ephemeral-install-experiment-first)
  for the boundary between the two.

## Troubleshooting

- **"broken interpreter reference" warning at session start** — usually
  means a venv in your project was built against an interpreter installed
  via Strategy B that was never promoted to the Dockerfile. The warning
  names the fix. Background:
  [`0006-interpreter-presence-health-check.md`](designs/0006-interpreter-presence-health-check.md).
- **Session start fails with "unknown image" or "image does not exist"** —
  check the name is a profile or a combination (the error lists both),
  and that you've built it with `./build.sh <name>`.
- **"invalid combination" from `build.sh` or `start.sh`** — the message
  names the combination and the rule it breaks. `creds.sh` and
  `start.sh --list` keep working meanwhile.
- **A combination "cannot start: its member … has an overlay"** — overlays
  are not merged across members yet. Start the member's own profile, or
  remove the overlay.
- **The launch stops with a credential error** — the message names the
  fix; the causes are listed under [Storing credentials](#storing-credentials).
- **`creds.sh add` says there is no terminal to read the passphrase from** —
  the project already has a file, so `add` must decrypt it, and `age` reads
  the passphrase from the terminal. Run it from one; only a project's first
  `add` works without.
- **`podman network create` (or `docker`) errors because `claude-egress`
  already exists** — expected on any machine that's already run a session;
  safe to ignore.
- **The launch stops with "network 'claude-egress' does not exist"** — run
  the command the message prints, once.
- **The launch stops with "could not create the session network"**, or
  networks named `claude-net-<pid>` are left over — a launcher that was
  killed could not clean up. With no session running, remove the leftover
  proxies that `podman ps -a --filter name=claude-proxy-` lists, then the
  networks: `podman network prune --filter label=claude-sandbox=session`.
- **The launch stops with "line N of … is not valid"** — the local allowlist
  has a line that is not a section or an exact hostname; see
  [Allowing more hosts](#allowing-more-hosts).
- **A local host is listed in the banner but still refused** — the proxy
  image may predate local allowlists: run `./build.sh squid`. Otherwise the
  request may not be HTTPS on port 443, or may go to another hostname, which
  the report at exit shows.

## Running the test suite

See [`BUILDING.md`](../BUILDING.md#running-the-test-suite) for `bats`
invocation. What each test group validates and why:
[`docs/designs/0011-claude-sandbox-testing-module-sdd.md`](designs/0011-claude-sandbox-testing-module-sdd.md).
