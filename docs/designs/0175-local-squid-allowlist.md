# Local Squid allowlist, one network per session

## Status
Accepted

## Context

Issue #175 asks for a local, untracked Squid configuration. Today the
allowlist is one tracked file, `squid/squid.conf`, built into the proxy
image. A project that needs another host has two ways: a reviewed change that
opens the host to every user, or an uncommitted edit to a tracked file and an
image rebuild (`0012-squid-proxy-integration.md` §7.4).

Research in two projects in December 2026 recorded the hosts it could not
reach: 25 distinct hosts, none of them common to both projects. The proxy
refused 23; for the other two a block is likely but not confirmed. The
sample is small, but it suggests that the need follows the project, and that
a shared list grown by request would keep growing without covering the next
project.

An operator whose work is blocked may run Claude Code on the host instead,
where none of the sandbox's controls apply. A narrow, visible exception is
likely the smaller risk.

Two properties of the current setup matter:

- **Sessions share `claude-net`.** Any container on it can address any other
  (0012 §6.2, Spoofing), including another session's proxy. While every
  proxy enforces the same list, this gains a session nothing. With
  per-project lists, each session could use the union of all running ones.
- **The record of refusals is deleted.** `cleanup()` in `start.sh` removes
  the proxy container, and its access log with it. The refusals
  above had to be collected by hand.

### Structure today

Two projects open at once. Both proxies are built from the same image, so
both enforce the tracked list.

1. Each session reaches the internet through its own proxy, which is also on
   `claude-egress`.
2. Nothing separates the sessions: on `claude-net`, session A can also use
   proxy B (dotted).

```mermaid
flowchart LR
    conf["squid/squid.conf<br/>(tracked)"]
    subgraph net["claude-net (internal, shared by all sessions)"]
        sa["session A"]
        sb["session B"]
        pa["proxy A<br/>tracked list"]
        pb["proxy B<br/>tracked list"]
    end
    eg["claude-egress<br/>(bridge)"]
    i(("internet"))
    conf -. "built into the image" .-> pa
    conf -. "built into the image" .-> pb
    sa -- "HTTPS_PROXY" --> pa
    sb -- "HTTPS_PROXY" --> pb
    sa -. "also reachable" .-> pb
    sb -. "also reachable" .-> pa
    pa --> eg
    pb --> eg
    eg -- "tracked hosts" --> i
```

## Decision

### Target structure

The same two projects after this design. The numbered decisions below give
the details.

1. Each session has its own internal network, `claude-net-<pid>`, shared only
   with its proxy. No path leads from session A to proxy B.
2. The tracked list is still built into the image. Each proxy also reads the
   local hosts selected for its project, from a read-only staged copy.
3. The local file stays on the host. No session mounts it.

```mermaid
flowchart LR
    subgraph host["operator's host"]
        conf["squid/squid.conf<br/>(tracked)"]
        local["local allowlist<br/>(untracked)"]
    end
    subgraph neta["claude-net-A (internal)"]
        sa["session A"]
        pa["proxy A<br/>tracked + A's local hosts"]
    end
    subgraph netb["claude-net-B (internal)"]
        sb["session B"]
        pb["proxy B<br/>tracked + B's local hosts"]
    end
    eg["claude-egress<br/>(bridge, proxies only)"]
    i(("internet"))
    conf -. "built into the image" .-> pa
    conf -. "built into the image" .-> pb
    local -. "A's hosts, staged read-only" .-> pa
    local -. "B's hosts, staged read-only" .-> pb
    sa -- "HTTPS_PROXY" --> pa
    sb -- "HTTPS_PROXY" --> pb
    pa --> eg
    pb --> eg
    eg -- "tracked hosts,<br/>each project's local hosts" --> i
```

A session opened on this repository does see `squid/squid.conf`, as a project
file. A change made there takes effect only after the operator rebuilds the
image, as today.

### 1. One local file, outside the repository

The file is `${XDG_CONFIG_HOME:-$HOME/.config}/claude-sandbox/allowlist`,
overridable with `LOCAL_ALLOWLIST`. It may be absent, which means no local
hosts.

```
# Hosts for one project, by its absolute path
[/home/me/projects/report]
www.microsoft.com           # licensing terms
xlsxwriter.readthedocs.io

# Hosts for every project on this machine
[*]
mirror.example.com
```

A session gets the `[*]` hosts and those of the section whose path, resolved
with `realpath`, equals its project directory. Paths match exactly, never by
prefix. A comment starts at the beginning of a line or after white space.

It is not kept in `config/`, although `config.local.sh` is. A session opened
on this repository can write there, so it could widen its own next launch,
and a gitignored file would not show in `git status`. The credential store
is outside for a related reason (`0129-encrypted-credential-store.md`
§Store location). As there, `start.sh` aborts if the resolved file is inside
the project directory.

`LOCAL_ALLOWLIST` joins both copies of `DENIED_CRED_KEYS`, so a stored
credential cannot redirect it.

### 2. Hostnames, not Squid configuration

`start.sh` parses the file and never passes its text to Squid. Each entry
must be an exact lowercase hostname with at least two labels and an
alphabetic last label. That excludes wildcards, a leading dot (which Squid
reads as "and all subdomains"), IPv4 addresses, ports, URLs and Squid
directives. Any invalid line, in any section, aborts the launch and names the
line.

The local file can only add hosts. It cannot remove a tracked one or change
any other rule.

### 3. How the hosts reach the proxy

`start.sh` writes the selected hosts, one per line, to a per-launch temporary
file and mounts it read-only in the proxy container at
`/etc/squid/local-allowlist`. The image carries an empty file at that path,
so a launch with no local hosts adds no mount. `squid.conf` gains:

```
acl local_domains dstdomain "/etc/squid/local-allowlist"
acl local_port port 443
http_access allow CONNECT local_domains local_port
```

placed before `http_access deny all`. Local hosts are reachable by HTTPS on
port 443 only.

The staged file is a copy, so editing the original does not affect a running
session. It must be readable by the image's `proxy` user (0644); it holds no
secret. `cleanup()` removes it.

This revises 0012 §6.2 (Tampering), which relies on the policy being built
into the image and never mounted. What protects the policy is unchanged: no
session container can reach the source file, the staged copy or the proxy's
filesystem. The tracked policy stays in the image.

### 4. One internal network per session

`start.sh` creates `claude-net-$$` with `--internal`, connects the proxy and
the session to it, and removes it in `cleanup()`. The shared `claude-net` is
no longer used. `claude-egress` stays shared and operator-created, since only
proxies join it.

A session, from launch to exit. The existing engine, image and credential
checks are unchanged and not shown:

1. Parse and validate the local file; abort on any error.
2. `claude-egress` missing: abort, as today.
3. Stage the selected hosts (Decision 3) and print them (Decision 5).
4. Create `claude-net-$$`; abort if that fails.
5. Read back its `Internal` field; abort unless `true`. This keeps the check
   of `0200-egress-only-through-the-proxy.md`, Decision 2, on the network
   actually used.
6. Start the proxy on `claude-egress`, then connect it to `claude-net-$$`;
   abort if either fails.
7. Run the session on `claude-net-$$` until it ends.
8. `cleanup()`: print the refused hosts (Decision 5), then remove the proxy,
   the network and the staged file, in that order.

Aborts in steps 1 and 2 have nothing to remove. Every later abort goes
through `cleanup()`, which skips what was never created.

```mermaid
flowchart TD
    A["start.sh PROJECT"] --> B{"local file absent<br/>or valid?"}
    B -- no --> X["abort, name the cause"]
    B -- yes --> C{"claude-egress<br/>exists?"}
    C -- no --> X
    C -- yes --> D["stage this project's hosts,<br/>print them"]
    D --> E{"claude-net-PID created<br/>and Internal = true?"}
    E -- no --> Y["abort (fail closed)"]
    E -- yes --> F{"proxy started<br/>and connected?"}
    F -- no --> Y
    F -- yes --> G["session runs"]
    G -- "exit, error or Ctrl+C" --> R["print refused hosts"]
    R --> K["remove proxy, network,<br/>staged file"]
    Y --> K
```

The same steps for a session that starts and ends normally, by who acts. Two
orders matter: the proxy joins the session's network before the session
starts, and its log is read before it is removed.

```mermaid
sequenceDiagram
    actor O as Operator
    participant S as start.sh
    participant E as Engine
    participant P as Proxy
    participant C as Session
    O->>S: start.sh PROJECT
    S->>S: validate local file, stage hosts
    S-->>O: tracked + local hosts in force
    S->>E: create claude-net-PID (internal)
    S->>E: read back Internal
    E-->>S: true
    S->>E: run proxy on claude-egress
    E->>P: start, staged hosts mounted read-only
    S->>E: connect proxy to claude-net-PID
    S->>E: run session on claude-net-PID
    E->>C: start
    C->>P: request an allowed host
    P-->>C: tunnel opened
    C->>P: request any other host
    P-->>C: 403, logged
    O->>C: exit
    Note over C: container removed (--rm)
    S->>E: read the proxy's log
    E-->>S: refused hosts
    S-->>O: report of refused hosts
    S->>E: remove proxy, then network
    S->>S: remove staged file
```

The network is labelled `claude-sandbox=session`, so networks left by a
killed launcher can be listed and pruned by label. The prune command goes in
the user guide; `start.sh` does not prune by itself, because it cannot tell a
leftover from a session that is just starting.

This supersedes 0200's choice that `claude-net` is operator-created
(Decision 2). Its other decisions stand.

### 5. The operator sees both lists

At launch, `start.sh` prints the local hosts in force:

```
Allowlist: tracked + 3 local (mirror.example.com, www.microsoft.com, xlsxwriter.readthedocs.io)
```

Without any, the line reads `Allowlist: tracked only`.

At exit, before the proxy is removed, it prints the hosts the proxy refused:

```
Refused by the proxy (review before allowing):
  3  help.example.com:443
  1  docs.example.org:443
```

A refused name is chosen by whatever ran in the session, so it is untrusted
text on the operator's terminal. Only names made of letters, digits, `.`,
`-` and `:` are printed, others are counted as malformed, and the list is
capped at 30 names. The report goes to the terminal only. A failure to read
the log prints a warning and does not change the exit status.

The wording says to review because a refusal can also be the control working:
a page may have told the session to contact that host.

Together with Decision 1, the report closes a loop, with the operator as the
only step that can widen access:

1. A request to a tracked host is allowed, as is an HTTPS request on port 443
   to one of the project's local hosts.
2. Any other request is refused and counted in the report.
3. The operator reviews the report, and may add a host to the local file or
   propose it for the tracked list.
4. A local entry takes effect at the next launch; a tracked one after review
   and an image rebuild.

```mermaid
flowchart TD
    Q["session requests a host"] --> T{"on the tracked list?"}
    T -- yes --> OK["allowed"]
    T -- no --> L{"local host for this<br/>project, port 443?"}
    L -- yes --> OK
    L -- no --> N["refused (403), counted"]
    N --> P["report at exit"]
    P --> O{"operator reviews:<br/>is it needed?"}
    O -- no --> Z["stays refused"]
    O -- "yes, by this project" --> LF["add to local file"]
    O -- "yes, by every user" --> TR["reviewed change to<br/>squid.conf, rebuild"]
    LF -- "next launch" --> Q
    TR -- "next launch" --> Q
```

### 6. Six hosts join the tracked list

| Host | Tier | Serves |
|---|---|---|
| `www.anthropic.com` | Reference | Anthropic publications; named in #175 |
| `agentskills.io` | Reference | The Agent Skills specification; named in #175 |
| `learn.microsoft.com` | Planning-research | Microsoft product and API reference |
| `docs.github.com` | Planning-research | GitHub documentation |
| `pmc.ncbi.nlm.nih.gov` | Planning-research | Open-access biomedical papers |
| `aclanthology.org` | Planning-research | Computational linguistics papers |

The planning-research entries are primary sources refused in the research
above.

`learn.microsoft.com` also hosts a Q&A section, which is user-generated
content the reference tier otherwise excludes. Squid sees only the hostname,
so the section cannot be separated; accepting it is part of this decision.

The other refused hosts are left to local files.

## STRIDE impact

Surfaces added: the local file, its staged copy and mount, a network created
at each launch, and the exit report. Surface removed: the network shared by
sessions.

| Threat | Change |
|---|---|
| **Spoofing (S)** | Improves. Sessions no longer share a network, which closes the residual of 0012 §6.2 between sessions. Proxies still share `claude-egress`. |
| **Tampering (T)** | The proxy's policy now has a mounted part. It is written by the operator, validated, mounted read-only and out of any session's reach. A session with write access to the operator's home directory could edit it, but such a mount already exposes more than this file. |
| **Repudiation (R)** | Improves in part. Refused hosts are reported at exit; allowed connections are still lost with the proxy container. |
| **Information Disclosure (I)** | Each local host is one more channel Squid cannot look into, in the class accepted in 0012 §3, for the matching project only. The six tracked hosts add the same for every session. No review applies to local entries. |
| **Denial of Service (D)** | An invalid file stops every launch, including for projects it does not concern. Deliberate: it fails closed and names the line. Each launch also uses one subnet from the engine's pool. |
| **Elevation of Privilege (E)** | None identified. No capability, user or session mount changes. |

**Residual risk:**

- Allowed hosts can carry injected instructions. The local list widens what
  a session reads as well as where it can send.
- A local name may resolve to a private address, which lets a session reach
  an internal service. This is left possible because an internal mirror is a
  legitimate use, and the operator has to name the host.
- DNS on aardvark-dns 1.4.0 (#205) is not changed. A network created at
  launch may make #205's recorded fallback easier to apply, but that choice
  stays with #205.

## Consequences

- A new host for one project takes one line and a new session, with no
  commit and no image rebuild.
- Setup gets shorter: operators create `claude-egress` only. An existing
  `claude-net` is unused and can be removed.
- Two machines may behave differently for the same project. The launch line
  shows it, but nothing synchronises the files.
- The launcher does more work and has more to clean up. A launcher killed
  with `SIGKILL` leaves a network as well as a proxy container.
- The exit report can be incomplete in a long session, since the proxy's log
  is size-capped.
- Hosts that recur in several local files are candidates for the tracked
  list. Nothing collects them automatically.

## Alternatives considered

**A local `squid.conf`, or a fragment included by the tracked one.** It is
what #175 literally asks for and needs no parser. It also accepts
`http_access allow all`, so one line would turn off the control, and a syntax
error would appear only as a proxy that fails to start.

**One list per machine, with no project sections.** Every session would
have the same list, so the shared network could stay and Decision 4 would not
be needed. It is the simplest option. It gives each project every other
project's hosts, which the December records suggest it would not need.

**One `squid.conf` per profile**, the split 0012 §9 deferred. Profiles
describe toolchains, while the refused hosts followed projects: two projects
on one profile would still share a list.

**Keep `claude-net` and separate the proxies on it**, by source address or
by a per-session proxy password. No network would be created at launch. The
session's address is not known when the proxy starts, and a password depends
on every client in the session supporting proxy authentication. Both leave
sessions able to reach each other.

**A separate research container with open web access.** It addresses
research whose hosts are not known in advance, which this design does not.
It needs its own decision on inputs, outputs and credentials, and would need
the network separation made here.

## Step 1 result

Run on the operator's hosts on 2026-12-24, rootless Podman, with throwaway
networks, containers and image. Every check passed on both stacks, except as
noted for one site.

| Check | Debian 13: Podman 5.4.2, aardvark-dns 1.14.0 | Ubuntu 24.04: Podman 4.9.3, aardvark-dns 1.4.0 |
|---|---|---|
| Internal network created and removed around a dual-homed proxy | Pass | Pass |
| Session resolves its proxy straight after start | First try | First try |
| Another session's proxy by name; by address on its network; by address on egress | curl exit 5; 7; 7 | curl exit 5; 7; 7 |
| Squid starts with an empty list, and reads a mounted one | Pass | Pass |
| Local host: allowed on 443 for its project; refused for the other, on 8443 and over HTTP | Pass | Pass |
| Five of the six hosts return the page asked for | Yes | Yes |
| `pmc.ncbi.nlm.nih.gov` | Browser check (reCAPTCHA) | The article |

The same addresses answered from where they should, so the refusals in the
third row are not a dead proxy.

`pmc.ncbi.nlm.nih.gov` stays in Decision 6: it serves content, but not
reliably to an automated client. What decides which answer it gives was not
investigated. The requests used `curl`; `WebFetch` was not tested.

The proxy did not stop on `SIGTERM` within the engine's 10 seconds and was
killed, on both stacks. `cleanup()` already waits for this today.

## Implementation plan

Case E, with Case C scope. Test IDs and floors are settled in
implementation; both CI floors rise by the number of tests added.

1. Spike on the operator's hosts, not committed: done; see "Step 1 result".
   It checked that:
   1. Podman, on both aardvark-dns versions, creates an internal network,
      connects a running proxy and removes the network after both containers
      are gone.
   2. The proxy resolves external names in that topology, and a session
      resolves the proxy's name straight after the network is created.
   3. A session cannot reach another session's proxy, by name or by address.
   4. Squid starts with an empty `local-allowlist`, and reads a mounted one
      as the `proxy` user.
   5. The six hosts return content.
2. `feat(squid):` the six tracked hosts, with an S-group test for each.
3. `feat(start):` one internal network per session. Host-only tests with the
   stubbed engine: a network that is not internal aborts, and `cleanup()`
   removes proxy and network on each failure path. Container test: a client
   on one session network cannot use another's proxy, with its own proxy as
   the positive control. C-50 and S-12 are adapted.
4. `feat(start):` the local allowlist: parser, `squid.conf` ACLs, the empty
   file in `squid/Dockerfile`, the mount and the launch line. Host-only
   tests: each invalid form aborts, sections select by exact path, a file
   inside the project is refused, `LOCAL_ALLOWLIST` is a denied credential
   name. Container tests: a local host is allowed with the mount and refused
   without it.
5. `feat(start):` the report of refused hosts. Host-only tests: counting,
   the cap, and a name with terminal control characters.
6. `docs:` `BUILDING.md`, `README.md`, user guide, Squid guide and its
   changelog, security plan §2.8 and §2.9, a security-plan changelog entry
   with the STRIDE delta, and notes in 0012 and 0200 pointing here (closes
   #175).
