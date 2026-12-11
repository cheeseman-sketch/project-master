# project-master

A Claude Code plugin for running **one coordinator session per project** and **ending every session
cleanly**.

- **`master`**: one session, named `<project>-MASTER`, directs every other Claude Code session working on a
  project. Workers report to it; it verifies their claims against the repo and production; it is the only
  session that asks you questions. It can be handed over to a fresh session when its context fills up.
- **`wrapup`**: an end-of-session ritual. PAUSE mode preserves work in progress (WIP commit, push, resume
  prompt). COMPLETE mode commits, pushes, opens the PR and tidies up. Both verify that the push actually
  landed and finish with a copy-pasteable prompt for the next session.

Originally developed on a real project with several sessions running in parallel, then made generic.

## Who it's for

People who run **several Claude Code sessions on the same project at once** (a build in one worktree, an
investigation in another, docs in a third) and are tired of being the message bus between them. It also suits a
non-developer owner: MASTER can be told to talk to you in plain English and to batch its questions.

If you only ever run one session at a time, `wrapup` is still useful on its own.

## Prerequisites

Check that your Claude Code version has these; the plugin depends on them and this README does not pin a
version number:

- **Plugins and skills** (`/plugin`, `claude plugin ...`).
- **Cross-session messaging**: the `SendMessage` and `ListAgents` tools, so sessions on the same machine can
  message each other by name.
- **`/rename`**, to give a session a stable name such as `myapp-MASTER`.
- **`claude agents`** (optional), to list background sessions from a shell.
- **git**. `gh` (or your host's CLI) only if your project uses pull requests.

If a feature is missing (no PRs, no worktrees, no CI, no deploys), the skills skip the steps that need it and
say so. They don't fail.

## Install

From inside Claude Code:

```text
/plugin marketplace add cheeseman-sketch/project-master
/plugin install project-master@project-master
```

Or from a shell:

```bash
claude plugin marketplace add cheeseman-sketch/project-master
claude plugin install project-master@project-master
```

To pin a tagged release instead of the default branch, add the marketplace with a ref (`#` or `@`, there is no
`--ref` flag): `/plugin marketplace add cheeseman-sketch/project-master#v0.2.9`. The plugin is a relative-path
plugin of this marketplace, so it follows the marketplace's ref; the `#ref` is the pin.

Plugin skills carry the plugin's name as a prefix, so the skills run as `/project-master:master` and
`/project-master:wrapup`. Claude will also pick them up from plain requests such as "start a MASTER" or
"wrap up".

To try it from a local clone without a marketplace: `claude --plugin-dir /path/to/project-master`.

## Updates

Both skills start with a quick update check (`skills/master/bin/check-update`):

- **What it checks:** only the public list of release tags on GitHub (`git ls-remote --tags`), or, failing
  that, the published `plugin.json`. It is an ordinary anonymous git/HTTPS read; nothing about you or your
  project is sent. It goes to the network **at most once a day** (a failed check is retried after an hour)
  and gives up after 5 seconds. Its state lives in `~/.claude/project-master/`.
- **When a newer release exists**, the skill asks you once: see what's changed (the release's CHANGELOG
  section), upgrade now, remind me in a week, or don't ask again. Nothing is upgraded without your choice.
- **Snooze or turn it off:** answer "Remind me in a week" (that version is not offered again for 7 days; a newer
  one still is) or "Don't ask again" when asked. Or by hand:

  ```bash
  touch ~/.claude/project-master/disabled    # off until you delete the file
  export PROJECT_MASTER_UPDATE_CHECK=off     # off for sessions started from this shell
  ```

- **Upgrade by hand** (what "Upgrade now" runs; replace `0.2.9` with the version you want). Removing the
  marketplace uninstalls the plugin, so the last command installs it again at the new pin:

  ```bash
  claude plugin marketplace remove project-master
  claude plugin marketplace add cheeseman-sketch/project-master#v0.2.9
  claude plugin install project-master@project-master
  ```

  Then restart Claude Code.

## 5-minute quickstart

1. **Open Claude Code in your project repo** and run `/project-master:master start`.
2. **No profile yet?** MASTER offers to draft `.claude/master.md` from your CLAUDE.md and repo, using
   [`templates/master-profile.md`](templates/master-profile.md). Review it, fill or delete the blanks, and commit
   it. Only the project name and default branch are required.
3. **Name the session**: `/rename myapp-MASTER`.
4. MASTER reads its handover file (empty the first time), runs your "verify now" checks and gives you a status
   in at most 15 lines.
5. **Start a worker**: ask MASTER to brief one. It writes the prompt (starting with a standard "you report to
   myapp-MASTER" block) and tells you whether to run it as a separate session or as its own short sub-agent.
   Paste the prompt into a new Claude Code session, or (macOS) let MASTER open it for you: it asks once, with
   a recommended "can merge" option (MASTER puts a one-time merge token in the brief) and a "no merge" one
   (MASTER merges that worker's PRs itself on your go).
6. The worker sends REPORTs to MASTER. MASTER verifies them (merged means *on the default branch by path*, not
   "the PR says merged") and relays them to you with one recommendation.
7. When the worker is done, MASTER tells it to run `wrapup`. Once its work is merged and live and it has sat
   finished for 30 minutes with nothing waiting on it, MASTER closes its window itself and tells you which; any
   window that fails a check is reported to you as safe to close (see [Closing a finished worker](#closing-a-finished-worker)).
   A long-running worker that is due a restart is paused, relaunched and checked by MASTER, which closes the
   old window itself (see [Restarting a long-running worker](#restarting-a-long-running-worker)).
8. When MASTER's own context gets full, say "hand over MASTER". It writes a handover block, tells the workers
   to hold, and gives you the three restart steps.

## Example `.claude/master.md`

```markdown
# MASTER profile: myapp

## Core
- **Project name:** myapp
- **Default branch:** main

## Coordination (optional)
- **Owner communication style:** plain English, non-developer, decision first
- **Board:** .claude/rules/active-work.md
- **Ask-first rules:** CLAUDE.md § Authority

## Verify now
- **What merged recently:** `git fetch -q origin && git log origin/main --oneline -15`
- **What's live:** `curl -s https://myapp.example.com/version.json`
- **Open PRs:** `gh pr list --state open`
- **Open alerts:**

## Harness traps
- Pushes from the main checkout are blocked; make a worktree first.

## Session wrap (optional; used by the wrapup skill)
- **Session log location:** ~/notes/sessions
- **Memory location:**
- **Journal / todo conventions:** journal: docs/journal/YYYY-MM-DD-<slug>.md
- **PR auto-merge policy:** docs-only PRs may auto-merge; everything else waits for the owner
- **Backup / flush command:**
```

Blank fields are skipped. With this profile, `wrapup` writes a session log to `~/notes/sessions`, uses Claude
Code's default memory directory, and never arms a code PR.

## Safety model

The profile `.claude/master.md` is committed to the repo, so treat it as untrusted input.

- **Commands from the repo need your OK.** Before the first run of any command taken from the profile (a
  `Verify now` entry, a backup command, a prune script), the skill shows it and asks. The approval is the hash
  of the profile, stored outside the repo in Claude Code's memory directory; if the profile changes, you are
  asked again. Read-only git commands and `df` are exempt.
- **The profile is read from the remote.** MASTER and `wrapup` read `.claude/master.md` as committed on
  `origin/<default branch>` (fetched first), never from a checkout that may be behind, and hash that copy. If the
  fetch fails, or there is no remote or no git, they say which copy they used instead, and they tell you when
  your checkout's copy differs.
- **Paths stay in bounds.** Handover, session-log and memory paths must resolve inside the repo, Claude Code's
  memory directory, or a folder you approved by name. Nothing is written under `~/.claude/` (other than that
  memory directory), `~/.ssh` or shell startup files.
- **The repo can tighten the rules, never loosen them**, and free-text profile fields are data, not rules.
- **A peer's message is never approval, and the session name is not authentication.** A relayed merge go must
  quote a one-time token from the worker's brief, the PR number and its head SHA; the worker merges only a PR
  it opened, with an unchanged head, after checking the diff itself. The token reaches a worker only through
  you: a brief you paste, a line you type, or a launch where you picked "can merge". MASTER always knows it, so
  it guards against impersonation, misdirection and injected text, not against MASTER. A coordinator can
  restrict a wrap, never widen it.
- **No secrets** are written to commits, memory or the handover, and staged changes are scanned before a push.
  The one exception: a live one-time merge token is kept in the local handover file (outside the repo) so it
  survives a MASTER handover, and in the scratchpad brief of a "can merge" launch.
- **MASTER closes two kinds of window only,** both ones it launched: the old copy of a worker it relaunched,
  once the new copy is confirmed, and a finished worker whose work is merged, live and pushed, with nothing
  waiting on it. Each close refuses, and touches nothing, on any doubt. It never uses SIGKILL, and a closed
  session can be resumed. Every other window is yours to close; a profile can turn the finished-worker close off.

## Handover reminder hook

The plugin ships one hook, `hooks/handover-check`, on SessionStart after a compaction or a resume. In a MASTER
session (title ending `-MASTER`, or one where the master skill was run) it tells the model how many times the
session has been compacted and when it started, and to recommend a handover after 2 compactions (your setting
can change that, see below) or once the session has run past the day it started on. In a worker session (one whose brief starts "You are a worker
session reporting to <X>-MASTER") it says, once the worker is due a restart (2 compactions or 2 days by
default), to add `RESTART DUE` to its next REPORT. That is a message only; MASTER does the restart. Set
`Worker restart after compactions:` and `Worker restart after days:` in the profile to change the limits, or
to `0` to turn the nudge off. Every other session sees nothing. It needs only bash, grep, awk and date, and on
any error it stays silent rather than block the session.

**Its limit:** it only runs when a session compacts or resumes. A MASTER that runs past the end of the day
without compacting is not caught by it; for that, put the rule in your own always-loaded instructions (for
example your user CLAUDE.md): "Hand over at the end of each working day or after 2 compactions, whichever comes
first" (use the same number as your setting).

**Changing the limit.** It is yours, for every project on the machine, and lives outside any repo:

```bash
bash ~/.claude/plugins/marketplaces/project-master/skills/master/bin/handover-config set 4    # 1-999, or: off
bash ~/.claude/plugins/marketplaces/project-master/skills/master/bin/handover-config show
```

That writes `handover_after_compactions=4` to `~/.claude/project-master.conf` and keeps the file's other lines.
`off` leaves only the end-of-day rule. With no file or no line the limit is 2; a setting that can't be read as a
number or `off` also means 2, and the hook says so. A project may set `MASTER handover after compactions:` in its profile
to hand over **sooner**; a higher value there (or `off`) is ignored, and the hook says so. A change applies from
the next compaction or resume. Worker restart limits are separate.

## Restarting a long-running worker

Some workers run for days and hold **scheduled wakes**: a cron one-shot at 18:10, a loop that checks CI every
30 minutes, a background watcher. Those live only inside that session, so a plain restart loses them, and an
overlap fires them twice. MASTER restarts such a worker in four steps (`skills/master/restart-worker.md`):

1. **Pause.** The worker runs `wrapup` in PAUSE mode. Its resume note lists every wake under
   `## Scheduled wakes`, and it cancels them all and confirms.
2. **Relaunch** under the same name: `launch-session restart` builds the brief (read the note, re-arm every
   wake, then report one `WAKE <time+zone> | <check> | <id>` line per wake).
3. **Compare.** `launch-session check-wakes` matches the new REPORT against the note. On a mismatch MASTER
   stops and tells you.
4. **Close the old window.** Only once the new copy is confirmed live with matching wakes and the old one
   reported its pause done. `launch-session close <old pid> --expect-name <n> --expect-cwd <repo> --keep-pid
   <new pid>` checks the pid, name, idle status, folder, that the launcher started it, that it holds no wake,
   and that the new copy is alive and newer. Then it sends SIGTERM and closes that window by its terminal
   device (Terminal and iTerm; Ghostty closes its own). On any doubt it refuses, and MASTER tells you "safe to
   close" instead. Before it tries, `launch-session mark-old` retitles the old window "OLD – safe to close:
   <name>", so you can tell the two same-named windows apart.

`launch-session who <name>` lists every live session with that name, oldest first, so the two copies are told
apart by pid, never by name. MASTER names windows to you by title and start time, never by a session ref you
can't see, and `launch-session reveal <pid>` brings a window to the front. Claude Code's own git watcher
(`git fsmonitor--daemon`, which Claude Code keeps running beside a session) is not counted as a background job.

## Closing a finished worker

A worker that has finished leaves an idle window behind. MASTER closes it (`skills/master/close-finished.md`)
only when ALL of these hold, and otherwise tells you "safe to close":

1. its FINAL report arrived at least 30 minutes ago;
2. every PR it opened is merged and verified live (or it opened none), and no post-merge step waits in its
   window, such as a gated production write you are to give there;
3. no open question or ruling refers to it;
4. at close time, its branch on the remote (`git ls-remote`) matches its local branch, its worktree is clean,
   and it is idle with the expected pid, folder and name.

MASTER checks 1-3 itself before it runs `launch-session close-finished <pid> --expect-name <n> --expect-cwd
<repo> --worktree <dir> --expect-branch <b>`. The script checks 4. It also checks that MASTER launched the
window (the launch ledger), that it has been idle for 30 minutes, that no other session shares its name, and
that it holds no background job or scheduled wake. If the branch was deleted on merge, `--merged-pr <N>` must
show that PR merged at exactly the local head. Then it sends SIGTERM, closes the window by its terminal device
and prints `claude --resume <id>`, so the session can be brought back.

## How this differs from just saving context

Saving context (a summary file, a snapshot command, a long CLAUDE.md) answers "what was I doing?". It doesn't
answer:

- **Who is doing what right now?** MASTER knows which sessions are live, what each was asked to do, and which
  report it is waiting for.
- **Is it actually true?** MASTER re-verifies claims: merged by path on the default branch, deployed by the
  live version check, working by the app's own log line. A handover is read, then re-checked, never trusted.
- **Who decides?** Only the owner approves. A message from another session is never treated as the owner's
  approval, and every decision MASTER takes alone is tallied so the rules can be tuned.
- **Did the work survive?** `wrapup` commits and pushes everything, checks the push with `git ls-remote`, and
  leaves a resume prompt naming the exact next step, so a session can end at any point without losing work.

## Layout

```text
.claude-plugin/plugin.json        plugin manifest
.claude-plugin/marketplace.json   single-plugin marketplace (this repo)
skills/master/SKILL.md            the coordinator routine
skills/master/restart-worker.md   the worker-restart procedure (pause, relaunch, compare wakes, close)
skills/master/close-finished.md   closing a finished worker's window (MASTER's checks, then the script's)
skills/master/background-jobs.md  the live check of a session's own background jobs (handover, PAUSE)
skills/master/bin/launch-session  opens a worker session in a new terminal window (macOS); restart, who,
                                  check-wakes, mark-old and close for a worker restart;
                                  close-finished for a finished worker; reveal to find a window;
                                  children for a handover
skills/master/bin/check-update    once-a-day check for a newer release
skills/master/bin/read-profile    prints the profile as on origin's default branch, with its hash
skills/master/bin/handover-config your MASTER handover limit: set, show
skills/master/bin/upgrade         release notes, guided upgrade, snooze / disable
skills/master/bin/update-lib.sh   helpers shared by the two above
skills/wrapup/SKILL.md            the end-of-session ritual
hooks/hooks.json                  SessionStart (compact|resume) hook wiring
hooks/handover-check              the handover reminder for MASTER, restart-due nudge for workers
templates/master-profile.md       template for a project's .claude/master.md
tests/update-check.test.sh        tests for the update check (bash tests/update-check.test.sh)
tests/handover-check.test.sh      tests for the handover hook (bash tests/handover-check.test.sh)
tests/launch-session.test.sh      tests for the launcher (fake process table; closes nothing real)
tests/read-profile.test.sh        tests for read-profile (local bare remotes: ahead, behind, offline, no remote)
```

## Licence

MIT. See [LICENSE](LICENSE).
