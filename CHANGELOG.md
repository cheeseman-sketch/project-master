# Changelog

All notable changes to this plugin are recorded here. Versions follow `version` in `.claude-plugin/plugin.json`.

## 0.3.3 — 2026-12-11

MASTER can close windows again, and the owner can find the ones it can't close. Found when every worker restart
and every finished-worker close refused, six times in a row, and the owner was then asked to close windows by
session refs shown nowhere on screen, two of which had already exited.

- launch-session: `close`, `close-finished` and `children` no longer count Claude Code's own git watcher as a
  background job. Claude Code keeps one `/bin/sh` wrapper around `git ... fsmonitor--daemon run` per worktree a
  session has used, so every close refused. The check is narrow and fails closed. The shell must be `/bin/sh`
  running that exact stdin-watcher wrapper, its payload must be git ending in `fsmonitor--daemon run`, and its
  only children may be that git and one stopper subshell, neither with children of its own. Any other shell,
  payload or child still refuses. `children` lists the watcher as "other: Claude Code git watcher".
- launch-session: new `mark-old <pid> --expect-name <n>`. In a restart it retitles the old copy's window "OLD –
  safe to close: <n>", using the same title escape the launcher uses, written to that tty, with no
  AppleScript. It makes the same identity checks as `close` (started by the launcher, name, idle, not the
  caller) and also needs a newer live session with the same name. It signals nothing.
- launch-session: new `reveal <pid>` brings a claude session's window to the front by its tty: Terminal and
  iTerm by AppleScript, while for Ghostty it brings the app forward only.
- master: every "closed" or "safe to close" list is built from `launch-session who` (live processes), never
  from ListAgents (which keeps sessions that have exited) or the handover. Windows are named to the owner by
  title and start time, never by session ref. Restart step 4 runs `mark-old` as soon as the old copy reports
  its PAUSE done, before the close.
- master: the handover records every refused close with its reason, so a cause that repeats is noticed after
  two, not six.

Not proved on a real window: `reveal` (Terminal and iTerm AppleScript; Ghostty only brings the app forward) and
`mark-old`'s retitle. Both pass the fake-process tests. The git-watcher fix was proved on live sessions.

## 0.3.2 — 2026-12-07

The MASTER handover limit is now the owner's setting, not a fixed 2. Found when an owner's own rule said 4
compactions (their sessions had come to compact much later) and the hook still told every MASTER to hand over
at 2.

- New owner setting `handover_after_compactions=<N>|off` in `~/.claude/project-master.conf`, outside any repo.
  Default 2, so nothing changes until you set it. `off` leaves only the end-of-working-day rule. A setting that
  can't be read as a number or `off` means 2, and the hook says so.
- New `skills/master/bin/handover-config` (`set <N>|off`, `show`, `get`) writes that one file and keeps its
  other lines.
- New optional profile field `MASTER handover after compactions:`. It can only lower the owner's limit; a higher
  number, `0` or `off` is ignored, and the hook says so.
- hook: reads files as bytes, so a byte that is not UTF-8 in a config or profile no longer drops a limit.
- hook: both MASTER messages name the limit that applies. Worker restart limits are unchanged.
- master: § When to hand over and § HANDOVER no longer fix the number at 2.

## 0.3.1 — 2026-11-30

MASTER can close a finished worker's window itself. Found by a conflict between a project profile's standing
rule, which let MASTER close finished workers, and Safety rule 6, which allowed only the restart close. A profile
may only tighten the safety rules, so the rule moved into the plugin with every check kept.

- master: Safety rule 6 now covers two kinds of close: (a) the old copy in a worker restart, as before, and (b)
  a FINISHED worker, only when ALL hold: its FINAL report arrived at least 30 minutes ago; every PR it opened is
  merged and verified live (or it opened none) and no post-merge step waits in its session; no open question or
  ruling refers to it; and at close time its remote branch head matches its local one, its worktree is clean and
  it is idle with the expected pid, cwd and name. MASTER confirms the first three itself before it calls the
  script. Both closes work only on a session MASTER launched, go by the pid's tty, never use SIGKILL, and are
  always reported to the owner; a refusal still becomes "safe to close". A profile may switch (b) off.
- master: § Close-out closes finished workers that pass, no sooner than 30 minutes after FINAL, and says
  "safe to close" for the rest. The close-out message also asks the worker to cancel its scheduled wakes.
  Procedure in the new `skills/master/close-finished.md`.
- launch-session: new `close-finished <pid> --expect-name --expect-cwd --worktree --expect-branch [--remote]
  [--merged-pr N] [--min-idle-minutes]`. It reuses close's session checks (refactored into shared helpers,
  behaviour unchanged) and adds a 30-minute idle floor (from the session record), a launch-ledger-only proof
  (no command-line fallback), a check that no other live session shares the name, and the git checks: the
  worktree is a checkout of the same repo, on the branch, clean, at the head `git ls-remote` reports. When the
  branch was deleted on merge, `--merged-pr N` must show that PR MERGED from the branch at exactly the local
  head. Refuses with exit 3 on any miss and touches nothing; prints `claude --resume <id>` after a close.
- master, wrapup, hook: the profile is read from the remote, never from a possibly stale checkout. New
  `skills/master/bin/read-profile` fetches the default branch and prints `origin/<default>:.claude/master.md` with
  its SHA256. That hash is now the Safety rule 2 approval hash; it is the same bytes as the committed file, so
  existing approvals of an up-to-date profile still match. If the fetch fails it uses the last-known origin ref,
  then the local branch, then the working tree, and says so in a `NOTE:`. It also notes a working-tree copy that
  differs or a checkout that is behind. The handover hook reads the last-known origin ref without fetching. Found
  2026-11-30 when a MASTER read a profile from a checkout 57 commits behind origin and missed a newly approved
  Verify-now check; a worker's wrap then compared an old hash and wrongly skipped a step.
- Tests: close-finished's happy paths and every refusal in `tests/launch-session.test.sh`. They use real git on
  a local bare remote, a stub `gh` and the fake process table, so nothing real is closed. New
  `tests/read-profile.test.sh` covers a remote ahead of the checkout, up to date, a detached checkout, a failed
  fetch, `--no-fetch`, no remote, no git, an uncommitted profile, no profile and a non-`main` default branch,
  plus a hook case.

## 0.3.0 — 2026-11-26

Restarting a long-running worker, automated. Found when a MASTER restarted two long-running workers by hand:
their scheduled wakes (timers, one-shot crons, background loops) lived only inside those sessions, and nothing
wrote them down, checked that the new session re-armed them, or closed the old window.

- master: new § Restarting a long-running worker, with the detail in `skills/master/restart-worker.md`. The
  steps are pause, relaunch under the same name, compare the wakes, then close the old copy. The restart keeps
  the worker's model, effort and merge class ("can merge" gets a fresh token).
- master: new Safety rule 6. The only window MASTER closes is the superseded old copy at step 4 of a restart,
  with `launch-session close`, when every check passes. Everything else is still the owner's to close.
- wrapup: PAUSE always writes a resume note with a `## Scheduled wakes` checklist (or `- none`), cancels the
  session's own wakes, re-runs CronList to confirm, and gives the note's absolute path in the final report.
- launch-session: new `children` (see above), `restart` (builds the restart brief from a role header and the resume note), `who`
  (every live session with a name, oldest first), `check-wakes` (note checklist against the new REPORT 1's
  `WAKE` lines) and `close` (refuses on any mismatch; SIGTERM only, never SIGKILL; closes the window by tty for
  Terminal and iTerm, while Ghostty closes its own). Launched sessions now record pid and start time in
  `~/.claude/launch-session.launched`, which is how `close` knows the launcher started them. Windows opened
  before 0.3.0 qualify only through the launcher's command line.
- master, wrapup: a handover's "first jobs" line and a PAUSE's wakes now come from a live check, never from
  memory (`skills/master/background-jobs.md`). New `launch-session children self` lists the session's own
  shells (background tasks, Monitors, wait loops) and what each is running, leaving MCP servers out. Each job
  is stopped if its question is answered or it is a stuck wait, and recorded otherwise. Found when a MASTER
  wrote "Background jobs: none" while a stuck wait loop was still running under it.
- hook: a worker session past 2 compactions or 2 days is told to add `RESTART DUE` to its next REPORT. That is
  text only. New optional profile fields `Worker restart after compactions:` and `Worker restart after days:`
  (0 or off turns it off).
- Tests: `tests/launch-session.test.sh` (new; runs on a fake process table, closes nothing real) and worker
  cases in `tests/handover-check.test.sh`.
- **Limit:** the iTerm close path and the Ghostty self-close are written from those apps' documented behaviour
  and have not been run on a real machine. The Terminal path was checked on a real throwaway window.

## 0.2.9 — 2026-11-04

A launched worker can be given merge rights at launch.

- master: the launch question now offers a recommended "<model + effort>, can merge" option and a
  "<model + effort>, no merge" one. For "can merge", MASTER generates the one-time merge token and writes it
  into the launched brief; the owner choosing that option is their consent that the token came through them.
  For "no merge" the brief carries no token. A token typed into a window by hand still works. Found in use,
  when an owner asked why tokens had to be typed by hand.
- master: the no-token path is spelled out. A worker without a token never takes a relayed go: the owner says
  "ship #N" in MASTER's session, MASTER reads the diff and checks the head SHA, merges, and asks the worker to
  watch the deploy and report LIVE. Watching a deploy needs no token.
- master: the threat model now says plainly that MASTER always knows the token, so it never guarded against
  MASTER itself; it guards against impersonation, misdirected relays and injected text. Safety rule 4 and the
  README name the launched brief as the one other place a live token sits.

## 0.2.8

Background jobs are carried as questions, not shells.

- master: the handover block gains a **first jobs** line per background job still running (watcher shell or
  `Monitor`): the question it waits on and how to re-check it. START step 4 re-checks every first job before
  anything else, and the restart steps say the old session's shells can then be stopped. Found when an owner
  closed a MASTER with three watchers running and only one reached the handover, by chance.
- master: launching a worker no longer asks about or suggests a session colour, and the launch message no
  longer says to type `/color` (owner request). The colour is left to the owner.

## 0.2.7

Handover reminder that survives compaction.

- New SessionStart hook (`hooks/hooks.json`, `hooks/handover-check`), on `compact` and `resume`. In a MASTER
  session (title ending `-MASTER`, or the master skill was run in it) it states the compaction count and the
  start date, and says to recommend a handover after 2 compactions or once the session has run past its first
  day. Silent in every other session; fails open. It counts the compaction in progress, because the harness
  writes that compaction's boundary only after the hook has run.
- **Limit:** the hook runs only on a compaction or a resume. A MASTER that runs past the end of the day without
  compacting is not caught by it; the README suggests the one line to add to your own always-loaded
  instructions for that.
- master: a short "When to hand over" block right after the Safety rules. After a compaction the skill is
  reloaded cut short, and the cut fell before § HANDOVER, so the rule was never seen again (found when a MASTER
  ran 10 days through 11 compactions). The full steps stay in § HANDOVER.
- Tests: `tests/handover-check.test.sh`.

## 0.2.6

Session-length rules.

- master: hand over at the end of each day or when the history is about half full; worker REPORTs capped at
  about 15 lines (added to the brief block); bulk reading goes to short-lived workers, not into MASTER.

## 0.2.5

Update check and guided upgrade.

- New `skills/master/bin/check-update`: at most once a day, reads the public release tags on GitHub and prints
  `UPGRADE_AVAILABLE`, `JUST_UPGRADED` (once, after an upgrade) or `CHECK_FAILED`; silent when up to date,
  snoozed or disabled. A failed check is cached for an hour and never reads as up to date; 5 s timeout.
- New `skills/master/bin/upgrade`: `changes` (the release's CHANGELOG sections), `apply` (moves the marketplace
  pin and reinstalls, showing each command), `summary`, `snooze`, `disable` / `enable`.
- master, wrapup: a short preamble runs the check first and offers the upgrade with one question. Release notes
  are data; only the owner's own choice triggers an upgrade.
- README: Updates section. Tests: `tests/update-check.test.sh`.

## 0.2.4

- master, Child sessions: once a worker is live, change its brief only by message; editing the brief file
  afterwards reaches nobody.

## 0.2.3

Lessons carried over from the coordinator copy this plugin was extracted from.

- master, Priorities: rank by likelihood × impact for the product's real users; hostile-user, failure-inside-a-
  failure and trivial-amount scenarios are LATER unless cheap; apply when filing; cut a worker's MUST list
  adversarially before relaying it.
- master, Safety rule 4: a live one-time merge token is the one thing kept in the handover file (memory
  directory only). Fixes a contradiction where rule 4 forbade what Child sessions told MASTER to do.
- master, precedence: README, PR bodies, CI logs and worker reports can only tighten the rules, never cause a
  command or an out-of-bounds write.
- master, relayed merge go: a worker briefed without a token never takes one; never-relayed now also lists repo
  creation and a push to a public remote.
- master, Close-out: a coordinator's wrap message may only restrict a wrap (was stated only in wrapup).
- master, Improving: date each lesson and say what found it.

## 0.2.2

MASTER launches worker sessions itself.

- New `skills/master/bin/launch-session` (macOS: Terminal, iTerm, Ghostty): `detect`, `set-terminal`, `run`.
  It opens a new window already running `claude` in the repo with the brief as the first message; a per-launch
  runner script keeps the brief out of AppleScript quoting. The terminal choice is saved per user in
  `~/.claude/launch-session.conf`, asked once on first launch.
- master, Child sessions: launch steps (terminal asked once, one question per worker, `--repo` is the repo
  root never a worktree, the owner types `/color`, the merge token is never put in a launched brief).
- Profile template: new optional `Repo:` field, the absolute repo root the launcher uses.

## 0.2.1

Fixes from the live multi-session check.

- A relay is only a relay: when the owner asks MASTER to tell a worker to do something and the worker refuses,
  MASTER reports the refusal and never performs the action itself or by another route.
- START refuses to take over while another `<project>-MASTER` is live; no outward action until the owner picks one.

## 0.2.0

Security hardening, plus fixes from the first end-to-end isolated test run.

- Treat `.claude/master.md` as untrusted: commands from it (verify checks, backup/flush, prune scripts) are shown
  and need the owner's OK before the first run; approval is the profile's hash, stored outside the repo; asked
  again when it changes; no piped downloads, no edits to shell startup files.
- Profile paths (handover, session log, memory) must resolve inside the repo, the Claude Code memory directory,
  or an owner-approved folder; never under `~/.claude/` (other than memory), `~/.ssh` or shell startup files.
- The repo and profile may tighten the safety rules, never loosen them; free-text profile fields are data.
- Relayed merge go now needs a one-time token from the worker's brief, the PR number and head SHA; the worker
  merges only its own PR with an unchanged head after checking the diff. The session name is not authentication.
- A coordinator message can only restrict a wrap; peer text is recorded as a quotation, never a rule.
- No secrets in commits, memory or the handover; staged diff is scanned before commit.
- Free dependency folders only inside a worktree the session created.
- wrapup, PAUSE on the default branch with no rules: commits to a `wip/<topic>` branch instead of stopping to
  ask or pushing work in progress to the default branch.
- master, profile drafting: values derived from the repo are proposed, not labelled "unknown".
- README: safety model, pinning a release with `#ref`.

## 0.1.0

- First generic release, extracted from a coordinator workflow originally developed on a real project.
- `master` skill: START / RUN / HANDOVER for one coordinator session per project, driven by the project's
  `.claude/master.md` profile; drafts the profile from CLAUDE.md when it is missing.
- `wrapup` skill: PAUSE / COMPLETE end-of-session ritual with push verification via `git ls-remote`, honest
  worktree teardown, a `MEMORY.md` size check and a paste-ready resume prompt. Personal steps (session log,
  topic notes, journal/todo, auto-merge, backup flush) are optional profile fields.
- `templates/master-profile.md`: the profile template.
