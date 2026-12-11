# Closing a finished worker's window

The detail behind SKILL.md Safety rule 6(b) and § Close-out. (2026-11-30, found by a conflict between a project
profile's standing rule, which let MASTER close finished workers, and Safety rule 6, which allowed only the
restart close. A profile may tighten the safety rules, never loosen them, so the finished-worker close now lives
in the plugin, with the profile's checks unweakened.)

A closed session is not lost: its transcript stays on disk and `claude --resume <session id>` (run from the
repo) brings it back. Closing is still the owner's call unless every condition below holds. When in doubt, say
"safe to close" and leave the window alone.

## 1. MASTER's own checks, BEFORE the script (no script can see these)

All three must hold. If any fails or can't be shown, stop here and tell the owner "safe to close: <name>" later,
or nothing at all if work still waits on it.
- **(1) FINAL >= 30 minutes ago.** Go by the timestamp of the worker's FINAL report as it reached MASTER, not by
  how long the window has looked quiet. The script's own 30-minute idle floor backs this up; it doesn't replace it.
- **(2) Every PR it opened is merged AND verified live** (merged by path on the default branch and the profile's
  live-version check, per § Verify every report before relaying it), or it opened none. **No post-merge step
  waits in its session:** for example, a gated production write the owner is to give in that window, a deploy
  it is watching, or a follow-up it promised to run.
- **(3) No open question or ruling references it:** search the handover file's `## Current handover` block, the
  board and the owner's open questions for its name. A question the owner may answer in that window keeps it
  open.

## 2. Gather the facts for the script

- **pid:** `launch-session who <name>` must list exactly ONE live session with that name, marked
  `launched=yes`. Two with the same name means a restart overlap (use § Restarting a long-running worker);
  `launched=no` means MASTER didn't launch it, so it is the owner's to close.
- **worktree and branch:** from its FINAL report, checked against `git worktree list`. A worker that worked in
  the main checkout gives the repo root and its branch there.
- **PR number,** only if the remote branch was deleted on merge (`git ls-remote --heads origin <branch>` prints
  nothing).

## 3. Run it

```bash
launch-session close-finished <pid> --expect-name <name> --expect-cwd <abs repo root> \
  --worktree <abs worktree> --expect-branch <branch> [--merged-pr <N>]
```

It refuses (exit 3) and touches nothing unless all of these hold:
- the pid is alive, is a claude process and is not MASTER's own session; its session record names it `<name>`,
  says it is idle, and has said so for at least 30 minutes (`--min-idle-minutes` can raise that, never lower it);
- its cwd is the repo root or the worktree (or below), and it runs on a terminal;
- no other live session has the same name;
- the launch ledger lists it. Unlike the restart close, the launcher's command line alone is not accepted here;
- it has no background shell, and its transcript shows no cron or loop wake still pending;
- the worktree is a checkout of the same repo, on `<branch>`, with nothing uncommitted or untracked;
- `git ls-remote` shows `<branch>` on the remote at exactly the local head. **Only if the branch is gone from the
  remote** (deleted on merge), `--merged-pr <N>` stands in: `gh` must show that PR MERGED, from `<branch>`, at
  exactly the local head. That proves the same thing, that nothing is left unpushed. If the branch is on the
  remote and differs, it refuses whatever the PR says.

Then it sends SIGTERM, never SIGKILL, waits for the exit and closes the window by its tty: Terminal or iTerm by
AppleScript, while Ghostty closes its own window. A window that still runs anything but a shell is left open.
It prints the proof it used and the resume command.

## 4. Tell the owner

- **Closed (exit 0):** one line per window: "closed <name> (pid <pid>, <tty>); resume with
  `claude --resume <id>`". Record it in the handover block.
- **Refused (exit 3) or still running (exit 4):** "safe to close: the window titled '<name>', started <start
  time>", with the reason in a few words. Run `launch-session reveal <pid>` to bring it to the front. Don't retry
  with different arguments to get past a refusal, except to add a fact it asked for (`--merged-pr`). A refusal
  is information: record its reason for the handover (SKILL.md § HANDOVER).

Build every "closed" and "safe to close" list from `launch-session who <name>` at the time you send it, never
from ListAgents (it keeps sessions that have exited) or the handover. Name windows by title and start time,
never by a session ref like `[b8d1a2]`: the owner sees refs nowhere. (2026-12-11, found when an owner was told
to close windows that had already gone, by refs they could not find.)

Never close a session MASTER didn't launch, one that is busy, or one the owner is still using.
