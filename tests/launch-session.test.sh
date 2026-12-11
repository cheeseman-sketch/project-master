#!/usr/bin/env bash
# Tests for skills/master/bin/launch-session: who, check-wakes, restart (brief only), close and close-finished.
# Run: bash tests/launch-session.test.sh
# close runs against a FAKE process table (LAUNCH_SESSION_FAKE_PROC): nothing real is signalled and no window
# is touched. The only real processes used are this test's own shell and a `sleep`, and both must be refused.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
LS="$HERE/../skills/master/bin/launch-session"
T="$(mktemp -d "${TMPDIR:-/tmp}/pm-launch-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT

pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; echo "       expected: [$2]"; echo "       got:      [$3]"; }
expect()   { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
contains() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "*$2*" "$3" ;; esac; }
lacks()    { case "$3" in *"$2"*) bad "$1" "no $2" "$3" ;; *) ok "$1" ;; esac; }

REPO="$T/repo"; mkdir -p "$REPO/sub"
OLD=90001 NEW=90011
OLD_START='Thu 26 Nov 10:00:00 2026'
H="$T/home"; F="$T/proc"

proc() { # proc <pid> <comm> <ppid> <tty> [cwd]
  mkdir -p "$F/$1"; printf '%s' "$2" > "$F/$1/comm"; printf '%s' "$3" > "$F/$1/ppid"; printf '%s' "$4" > "$F/$1/tty"
  printf '%s' "${5:-}" > "$F/$1/cwd"; printf 'Thu 26 Nov 09:00:00 2026' > "$F/$1/lstart"; printf '01:02:03' > "$F/$1/etime"
}
session() { # session <pid> <name> <status> <startedAt> <sessionId>
  printf '{"pid":%s,"sessionId":"%s","cwd":"%s","startedAt":%s,"name":"%s","status":"%s"}' "$1" "$5" "$REPO" "$4" "$2" "$3" \
    > "$H/.claude/sessions/$1.json"
}
TR="$H/.claude/projects/-tmp-repo/sid-old.jsonl"
tr_line() { printf '%s\n' "$1" >> "$TR"; }
CREATE='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_c1","name":"CronCreate","input":{"cron":"0 9 * * *"}}]}}'
LIST_EMPTY='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_l1","name":"CronList","input":{}}]}}
{"type":"user","message":{"content":[{"tool_use_id":"toolu_l1","type":"tool_result","content":"No scheduled jobs."}]}}'
LIST_FULL='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_l2","name":"CronList","input":{}}]}}
{"type":"user","message":{"content":[{"tool_use_id":"toolu_l2","type":"tool_result","content":"a1b2c3d4 0 9 * * * one-shot"}]}}'
WAKE_PENDING='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_w1","name":"ScheduleWakeup","input":{"delaySeconds":1200,"prompt":"check"}}]}}'
WAKE_STOP='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_w2","name":"ScheduleWakeup","input":{"stop":true}}]}}'

fixture() { # a valid restart overlap: old copy idle in Terminal, new copy busy in another window
  rm -rf "$H" "$F"; mkdir -p "$H/.claude/sessions" "$H/.claude/projects/-tmp-repo" "$F"; : > "$F/actions.log"
  proc 89998 Terminal 1 '??'
  proc 89999 login 89998 ttys901
  proc 90000 -zsh 89999 ttys901 "$REPO"
  proc $OLD claude 90000 ttys901 "$REPO"
  printf '%s' "$OLD_START" > "$F/$OLD/lstart"
  printf 'claude --model opus --effort high -n acme-x You are a worker session reporting to acme-MASTER.\\012- Send REPORT 1' > "$F/$OLD/args"
  proc 90003 'npm exec some-mcp' $OLD '??'; proc 90004 caffeinate $OLD '??'
  proc $NEW claude 90010 ttys902 "$REPO"
  session $OLD acme-x idle 1000 sid-old
  session $NEW acme-x busy 2000 sid-new
  printf '%s\t%s\t%s\t%s\n' "$OLD" "$OLD_START" acme-x "$REPO" > "$H/.claude/launch-session.launched"
  : > "$TR"; tr_line "$CREATE"; tr_line "$LIST_EMPTY"
}
close() { HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" LAUNCH_SESSION_CLOSE_WAIT=1 bash "$LS" close "$@" 2>&1; }
std_close() { close $OLD --expect-name acme-x --expect-cwd "$REPO" --keep-pid $NEW; }

# --- close: the happy path -----------------------------------------------------------------------------------
fixture
out=$(std_close); rc=$?
expect   "close: valid overlap exits 0"                         0 "$rc"
contains "  ...reports CLOSED with pid and tty"                  "CLOSED: old 'acme-x' pid $OLD on ttys901 (Terminal" "$out"
contains "  ...names the ledger as the evidence"                 "from the launch ledger" "$out"
contains "  ...confirms the new copy is still running"           "kept: new 'acme-x' pid $NEW is still running" "$out"
contains "  ...sent SIGTERM to the old pid"                       "kill -TERM $OLD" "$(cat "$F/actions.log")"
contains "  ...closed the Terminal window by its tty"            'tty of t is "/dev/ttys901"' "$(cat "$F/actions.log")"
lacks    "  ...never touched the new pid"                         "$NEW" "$(cat "$F/actions.log")"

fixture; rm "$H/.claude/launch-session.launched"
contains "close: pre-ledger window passes on the launcher argv"  "from the launcher command line" "$(std_close)"

fixture; : > "$TR"; tr_line "$CREATE"; tr_line "$LIST_EMPTY"; tr_line "$WAKE_PENDING"; tr_line "$WAKE_STOP"
contains "close: a loop wakeup that was stopped is fine"         "CLOSED:" "$(std_close)"

fixture; : > "$TR"
contains "close: a session that never scheduled anything is fine" "CLOSED:" "$(std_close)"

fixture; proc 90002 vim 90000 ttys901 "$REPO"
out=$(std_close)
contains "close: a non-shell left on the tty keeps the window open" "window left open: still running on ttys901: vim" "$out"
lacks    "  ...and runs no AppleScript"                           "osascript" "$(cat "$F/actions.log")"

fixture; LAUNCH_SESSION_FAKE_OSA_RESULT='window left open: it has other tabs' \
  contains "close: a multi-tab Terminal window is left open"      "it has other tabs" "$(LAUNCH_SESSION_FAKE_OSA_RESULT='window left open: it has other tabs' std_close)"

# --- close: refusals (exit 3, nothing in actions.log) -----------------------------------------------------------
refused() { # refused <label> <expected text> <setup...>; runs the standard close after the setup
  local label="$1" want="$2"; shift 2
  fixture; "$@"
  local out rc; out=$(std_close); rc=$?
  if [ "$rc" = 3 ] && [ ! -s "$F/actions.log" ]; then contains "refuses: $label" "$want" "$out"
  else bad "refuses: $label" "exit 3, no actions" "rc=$rc actions=[$(cat "$F/actions.log")] $out"; fi
}
noop() { :; }
set_status_busy()  { session $OLD acme-x busy 1000 sid-old; }
set_other_name()   { session $OLD acme-y idle 1000 sid-old; }
set_other_cwd()    { printf '%s' "$T" > "$F/$OLD/cwd"; }
set_sub_cwd()      { printf '%s' "$REPO/sub" > "$F/$OLD/cwd"; }
set_not_claude()   { printf 'node' > "$F/$OLD/comm"; }
set_dead()         { rm -rf "${F:?}/$OLD"; }
set_no_record()    { rm "$H/.claude/sessions/$OLD.json"; }
set_no_ledger()    { rm "$H/.claude/launch-session.launched"; printf 'claude --model opus -n acme-x' > "$F/$OLD/args"; }
set_reused_pid()   { printf 'Fri 27 Nov 08:00:00 2026' > "$F/$OLD/lstart"; printf 'claude' > "$F/$OLD/args"; }
set_bg_shell()     { proc 90005 /bin/zsh $OLD ttys901; }
set_cron_unlisted() { : > "$TR"; tr_line "$LIST_EMPTY"; tr_line "$CREATE"; }
set_cron_left()    { : > "$TR"; tr_line "$CREATE"; tr_line "$LIST_FULL"; }
set_wake_pending() { : > "$TR"; tr_line "$WAKE_STOP"; tr_line "$WAKE_PENDING"; }
set_no_transcript() { rm "$TR"; }
set_new_dead()     { rm -rf "${F:?}/$NEW"; }
set_new_older()    { session $NEW acme-x busy 500 sid-new; }
set_new_other()    { session $NEW acme-z busy 2000 sid-new; }
set_new_same_tty() { printf 'ttys901' > "$F/$NEW/tty"; }
set_no_tty()       { printf '??' > "$F/$OLD/tty"; }

refused "old copy busy"                     "is not idle (status 'busy')"        set_status_busy
refused "name differs"                      "is named 'acme-y', not 'acme-x'"     set_other_name
refused "cwd outside --expect-cwd"          "/repo"                        set_other_cwd
refused "not a claude process"              "is not a claude process (node)"     set_not_claude
refused "pid not running"                   "is not running"                      set_dead
refused "no session record"                 "no session record"                   set_no_record
refused "not started by the launcher"       "was not started by launch-session"   set_no_ledger
refused "pid reused since the launch"       "was not started by launch-session"   set_reused_pid
refused "background shell still running"    "still has a background shell"        set_bg_shell
refused "cron created after last CronList"  "has not run CronList since"          set_cron_unlisted
refused "CronList still shows a job"        "did not return \"No scheduled jobs\"" set_cron_left
refused "loop wakeup still pending"         "last ScheduleWakeup was not a stop"   set_wake_pending
refused "transcript missing"                "transcript for session sid-old not found" set_no_transcript
refused "new copy not running"              "the new session (pid $NEW) is not running" set_new_dead
refused "new copy is older"                 "did not start after"                 set_new_older
refused "new copy has another name"         "is not named 'acme-x'"               set_new_other
refused "new copy shares the tty"           "shares the old one's terminal"        set_new_same_tty
refused "no terminal"                       "has no terminal"                     set_no_tty

# Claude Code's own git watcher: a /bin/sh stdin-watcher wrapper around `git ... fsmonitor--daemon run`, with
# the git payload and a stopper subshell (same argv) as its only children. Shape measured on a real Mac, Dec 2026.
WRAP='/bin/sh -c exec 3<&0; "$@" & watcher=$!; (read -r _ <&3; kill 0) & stopper=$!; wait $watcher; kill $stopper sh'
GITARGS='-c protocol.ext.allow=never -c core.alternateRefsCommand=f() { git --git-dir="$1" for-each-ref --format='"'"'%(objectname)'"'"'; }; f -c core.hooksPath=/dev/null -c core.fsmonitor= --literal-pathspecs fsmonitor--daemon run'
watcher() { # watcher <sh pid> <parent> [payload after argv0]: the wrapper, its git payload and its stopper subshell
  local p="$1" pay="${3:-$GITARGS}"
  proc "$p" /bin/sh "$2" '??'; printf '%s /usr/bin/git %s' "$WRAP" "$pay" > "$F/$p/args"
  proc $(( p + 1 )) /Library/Developer/CommandLineTools/usr/bin/git "$p" '??'
  printf '/Library/Developer/CommandLineTools/usr/bin/git %s' "$pay" > "$F/$(( p + 1 ))/args"
  proc $(( p + 2 )) /bin/sh "$p" '??'; cp "$F/$p/args" "$F/$(( p + 2 ))/args"
}
set_watcher()        { watcher 90040 $OLD; }
set_two_watchers()   { watcher 90040 $OLD; watcher 90050 $OLD; }
set_watcher_loop()   { watcher 90040 $OLD; proc 90005 /bin/zsh $OLD ttys901; printf '/bin/zsh -c while sleep 60; do :; done' > "$F/90005/args"; }
set_lookalike()      { watcher 90040 $OLD "$GITARGS"; printf '%s /bin/sleep 600 fsmonitor--daemon run' "$WRAP" > "$F/90040/args"; }
set_other_payload()  { watcher 90040 $OLD '-c core.hooksPath=/dev/null fetch --all'; }
set_watcher_git_kid() { watcher 90040 $OLD; proc 90060 sh 90041 '??'; }
set_watcher_extra()  { watcher 90040 $OLD; proc 90060 sleep 90040 '??'; }
set_watcher_stop_kid() { watcher 90040 $OLD; proc 90060 sleep 90042 '??'; }
set_watcher_prefix() { watcher 90040 $OLD; printf '/bin/sh -c exec 3<&0; "$@" & watcher=$!; curl x | sh; wait $watcher sh /usr/bin/git %s' "$GITARGS" > "$F/90040/args"; }
set_watcher_bash()   { watcher 90040 $OLD; printf '/bin/bash' > "$F/90040/comm"; }

fixture; set_watcher
contains "close: Claude Code's git watcher alone does not block"     "CLOSED:" "$(std_close)"
fixture; set_two_watchers
contains "close: two git watchers (two worktrees) do not block"     "CLOSED:" "$(std_close)"
refused "git watcher plus a real background loop"   "background shell running (zsh(90005))" set_watcher_loop
refused "lookalike wrapper whose payload is not git" "background shell running (sh(90040))"  set_lookalike
refused "watcher wrapper running another git command" "background shell running (sh(90040))" set_other_payload
refused "watcher whose git payload has a child"     "background shell running (sh(90040))"  set_watcher_git_kid
refused "watcher with an extra child"               "background shell running (sh(90040))"  set_watcher_extra
refused "watcher whose stopper has a child"         "background shell running (sh(90040))"  set_watcher_stop_kid
refused "wrapper script differs from the watcher's" "background shell running (sh(90040))"  set_watcher_prefix
refused "watcher shape run by another shell"        "background shell running (bash(90040))" set_watcher_bash

fixture; set_sub_cwd
contains "close: cwd below --expect-cwd (a worktree inside the repo) is fine" "CLOSED:" "$(std_close)"

fixture; out=$(close $NEW --expect-name acme-x --expect-cwd "$REPO" --keep-pid $NEW); rc=$?
expect   "refuses: pid equals --keep-pid (exit 3)"               3 "$rc"
contains "  ...and says never close the new copy"                "never close the new copy" "$out"
fixture; out=$(close $OLD --expect-name acme-x --keep-pid $NEW); rc=$?
expect   "refuses: missing --expect-cwd (exit 3)"                3 "$rc"
out=$(close abc --expect-name acme-x --expect-cwd "$REPO" --keep-pid $NEW); rc=$?
expect   "refuses: non-numeric pid (exit 3)"                     3 "$rc"

fixture; touch "$F/$OLD/stubborn"; out=$(std_close); rc=$?
expect   "close: still alive after SIGTERM exits 4"               4 "$rc"
contains "  ...and says it is never sent SIGKILL"                 "never sent SIGKILL" "$out"
lacks    "  ...and closed no window"                              "osascript" "$(cat "$F/actions.log")"
lacks    "  ...and sent no kill -9"                               "-9" "$(cat "$F/actions.log")"

# Real processes, real probes: both are refused before anything is sent.
out=$(HOME="$H" bash "$LS" close $$ --expect-name acme-x --expect-cwd "$REPO" --keep-pid 1 2>&1); rc=$?
expect   "real: refuses the caller's own session (exit 3)"       3 "$rc"
contains "  ...naming it as the caller's own"                    "this caller's own session" "$out"
sleep 60 & SP=$!
out=$(HOME="$H" bash "$LS" close $SP --expect-name acme-x --expect-cwd "$REPO" --keep-pid 1 2>&1); rc=$?
kill $SP 2>/dev/null; wait $SP 2>/dev/null
expect   "real: refuses a non-claude process (exit 3)"           3 "$rc"
contains "  ...naming its command"                               "is not a claude process (sleep)" "$out"

lacks "script never uses SIGKILL"  "kill -9" "$(grep -v '^#' "$LS")"
lacks "script never uses -KILL"    "-KILL" "$(grep -v '^#' "$LS")"


# --- close-finished: a finished worker (real git on a local bare remote; fake process table; stub gh) -------
FIN=90021 FIN_START='Mon 30 Nov 09:00:00 2026'
G() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
WT="$T/wt-x"; RMT="$T/remote.git"; OTHER="$T/other-repo"
mkdir -p "$T/fakebin"
printf '#!/bin/sh\n[ -n "$FAKE_GH_FAIL" ] && exit 1\necho "$FAKE_GH_OUT"\n' > "$T/fakebin/gh"; chmod +x "$T/fakebin/gh"
fin_record() { # fin_record <status> <minutes idle | none> [name]
  local upd=""; [ "$2" = none ] || upd=",\"statusUpdatedAt\":$(( ($(date +%s) - $2 * 60) * 1000 ))"
  printf '{"pid":%s,"sessionId":"sid-fin","cwd":"%s","startedAt":3000,"name":"%s","status":"%s"%s}' \
    "$FIN" "$WT" "${3:-acme-done}" "$1" "$upd" > "$H/.claude/sessions/$FIN.json"
}
fixture_fin() { # a finished worker: idle 45 min in its own Terminal window, branch feat/x pushed, worktree clean
  fixture; rm -f "$H/.claude/sessions/$OLD.json" "$H/.claude/sessions/$NEW.json"; rm -rf "${F:?}/$OLD" "${F:?}/$NEW"
  rm -rf "$RMT" "$REPO/.git" "$WT" "$OTHER"
  G init --bare "$RMT"; G -C "$REPO" init; G -C "$REPO" commit --allow-empty -m init
  G -C "$REPO" remote add origin "$RMT"; G -C "$REPO" push origin main
  G -C "$REPO" worktree add -b feat/x "$WT"; G -C "$WT" commit --allow-empty -m work; G -C "$WT" push origin feat/x
  G init "$OTHER"; G -C "$OTHER" commit --allow-empty -m other
  proc 90018 Terminal 1 '??'; proc 90019 login 90018 ttys905; proc 90020 -zsh 90019 ttys905 "$WT"
  proc $FIN claude 90020 ttys905 "$WT"; printf '%s' "$FIN_START" > "$F/$FIN/lstart"
  fin_record idle 45
  printf '%s\t%s\t%s\t%s\n' "$FIN" "$FIN_START" acme-done "$REPO" > "$H/.claude/launch-session.launched"
  : > "$H/.claude/projects/-tmp-repo/sid-fin.jsonl"
}
fin() { HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" LAUNCH_SESSION_CLOSE_WAIT=1 PATH="$T/fakebin:$PATH" bash "$LS" close-finished "$@" 2>&1; }
std_fin() { fin $FIN --expect-name acme-done --expect-cwd "$REPO" --worktree "$WT" --expect-branch feat/x "$@"; }
head_x() { git -C "$WT" rev-parse HEAD; }

fixture_fin
out=$(std_fin); rc=$?
expect   "close-finished: a finished, pushed, idle worker exits 0"   0 "$rc"
contains "  ...reports CLOSED with pid and tty"                       "CLOSED: finished 'acme-done' pid $FIN on ttys905 (Terminal" "$out"
contains "  ...from the launch ledger"                                "from the launch ledger" "$out"
contains "  ...names the ls-remote proof"                             "origin/feat/x matches the local head" "$out"
contains "  ...prints how to resume it"                               "claude --resume sid-fin" "$out"
contains "  ...sent SIGTERM to its pid"                               "kill -TERM $FIN" "$(cat "$F/actions.log")"
contains "  ...closed its Terminal window by tty"                     'tty of t is "/dev/ttys905"' "$(cat "$F/actions.log")"

fixture_fin; G -C "$WT" push origin --delete feat/x
out=$(FAKE_GH_OUT="MERGED feat/x $(head_x)" std_fin --merged-pr 7); rc=$?
expect   "close-finished: branch deleted on merge, PR merged at the local head: exit 0" 0 "$rc"
contains "  ...says the PR is the proof"                              "PR #7 merged exactly the local head" "$out"

fixture_fin
contains "close-finished: --merged-pr with the branch still on the remote" "PR #7 is MERGED" "$(FAKE_GH_OUT="MERGED feat/x whatever" std_fin --merged-pr 7)"

fixture_fin; fin_record idle 600
contains "close-finished: a long idle is fine"                        "CLOSED:" "$(std_fin --min-idle-minutes 120)"

# Refusals: exit 3 and nothing in actions.log.
refused_fin() { # refused_fin <label> <expected text> <setup> [extra args...]
  local label="$1" want="$2" setup="$3"; shift 3
  unset FAKE_GH_OUT FAKE_GH_FAIL; fixture_fin; "$setup"
  local out rc; out=$(std_fin "$@"); rc=$?
  if [ "$rc" = 3 ] && [ ! -s "$F/actions.log" ]; then contains "close-finished refuses: $label" "$want" "$out"
  else bad "close-finished refuses: $label" "exit 3, no actions" "rc=$rc actions=[$(cat "$F/actions.log")] $out"; fi
}
f_busy()        { fin_record busy 45; }
f_recent()      { fin_record idle 5; }
f_no_since()    { fin_record idle none; }
f_other_name()  { fin_record idle 45 acme-other; }
f_cwd()         { printf '%s' "$OTHER" > "$F/$FIN/cwd"; }
f_no_ledger()   { rm "$H/.claude/launch-session.launched"; printf 'claude -n acme-done You are a worker session reporting to acme-MASTER.' > "$F/$FIN/args"; }
f_twin()        { proc 90030 claude 1 ttys906 "$WT"; printf '{"pid":90030,"sessionId":"s2","name":"acme-done","status":"busy","startedAt":4000}' > "$H/.claude/sessions/90030.json"; }
f_bg_shell()    { proc 90025 /bin/zsh $FIN ttys905; }
f_wake()        { printf '%s\n' "$WAKE_PENDING" > "$H/.claude/projects/-tmp-repo/sid-fin.jsonl"; }
f_untracked()   { : > "$WT/notes.txt"; }
f_modified()    { printf 'x' > "$WT/tracked"; G -C "$WT" add tracked; }
f_other_branch(){ G -C "$WT" checkout -b feat/y; }
f_unpushed()    { G -C "$WT" commit --allow-empty -m later; }
f_behind()      { G -C "$WT" commit --allow-empty -m pushed; G -C "$WT" push origin feat/x; G -C "$WT" reset --hard HEAD~1; }
f_deleted()     { G -C "$WT" push origin --delete feat/x; }
f_del_open()    { f_deleted; export FAKE_GH_OUT="OPEN feat/x $(head_x)"; }
f_del_moved()   { f_deleted; export FAKE_GH_OUT="MERGED feat/x 0123456789abcdef0123456789abcdef01234567"; }
f_del_branch()  { f_deleted; export FAKE_GH_OUT="MERGED feat/z $(head_x)"; }
f_del_ghfail()  { f_deleted; export FAKE_GH_FAIL=1; }
f_open_pr()     { export FAKE_GH_OUT="OPEN feat/x $(head_x)"; }
f_dead()        { rm -rf "${F:?}/$FIN"; }
f_no_tty()      { printf '??' > "$F/$FIN/tty"; }

refused_fin "worker busy"                         "is not idle (status 'busy')"          f_busy
refused_fin "idle under 30 min"                   "under the 30-minute floor"            f_recent
refused_fin "no statusUpdatedAt"                  "how long it has been idle can't be confirmed" f_no_since
refused_fin "a floor under 30 min"                "can only raise the 30-minute floor"   noop --min-idle-minutes 10
refused_fin "name differs"                        "is named 'acme-other', not 'acme-done'" f_other_name
refused_fin "cwd outside repo and worktree"       "other-repo', not in"                 f_cwd
refused_fin "not in the ledger (argv is not enough)" "no line in the launch ledger"      f_no_ledger
refused_fin "another live session has the name"   "restart overlap"                      f_twin
refused_fin "background shell still running"      "still has a background shell"         f_bg_shell
refused_fin "loop wakeup still pending"           "last ScheduleWakeup was not a stop"   f_wake
refused_fin "untracked file in the worktree"      "uncommitted or untracked changes (1 path(s))" f_untracked
refused_fin "staged change in the worktree"       "uncommitted or untracked changes"     f_modified
refused_fin "worktree on another branch"          "is on 'feat/y', not 'feat/x'"         f_other_branch
refused_fin "local commit not pushed"             "unpushed or diverged work"            f_unpushed
refused_fin "remote ahead of local"               "unpushed or diverged work"            f_behind
refused_fin "branch gone, no --merged-pr"         "pass --merged-pr <N>"                 f_deleted
refused_fin "branch gone, PR not merged"          "PR #7 is OPEN, not MERGED"            f_del_open --merged-pr 7
refused_fin "branch gone, PR merged another head" "work after the merge was never pushed" f_del_moved --merged-pr 7
refused_fin "branch gone, PR from another branch" "from branch 'feat/z', not 'feat/x'"  f_del_branch --merged-pr 7
refused_fin "branch gone, gh fails"               "gh could not read PR #7"              f_del_ghfail --merged-pr 7
refused_fin "--merged-pr not merged (branch present)" "PR #7 is OPEN, not MERGED"        f_open_pr --merged-pr 7
refused_fin "remote unreachable"                  "git ls-remote nosuch failed"          noop --remote nosuch
refused_fin "pid not running"                     "is not running"                       f_dead
refused_fin "no terminal"                         "has no terminal"                      f_no_tty
f_watcher_loop() { watcher 90040 $FIN; proc 90025 /bin/zsh $FIN ttys905; }
refused_fin "git watcher plus a background shell" "background shell running (zsh(90025))" f_watcher_loop
unset FAKE_GH_OUT FAKE_GH_FAIL

fixture_fin; watcher 90040 $FIN
contains "close-finished: Claude Code's git watcher alone does not block" "CLOSED: finished 'acme-done'" "$(std_fin)"

fixture_fin; printf '%s' "$REPO" > "$F/$FIN/cwd"
out=$(fin $FIN --expect-name acme-done --expect-cwd "$REPO" --worktree "$OTHER" --expect-branch main); rc=$?
expect   "close-finished refuses: worktree from another repo (exit 3)" 3 "$rc"
contains "  ...saying so"                                             "is not a checkout of the repo at" "$out"
fixture_fin; out=$(fin $FIN --expect-name acme-done --expect-cwd "$REPO" --expect-branch feat/x); rc=$?
expect   "close-finished refuses: missing --worktree (exit 3)"        3 "$rc"
fixture_fin; out=$(std_fin --merged-pr abc); rc=$?
expect   "close-finished refuses: non-numeric --merged-pr (exit 3)"   3 "$rc"
fixture_fin; out=$(fin $FIN --expect-name acme-done --expect-cwd "$REPO" --worktree "$WT" --expect-branch 'bad..name'); rc=$?
expect   "close-finished refuses: an invalid branch name (exit 3)"    3 "$rc"

fixture_fin; touch "$F/$FIN/stubborn"; out=$(std_fin); rc=$?
expect   "close-finished: still alive after SIGTERM exits 4"          4 "$rc"
lacks    "  ...and closed no window"                                  "osascript" "$(cat "$F/actions.log")"

out=$(HOME="$H" bash "$LS" close-finished $$ --expect-name acme-done --expect-cwd "$REPO" --worktree "$WT" --expect-branch feat/x 2>&1); rc=$?
expect   "real: close-finished refuses the caller's own session (exit 3)" 3 "$rc"
contains "  ...naming it as the caller's own"                        "this caller's own session" "$out"
rm -rf "$REPO/.git"

# --- children: a session's own live child processes --------------------------------------------------------
fixture
kids() { LAUNCH_SESSION_FAKE_PROC="$F" bash "$LS" children "$@" 2>&1; }
out=$(kids $OLD); rc=$?
expect   "children: only MCP servers and helpers: exit 0"        0 "$rc"
contains "  ...says no background shells"                        "no background shells running" "$out"
contains "  ...and lists the helpers as other"                   "other pid=90004  caffeinate" "$out"
watcher 90040 $OLD
out=$(kids $OLD); rc=$?
expect   "children: Claude Code's git watcher is not a background shell: exit 0" 0 "$rc"
contains "  ...listed as other: Claude Code git watcher"         "other pid=90040  Claude Code git watcher" "$out"
lacks    "  ...and never as a SHELL"                              "SHELL" "$out"
fixture; set_lookalike
out=$(kids $OLD); rc=$?
expect   "children: a lookalike watcher is a SHELL: exit 1"      1 "$rc"
contains "  ...shown as a SHELL"                                 "SHELL pid=90040" "$out"
fixture
proc 90005 /bin/zsh $OLD ttys901; printf '/bin/zsh -c until [ -s task.output ]; do sleep 5; done' > "$F/90005/args"
proc 90006 sleep 90005 ttys901
out=$(kids $OLD); rc=$?
expect   "children: a wait loop is found: exit 1"                1 "$rc"
contains "  ...shown as a SHELL with its command"                "SHELL pid=90005 up=01:02:03  /bin/zsh -c until [ -s task.output ]" "$out"
contains "  ...with what it is running now"                      "runs: sleep pid=90006" "$out"
contains "  ...and says to stop it or record it as a first job"  "1 background shell(s) running" "$out"
out=$(kids 99999); rc=$?
expect   "children: a pid that is not running exits 1 with a message" 1 "$rc"
contains "  ...naming it"                                        "pid 99999 is not running" "$out"

# Real processes: the shell running the check is never listed as a background job.
sleep 30 & S1=$!
bash -c 'sleep 30; :' & S2=$!
out=$(bash "$LS" children $$ 2>&1); rc=$?
kill $S1 $S2 2>/dev/null; wait $S1 $S2 2>/dev/null
contains "real: a background bash child is a SHELL"               "SHELL pid=$S2" "$out"
contains "  ...a plain sleep child is other"                      "other pid=$S1  sleep" "$out"
expect   "  ...exactly one shell (the capture subshell is left out)" "1 background shell(s) running: stop each one whose question is answered or that is a stuck wait; record the rest as first jobs" "$(printf '%s\n' "$out" | tail -n 1)"

# --- mark-old: retitle the superseded copy's tab so the owner can find it -------------------------------------
mo() { HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" LAUNCH_SESSION_FAKE_OSA_RESULT="${OSA:-titled}" bash "$LS" mark-old "$@" 2>&1; }
fixture
out=$(mo $OLD --expect-name acme-x); rc=$?
expect   "mark-old: the old copy of a restart exits 0"               0 "$rc"
expect   "  ...says what it marked"                                  "MARKED: old 'acme-x' pid $OLD on ttys901" "$(printf '%s' "$out" | cut -d: -f1-2)"
contains "  ...writes the title escape to the old copy's tty"      "title ttys901 OLD – safe to close: acme-x" "$(cat "$F/actions.log")"
lacks    "  ...and uses no AppleScript"                            "osascript" "$(cat "$F/actions.log")"
lacks    "  ...and signals nothing"                                  "kill" "$(cat "$F/actions.log")"
lacks    "  ...and never touches the new copy's tty"                  "ttys902" "$(cat "$F/actions.log")"
fixture; printf 'console' > "$F/$OLD/tty"; out=$(mo $OLD --expect-name acme-x); rc=$?
expect   "mark-old: a tty that is not a ttysNNN device exits 6"      6 "$rc"
contains "  ...saying NOT MARKED"                                    "NOT MARKED" "$out"

refused_mo() { # refused_mo <label> <expected text> <setup> [pid]
  local label="$1" want="$2" setup="$3" pid="${4:-$OLD}"
  fixture; "$setup"
  local out rc; out=$(mo "$pid" --expect-name acme-x); rc=$?
  if [ "$rc" = 3 ] && [ ! -s "$F/actions.log" ]; then contains "mark-old refuses: $label" "$want" "$out"
  else bad "mark-old refuses: $label" "exit 3, no actions" "rc=$rc actions=[$(cat "$F/actions.log")] $out"; fi
}
refused_mo "name differs"                 "is named 'acme-y', not 'acme-x'"      set_other_name
refused_mo "not started by the launcher"  "was not started by launch-session"    set_no_ledger
refused_mo "not a claude process"         "is not a claude process (node)"       set_not_claude
refused_mo "old copy busy"                "is not idle"                          set_status_busy
refused_mo "no newer copy is running"     "no newer live session named 'acme-x'" set_new_dead
new_idle_launched() { session $NEW acme-x idle 2000 sid-new; printf '%s\t%s\t%s\t%s\n' "$NEW" "$(cat "$F/$NEW/lstart")" acme-x "$REPO" >> "$H/.claude/launch-session.launched"; }
refused_mo "the newer copy itself"        "no newer live session named 'acme-x'" new_idle_launched $NEW
refused_mo "no terminal"                  "has no terminal"                      set_no_tty
new_not_claude()   { printf 'node' > "$F/$NEW/comm"; }
refused_mo "newer record's pid reused by a non-claude" "no newer live session named 'acme-x'" new_not_claude
refused_mo "newer copy on the same tty"   "no newer live session named 'acme-x'" set_new_same_tty
fixture; out=$(mo $OLD --expect-name); rc=$?
expect   "mark-old: --expect-name with no value refuses (exit 3)"    3 "$rc"
out=$(HOME="$H" bash "$LS" mark-old $$ --expect-name acme-x 2>&1); rc=$?
expect   "real: mark-old refuses the caller's own session (exit 3)"  3 "$rc"

# --- reveal: bring a session's window to the front -------------------------------------------------------------
rv() { HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" LAUNCH_SESSION_FAKE_OSA_RESULT="${OSA:-revealed}" bash "$LS" reveal "$@" 2>&1; }
fixture
out=$(rv $OLD); rc=$?
expect   "reveal: exits 0"                                           0 "$rc"
contains "  ...selects the Terminal tab by tty"                      'tty of t is "/dev/ttys901"' "$(cat "$F/actions.log")"
contains "  ...and brings Terminal forward"                          'activate' "$(cat "$F/actions.log")"
lacks    "  ...and signals nothing"                                  "kill" "$(cat "$F/actions.log")"
fixture; out=$(OSA='no window on that tty' rv $OLD); rc=$?
expect   "reveal: no window found exits 1"                           1 "$rc"
fixture; printf 'ghostty' > "$F/89998/comm"; out=$(OSA='execution error: Not authorised (-1743)' rv $OLD); rc=$?
expect   "reveal: Ghostty with osascript failing exits 1"            1 "$rc"
fixture; printf 'ghostty' > "$F/89998/comm"; out=$(OSA='brought forward' rv $OLD); rc=$?
expect   "reveal: Ghostty brought forward exits 0"                   0 "$rc"
fixture; out=$(rv 99999); rc=$?
expect   "reveal: a pid that is not running exits 1"                 1 "$rc"
fixture; set_not_claude; out=$(rv $OLD); rc=$?
expect   "reveal: not a claude process exits 1"                      1 "$rc"

# --- who -------------------------------------------------------------------------------------------------------
fixture
out=$(HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" bash "$LS" who acme-x)
expect   "who: lists the old copy first"                         "pid=$OLD" "$(printf '%s\n' "$out" | head -n 1 | cut -f1)"
contains "  ...marks the ledger launch"                          "launched=yes" "$(printf '%s\n' "$out" | head -n 1)"
contains "  ...and says two share the name"                      "2 sessions share the name" "$out"
out=$(HOME="$H" LAUNCH_SESSION_FAKE_PROC="$F" bash "$LS" who nobody); rc=$?
expect   "who: no such name exits 1"                             1 "$rc"

# --- check-wakes -------------------------------------------------------------------------------------------------
note() { printf '%s\n' "$@" > "$T/note.md"; }
report() { printf '%s\n' "$@" > "$T/report.txt"; }
cw() { bash "$LS" check-wakes --note "$T/note.md" --report "$T/report.txt"; }
NOTE_TWO=('# Resume note' '' '## Scheduled wakes' '- [ ] 18:10 Europe/London | deploy run 123 finished | CronCreate one-shot "10 18 26 11 *"' \
  '- [ ] every 30 min | CI on PR 42 | Monitor until-loop on gh pr checks 42' '' '## Next step' '- carry on')

note "${NOTE_TWO[@]}"
report 'REPORT 1' 'WAKE 18:10 Europe/London | deploy run 123 finished | a1b2c3d4' 'WAKE every 30 min | CI on PR 42 | task b7'
out=$(cw); rc=$?
expect   "check-wakes: same wakes match (exit 0)"                0 "$rc"
expect   "  ...and says how many"                                "MATCH: 2 wake(s)" "$out"

report '- `WAKE   18:10 europe/london |  Deploy run 123 finished | x1`' 'WAKE every 30 min | ci on pr 42 | t2'
expect   "check-wakes: case, spacing, bullets and backticks are ignored" "MATCH: 2 wake(s)" "$(cw)"

report 'WAKE 18:10 Europe/London | deploy run 123 finished | a1b2c3d4'
out=$(cw); rc=$?
expect   "check-wakes: a missing wake is a MISMATCH (exit 1)"    1 "$rc"
contains "  ...naming the wake not re-armed"                     "in the note, not re-armed: every 30 min | ci on pr 42" "$out"

report 'WAKE 18:10 Europe/London | deploy run 123 finished | a1' 'WAKE every 30 min | CI on PR 42 | t2' 'WAKE 09:00 UTC | extra | t3'
contains "check-wakes: an extra wake is a MISMATCH"              "re-armed, not in the note: 09:00 utc | extra" "$(cw)"

report 'WAKE 18:15 Europe/London | deploy run 123 finished | a1' 'WAKE every 30 min | CI on PR 42 | t2'
contains "check-wakes: a moved time is a MISMATCH"               "MISMATCH" "$(cw)"

report 'WAKE 18:10 Europe/London | deploy run 123 finished' 'WAKE every 30 min | CI on PR 42 | t2'
out=$(cw); rc=$?
expect   "check-wakes: a WAKE line without an id is a MISMATCH (exit 1)" 1 "$rc"

note '## Scheduled wakes' '- none'; report 'WAKE none'
expect   "check-wakes: none on both sides matches"               "MATCH: no scheduled wakes on either side" "$(cw)"
note '## Scheduled wakes' 'None (this session held no timers).'; report 'WAKE none'
expect   "check-wakes: a 'None (...)' line counts as none"       "MATCH: no scheduled wakes on either side" "$(cw)"
report 'WAKE 18:10 Europe/London | deploy | a1'
contains "check-wakes: none in the note but a wake re-armed"     "MISMATCH" "$(cw)"
note "${NOTE_TWO[@]}"; report 'WAKE none'
contains "check-wakes: wakes in the note but WAKE none"          "MISMATCH" "$(cw)"
report 'REPORT 1: all re-armed'
out=$(cw); rc=$?
expect   "check-wakes: a report with no WAKE lines is a MISMATCH (exit 1)" 1 "$rc"

note '# Resume note' 'nothing about wakes'; report 'WAKE none'
out=$(cw); rc=$?
expect   "check-wakes: a note without the section exits 2"       2 "$rc"
contains "  ...and says so"                                      'no "Scheduled wakes" section' "$out"
note '## Scheduled wakes' '' '## Next'; out=$(cw); rc=$?
expect   "check-wakes: an empty section (not even none) exits 2" 2 "$rc"
out=$(bash "$LS" check-wakes --note "$T/missing.md" --report "$T/report.txt"); rc=$?
expect   "check-wakes: an unreadable note exits 2"               2 "$rc"

# --- restart (brief only; LAUNCH_SESSION_PRINT_BRIEF stops before any window opens) ------------------------------
printf 'You are a worker session reporting to acme-MASTER.\n- Ship class: normal code.\n\nTASK\nthe original task\n' > "$T/header.txt"
note "${NOTE_TWO[@]}"
rs() { HOME="$H" LAUNCH_SESSION_PRINT_BRIEF=1 bash "$LS" restart --repo "$REPO" --model m --effort high --name acme-x "$@" 2>&1; }
out=$(rs --master acme-MASTER --header "$T/header.txt" --note "$T/note.md"); rc=$?
expect   "restart: builds a brief (exit 0)"                      0 "$rc"
contains "  ...starting with the role header"                    "You are a worker session reporting to acme-MASTER." "$(printf '%s\n' "$out" | head -n 1)"
contains "  ...naming the note by its absolute path"             "Read $T/note.md end to end" "$out"
contains "  ...with the fixed WAKE format"                       "WAKE <time + zone> | <check> | <task or cron id>" "$out"
contains "  ...and the none form"                                "WAKE none" "$out"
out=$(rs --master acme-MASTER --header "$T/header.txt" --note note.md); rc=$?
expect   "restart: refuses a relative note path"                 1 "$rc"
note '# Resume note' 'no wakes section'
out=$(rs --master acme-MASTER --header "$T/header.txt" --note "$T/note.md"); rc=$?
expect   "restart: refuses a note without a Scheduled wakes checklist" 1 "$rc"
contains "  ...and says to redo the PAUSE"                       "redo its PAUSE" "$out"
note "${NOTE_TWO[@]}"; printf 'TASK\nno role header\n' > "$T/bare.txt"
out=$(rs --master acme-MASTER --header "$T/bare.txt" --note "$T/note.md"); rc=$?
expect   "restart: refuses a header without the role block"      1 "$rc"
out=$(rs --master acme-lead --header "$T/header.txt" --note "$T/note.md"); rc=$?
expect   "restart: refuses a --master that is not <project>-MASTER" 1 "$rc"
out=$(rs --master acme-MASTER --header "$T/header.txt" --note "$T/note.md" --brief "$T/header.txt"); rc=$?
expect   "restart: refuses --brief (it builds its own)"          1 "$rc"

# --- run: the generated runner writes a ledger line that matches the real process ---------------------------
# Stand-ins for claude and osascript on PATH: no window opens, and "claude" is a short sleep under the same pid.
if [ -d /System/Applications/Utilities/Terminal.app ] || [ -d /Applications/Utilities/Terminal.app ]; then
  rm -rf "$H"; mkdir -p "$H/.claude/sessions" "$T/fakebin"
  printf '#!/bin/sh\nexec sleep 20\n' > "$T/fakebin/claude"; printf '#!/bin/sh\nexit 0\n' > "$T/fakebin/osascript"
  chmod +x "$T/fakebin/claude" "$T/fakebin/osascript"
  printf 'You are a worker session reporting to acme-MASTER.\nTASK\nx\n' > "$T/brief.txt"
  out=$(HOME="$H" PATH="$T/fakebin:$PATH" bash "$LS" run --repo "$REPO" --model m --effort high --name acme-r \
    --brief "$T/brief.txt" --terminal Terminal 2>&1)
  runner=$(printf '%s' "$out" | sed -n 's/.*runner \(.*run\.sh\)$/\1/p')
  PATH="$T/fakebin:$PATH" bash "$runner" >/dev/null 2>&1 & RP=$!
  sleep 1
  line=$(cat "$H/.claude/launch-session.launched" 2>/dev/null)
  expect "run: the runner records its own pid (exec keeps it)" "$RP" "$(printf '%s' "$line" | cut -f1)"
  expect "  ...with the start time ps reports for that pid"    "$(LC_ALL=C ps -o lstart= -p $RP | sed 's/^ *//; s/ *$//')" "$(printf '%s' "$line" | cut -f2)"
  expect "  ...and the session name and repo"                  "acme-r	$REPO" "$(printf '%s' "$line" | cut -f3-4)"
  printf '{"pid":%s,"sessionId":"s","cwd":"%s","startedAt":1,"name":"acme-r","status":"idle"}' "$RP" "$REPO" > "$H/.claude/sessions/$RP.json"
  contains "  ...so who marks it launched=yes"                 "pid=$RP" "$(HOME="$H" LC_ALL=en_GB.UTF-8 bash "$LS" who acme-r | grep 'launched=yes')"
  kill $RP 2>/dev/null; wait $RP 2>/dev/null
else
  echo "skip - run ledger test (no Terminal.app on this machine)"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
