# ADR 015 — What triggers Case E

## Status

Accepted

## Context

Case E requires a STRIDE analysis before a change to a container security
control merges (`docs/designs/docs-as-code-workflow.md` §3). The workflow
document defines a container security control as "any file that directly
governs what a container process can do, read, or write", then lists four:
`profiles/base/Dockerfile`, `profiles/base/entrypoint.sh`, `squid/squid.conf`
and the `permissions` block in `settings.json`. §4 question 0, which decides
the Case in practice, asks only about the list.

The list misses files that meet the definition, and the gap has been raised
and left open twice: Change 25 of the security-plan changelog about profile
Dockerfiles, Change 26 about `start.sh`. Change 26 needed a STRIDE analysis
and got one under Case C, because the trigger did not fire. #216 could only
be fixed through capabilities or seccomp, which `start.sh` sets, and needed
Case E by the definition rather than the list.

Two kinds of file are at issue:

- **`start.sh`** builds the engine `run` command for both the session and the
  proxy: `--cap-drop=ALL`, `--security-opt=no-new-privileges`,
  `--userns=keep-id`, memory and CPU limits, the network, the mounts and the
  environment. It also refuses to start on a routable `claude-net` (#200).
  The resource and log defaults it passes are set in `start.sh` and
  overridden by `config/config.sh` and the operator's local config. Most of
  its length is argument parsing, the project registry and messages.
- **Child profile Dockerfiles** (`profiles/<name>/Dockerfile`) and
  `squid/Dockerfile`. Most of their changes add a package or bump a pinned
  version, which changes what tools a session has but not what it is
  permitted to do.

## Decision

1. **`start.sh` is a container security control where it decides what
   reaches the engine.** A change triggers Case E if it changes the arguments
   of an engine `run` command, for the session or the proxy; the tracked
   defaults those arguments are built from, in `start.sh` or
   `config/config.sh`; or the checks `start.sh` makes on the networks before
   it starts anything. A change that leaves all of these as they were, such
   as argument parsing, `--list` or a message, does not.
2. **A Dockerfile other than `profiles/base/Dockerfile` triggers Case E when
   the change adds, removes or changes any of:**
   - a setuid or setgid file, or a file capability;
   - a user, a group, sudo or PAM configuration;
   - the final `USER`, or write permission on a path outside the
     directories the Dockerfile itself installs into;
   - a long-running service started at container start;
   - a program that sets up its own sandbox, or that needs a capability,
     seccomp or namespace setting the session does not already grant.

   Adding or removing an ordinary command-line tool, or bumping a pinned
   version, does not. `profiles/base/Dockerfile` stays on the list in full:
   every session and every profile is built on it.
3. **§3, §4 question 0 and §6 state one trigger, worded once in §6 and cited
   from the other two.** A file that meets the definition but matches no
   trigger is a gap in the trigger, to be raised as an issue, not a file
   outside Case E.

## Consequences

- The change Change 26 described, and the fix #216 needed, would now trigger
  Case E without anyone arguing from the definition.
- Most edits to `start.sh` and to profile Dockerfiles stay outside Case E, so
  the STRIDE obligation stays proportionate and is not routinely skipped.
- The trigger now needs a reading of the diff, not a file name. The
  question for `start.sh` is mechanical: did a `run` argument, a default it
  is built from, or a network check change. An operator's untracked local
  config can still override the defaults; that is outside any trigger, as it
  was. The Dockerfile categories are a judgement, and a missed
  one is the risk this decision accepts.
- Nothing checks the classification. It remains a reviewer's call, as it was.

## Alternatives considered

**Chose:** `start.sh` by what reaches the engine; other Dockerfiles by
category of change.
**Rejected:** list `start.sh`, `config/config.sh` and every Dockerfile by
name.
**Why the rejected option is attractive:** it can be decided from the file
list alone, and it cannot miss a change.
**What breaks if you try it anyway:** a version bump in a profile, or a
reworded `start.sh` message, owes a STRIDE analysis with nothing to say. An
obligation that is usually empty gets filled in by rote or skipped, and then
it is skipped for the change that needed it.

**Chose:** the same.
**Rejected:** keep the four-file list and record that the omissions are
deliberate.
**Why the rejected option is attractive:** no change to the workflow, and
the list stays cheap to apply.
**What breaks if you try it anyway:** removing `--cap-drop=ALL` from
`start.sh`, or adding a setuid binary in a profile, would merge as Case A or
B. The definition would still say those files are security controls, so the
list and the definition would keep disagreeing.
