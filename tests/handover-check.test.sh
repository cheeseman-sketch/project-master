#!/usr/bin/env bash
# Tests for hooks/handover-check (SessionStart compact|resume hook).
# Run: bash tests/handover-check.test.sh
# Builds fake transcripts in a temp dir; the clock is pinned with HANDOVER_CHECK_NOW.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
HOOK="$HERE/../hooks/handover-check"
T="$(mktemp -d "${TMPDIR:-/tmp}/pm-handover-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
# The hook and setter read ~/.claude/project-master.conf: never the real one.
export HOME="$T/home"; mkdir -p "$HOME"

pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; echo "       expected: [$2]"; echo "       got:      [$3]"; }
expect()   { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
contains() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "*$2*" "$3" ;; esac; }
json()     { if command -v jq >/dev/null; then if printf '%s' "$2" | jq -e .hookSpecificOutput.additionalContext >/dev/null 2>&1
             then ok "$1"; else bad "$1" "valid JSON" "$2"; fi; else ok "$1 (no jq: skipped)"; fi; }
lacks()    { case "$3" in *"$2"*) bad "$1" "no $2" "$3" ;; *) ok "$1" ;; esac; }

START='2026-10-21T10:01:30.142Z'
SAME_DAY_NOW=$(( $(date -j -u -f '%Y-%m-%dT%H:%M:%S' '2026-10-21T10:01:30' +%s 2>/dev/null \
  || date -u -d "$START" +%s) + 3600 ))
NINE_DAYS_NOW=$(( SAME_DAY_NOW + 9 * 86400 ))

line_first()    { printf '{"type":"user","message":{"role":"user","content":"hi"},"timestamp":"%s"}\n' "$START"; }
line_boundary() { printf '{"parentUuid":null,"type":"system","subtype":"compact_boundary","content":"Conversation compacted","timestamp":"2026-10-21T18:50:43.084Z"}\n'; }
line_after()    { printf '{"type":"user","message":{"role":"user","content":"more"},"timestamp":"2026-10-21T11:00:00.000Z"}\n'; }
line_master_cmd() { printf '%s\n' '{"type":"user","message":{"role":"user","content":"<command-message>project-master:master</command-message>\n<command-name>/project-master:master</command-name>\n<command-args>start</command-args>"},"timestamp":"2026-10-21T10:02:00.000Z"}'; }
line_master_skill() { printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"master","args":"acme start"}}]}}'; }
# A worker that grepped a MASTER transcript: the same text, JSON-escaped inside a tool result.
line_quoted_master() { printf '%s\n' '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"{\"role\":\"user\",\"content\":\"<command-message>project-master:master</command-message>\\n<command-name>/project-master:master</command-name>\" \"name\":\"Skill\",\"input\":{\"skill\":\"master\"}"}]}}'; }

# A launched worker: its brief is the first user message.
line_worker_brief() { printf '%s\n' '{"type":"user","message":{"role":"user","content":"You are a worker session reporting to acme-MASTER.\n- Send REPORT 1 (your plan)"},"timestamp":"2026-10-21T10:01:40.000Z"}'; }
# Another session's transcript grepped into tool output: the same text, JSON-escaped.
line_quoted_worker() { printf '%s\n' '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"{\"role\":\"user\",\"content\":\"You are a worker session reporting to acme-MASTER.\"}"}]}}'; }

# mk <name> <title or -> <lines...>: writes $T/<name>.jsonl and, unless title is "-", custom-title.json
mk() {
  local name="$1" title="$2"; shift 2
  local f="$T/$name.jsonl"; : > "$f"
  for gen in "$@"; do "$gen" >> "$f"; done
  if [ "$title" != "-" ]; then mkdir -p "$T/$name"; printf '{"customTitle":"%s"}' "$title" > "$T/$name/custom-title.json"; fi
  echo "$f"
}
run() { printf '{"session_id":"x","transcript_path":"%s","cwd":"%s","hook_event_name":"SessionStart","source":"%s"}' "$1" "${4:-$T/norepo}" "${2:-compact}" \
  | HANDOVER_CHECK_NOW="${3:-$SAME_DAY_NOW}" bash "$HOOK"; }
mkdir -p "$T/norepo"

# --- fires ----------------------------------------------------------------------------------------------
f=$(mk master2 acme-MASTER line_first line_boundary line_boundary)
out=$(run "$f")
contains "MASTER by title, 2 compactions: fires"            '"additionalContext":"MASTER handover check: compaction 2' "$out"
contains "  ...and says to tell the owner now"               'Tell the owner now and recommend a handover' "$out"
contains "  ...and names the start date"                     'since 2026-10-21' "$out"
json "  ...and prints valid JSON" "$out"

f=$(mk master11 acme-MASTER line_first line_boundary line_boundary line_boundary line_boundary line_boundary \
  line_boundary line_boundary line_boundary line_boundary line_boundary line_boundary)
contains "11 compactions over 9 days: counts and age"        'compaction 11, session running 9 days (since 2026-10-21)' "$(run "$f" compact "$NINE_DAYS_NOW")"

f=$(mk cmd2 - line_first line_master_cmd line_boundary line_boundary)
contains "no title, /project-master:master invoked: fires"   'compaction 2' "$(run "$f")"

f=$(mk skill2 - line_first line_master_skill line_boundary line_boundary)
contains "no title, Skill tool master invoked: fires"         'compaction 2' "$(run "$f")"

# The harness writes a compaction's boundary only AFTER the compact hook has run, so on source=compact the
# hook counts the compaction in progress too (unless its boundary is already at the end of the file).
f=$(mk inprogress acme-MASTER line_first line_boundary line_after line_after line_after line_after)
contains "compact, 1 earlier boundary not at tail: counts 2"  'compaction 2, session' "$(run "$f" compact)"
contains "resume, same file: counts 1 (no compaction running)" 'compaction 1, session' "$(run "$f" resume)"
f=$(mk firstcompact acme-MASTER line_first line_after line_after line_after line_after)
contains "first compact, no boundary written yet: counts 1"   'compaction 1, session' "$(run "$f" compact)"
f=$(mk nocompact acme-MASTER line_first line_after line_after line_after)
expect "resume, never compacted: silent"                      "" "$(run "$f" resume)"

f=$(mk oldday acme-MASTER line_first line_boundary)
contains "1 compaction but started an earlier day: due"       'Tell the owner now' "$(run "$f" compact "$NINE_DAYS_NOW")"

f=$(mk resumed acme-MASTER line_first line_boundary line_boundary)
contains "resume source is noted"                             '(Session resumed.)' "$(run "$f" resume)"

f=$(mk one acme-MASTER line_first line_boundary)
contains "1 compaction same day: soft reminder, not due"      'Not due yet' "$(run "$f")"

# --- workers: restart due ---------------------------------------------------------------------------------
TWO_DAYS_NOW=$(( SAME_DAY_NOW + 2 * 86400 ))
f=$(mk w2 acme-share line_first line_worker_brief line_boundary line_boundary)
out=$(run "$f")
contains "worker, 2 compactions: restart due"                 '"additionalContext":"Worker restart check: compaction 2' "$out"
contains "  ...tells it to put RESTART DUE in its REPORT to its MASTER" 'In your next REPORT to acme-MASTER, add this line: RESTART DUE: acme-share, compaction 2' "$out"
contains "  ...and not to relaunch itself"                    'do not pause or relaunch yourself' "$out"
lacks_out=$(printf '%s' "$out" | grep -c 'MASTER handover check' || true)
expect   "  ...and is not the MASTER handover text"           0 "$lacks_out"
json "  ...and prints valid JSON" "$out"

f=$(mk w1 acme-share line_first line_worker_brief line_boundary line_after)
expect   "worker, 1 compaction same day: silent"              "" "$(run "$f" resume)"
contains "worker, 1 compaction but 2 days old: due by age"    'running 2 days (since 2026-10-21)' "$(run "$f" resume "$TWO_DAYS_NOW")"
f=$(mk wnotitle - line_first line_worker_brief line_boundary line_boundary)
contains "worker without a title says this session"           'RESTART DUE: this session' "$(run "$f")"
f=$(mk wquoted acme-share line_first line_quoted_worker line_boundary line_boundary line_boundary)
expect   "session quoting a worker brief in tool output: silent" "" "$(run "$f")"

# The project's profile tunes it. Only numbers are read from it.
P="$T/proj"; mkdir -p "$P/.claude"
profile() { printf '%s\n' '# MASTER profile' "$@" > "$P/.claude/master.md"; }
f=$(mk wp acme-share line_first line_worker_brief line_boundary line_boundary)
profile '- **Worker restart after compactions:** 4   (default 2; 0 = off)'
expect   "profile: compactions 4, at 2: silent"               "" "$(run "$f" compact "$SAME_DAY_NOW" "$P")"
contains "profile: compactions 4, at 4: due, naming 4"        'restart after 4 compactions' "$(run "$(mk wp4 acme-share line_first line_worker_brief line_boundary line_boundary line_boundary line_boundary)" resume "$SAME_DAY_NOW" "$P")"
profile '- **Worker restart after compactions:** off' '- **Worker restart after days:** 0'
expect   "profile: both off: silent even after 9 days"         "" "$(run "$f" compact "$NINE_DAYS_NOW" "$P")"
profile '- **Worker restart after compactions:**    (default 2; 0 = off)' '- **Worker restart after days:**   (default 2)'
contains "profile: blank fields keep the defaults"            'Worker restart check: compaction 2' "$(run "$f" compact "$SAME_DAY_NOW" "$P")"
profile '- **Worker restart after days:** 5'
contains "profile: days 5 at 9 days, still due by compactions too" 'after 2 compactions or 5 days' "$(run "$f" compact "$NINE_DAYS_NOW" "$P")"
mkdir -p "$P/sub"; profile '- **Worker restart after compactions:** 0' '- **Worker restart after days:** 0'
git -C "$P" init -q 2>/dev/null
expect   "profile found from a subdirectory of the repo"      "" "$(run "$f" compact "$NINE_DAYS_NOW" "$P/sub")"

# The limits come from origin's default branch (last-known ref, no fetch), not a stale working copy.
GG() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
GG init --bare "$T/proj-remote.git"; GG -C "$P" checkout -b main; GG -C "$P" add .claude/master.md
GG -C "$P" commit -m profile; GG -C "$P" remote add origin "$T/proj-remote.git"; GG -C "$P" push origin main
GG -C "$P" fetch origin
profile '- **Worker restart after compactions:** 1'
expect   "profile on origin/main (both off) beats a different working copy" "" "$(run "$f" compact "$NINE_DAYS_NOW" "$P")"
GG -C "$P" commit -am 'limit 1'; GG -C "$P" push origin main
contains "  ...and once origin carries the new limit, it applies" 'restart after 1 compactions' "$(run "$f" compact "$SAME_DAY_NOW" "$P")"
rm -rf "$P/.git"

# --- silent ---------------------------------------------------------------------------------------------
f=$(mk worker acme-share-feature line_first line_boundary line_boundary line_boundary)
expect "non-MASTER title, 3 compactions: silent"              "" "$(run "$f")"

f=$(mk quoted acme-master-fix line_first line_quoted_master line_boundary line_boundary)
expect "worker quoting master lines in tool output: silent"   "" "$(run "$f")"

f=$(mk lower acme-master line_first line_boundary line_boundary)
expect "title ending lowercase -master is not MASTER: silent" "" "$(run "$f")"

f=$(mk fresh acme-MASTER line_first)
expect "MASTER resumed, no compaction, same day: silent"      "" "$(run "$f" resume)"

expect "missing transcript: silent"                           "" "$(run "$T/nope.jsonl")"
expect "garbage payload: silent"                              "" "$(printf 'not json' | bash "$HOOK")"
printf 'not json' | bash "$HOOK" >/dev/null; expect "garbage payload: exit 0" "0" "$?"
expect "empty payload: silent"                                "" "$(bash "$HOOK" < /dev/null)"

# --- MASTER: the handover limit is the owner's setting ----------------------------------------------------
CONF="$HOME/.claude/project-master.conf"
conf() { mkdir -p "$HOME/.claude"; printf '%s\n' "$@" > "$CONF"; }
# master_at <n> [now] [cwd]: a same-day MASTER with exactly n compactions (resume adds none in progress).
master_at() {
  local n="$1" i=0; local gens=(line_first)
  while [ "$i" -lt "$n" ]; do gens+=(line_boundary); i=$((i + 1)); done
  gens+=(line_after line_after line_after)
  run "$(mk "m$n" acme-MASTER "${gens[@]}")" resume "${2:-$SAME_DAY_NOW}" "${3:-$T/norepo}"
}

rm -f "$CONF"
contains "no conf: due at 2, naming 2"                        'hand over after 2 compactions' "$(master_at 2)"
contains "  ...and due"                                       'Tell the owner now' "$(master_at 2)"

conf 'handover_after_compactions=4'
contains "conf 4: at 2 not due"                               'Not due yet' "$(master_at 2)"
contains "  ...and names 4"                                   'hand over after 4 compactions' "$(master_at 2)"
contains "conf 4: at 3 not due"                               'Not due yet' "$(master_at 3)"
out="$(master_at 4)"
contains "conf 4: at 4 due"                                   'Tell the owner now' "$out"
contains "  ...and the due message names 4"                   'hand over after 4 compactions' "$out"
lacks    "  ...never a literal 2"                             'after 2 compactions' "$out"
contains "conf 4: a new day is still due"                     'Tell the owner now' "$(master_at 1 "$NINE_DAYS_NOW")"
conf '# my settings' 'other=1' '  handover_after_compactions = 3  '$'\r'
contains "conf with spaces, CRLF and other lines: reads 3"    'hand over after 3 compactions' "$(master_at 3)"
conf 'handover_after_compactions=1'
contains "conf 1: due at 1, singular"                         'hand over after 1 compaction or' "$(master_at 1)"

conf 'handover_after_compactions=off'
out="$(master_at 9)"
contains "conf off: 9 compactions same day is not due"        'Not due yet' "$out"
contains "  ...and says only the day rule applies"            'hand over at the end of each working day' "$out"
lacks    "  ...and names no compaction limit"                 'after 2 compactions' "$out"
contains "conf off: a day change is due"                      'Tell the owner now' "$(master_at 1 "$NINE_DAYS_NOW")"
conf 'handover_after_compactions=0'
contains "conf 0 means off, like the worker fields"           'Not due yet' "$(master_at 9)"

for badv in 'four' '' '-1' '4x' '4 # note' '99999999999999999999'; do
  conf "handover_after_compactions=$badv"
  out="$(master_at 2)"
  contains "malformed conf [$badv]: default 2, due"           'hand over after 2 compactions' "$out"
  contains "  ...and says the setting was unreadable"         'owner setting could not be read' "$out"
done
conf 'other=1'
out="$(master_at 2)"
contains "conf without the key: default 2"                    'hand over after 2 compactions' "$out"
lacks    "  ...with no unreadable note"                       'owner setting' "$out"
rm -f "$CONF"; mkdir -p "$CONF"
contains "conf is a directory: still speaks, default 2"       'hand over after 2 compactions' "$(master_at 2)"
rmdir "$CONF"

# The project profile may only LOWER it.
M="$T/mproj"; mkdir -p "$M/.claude"
mprofile() { printf '%s\n' '# MASTER profile' "$@" > "$M/.claude/master.md"; }
conf 'handover_after_compactions=4'
mprofile '- **MASTER handover after compactions:** 3   (may only lower the owner setting)'
contains "profile 3 under conf 4: at 2 not due"               'Not due yet' "$(master_at 2 "$SAME_DAY_NOW" "$M")"
out="$(master_at 3 "$SAME_DAY_NOW" "$M")"
contains "profile 3 under conf 4: due at 3"                   'Tell the owner now' "$out"
contains "  ...naming 3"                                      'hand over after 3 compactions' "$out"
lacks    "  ...with no ignored note"                          'ignored' "$out"
mprofile '- **MASTER handover after compactions:** 6'
contains "profile 6 under conf 4: at 3 not due"               'Not due yet' "$(master_at 3 "$SAME_DAY_NOW" "$M")"
out="$(master_at 4 "$SAME_DAY_NOW" "$M")"
contains "profile 6 under conf 4: due at 4"                   'hand over after 4 compactions' "$out"
contains "  ...and says 6 was ignored"                        "project profile's value 6 was ignored" "$out"
for loose in off 0 99999999999999999999; do
  mprofile "- **MASTER handover after compactions:** $loose"
  out="$(master_at 4 "$SAME_DAY_NOW" "$M")"
  contains "profile $loose cannot loosen conf 4: still due"   'Tell the owner now' "$out"
  contains "  ...and says it was ignored"                     'was ignored' "$out"
done
mprofile '- **MASTER handover after compactions:**    (default: the owner setting)'
out="$(master_at 4 "$SAME_DAY_NOW" "$M")"
contains "profile field blank: the owner's 4"                 'hand over after 4 compactions' "$out"
lacks    "  ...with no ignored note"                          'ignored' "$out"
conf 'handover_after_compactions=off'
mprofile '- **MASTER handover after compactions:** 5'
contains "profile 5 under conf off tightens: due at 5"        'hand over after 5 compactions' "$(master_at 5 "$SAME_DAY_NOW" "$M")"
mprofile '- **MASTER handover after compactions:** off'
lacks    "profile off under conf off: nothing to ignore"      'ignored' "$(master_at 5 "$SAME_DAY_NOW" "$M")"
mprofile '- **MASTER handover after compactions:** 5000'
out="$(master_at 5 "$SAME_DAY_NOW" "$M")"
contains "profile 5000 under conf off: still off"             'turned the compaction limit off' "$out"
contains "  ...and says an out-of-range number was ignored"   "value (an out-of-range number) was ignored" "$out"
conf 'handover_after_compactions=4'
mprofile "- **MASTER handover after compactions:** $(printf '%0200000d' 0 | tr 0 7)"
out="$(master_at 4 "$SAME_DAY_NOW" "$M")"
contains "a 200,000-digit profile value: ignored"             'an out-of-range number' "$out"
[ "${#out}" -lt 1000 ] && ok "  ...and not echoed into the session" || bad "  ...and not echoed into the session" "<1000 bytes" "${#out}"
mprofile "- **MASTER handover after compactions:** $(printf '%050d' 6)"
contains "leading zeros are not echoed either"                "value 6 was ignored" "$(master_at 4 "$SAME_DAY_NOW" "$M")"
# One byte that is not UTF-8 (an accented comment saved as Latin-1) must not drop a setting.
u8() { LC_ALL=en_US.UTF-8 "$@"; }
printf '# r\351glage\nhandover_after_compactions=4\n' > "$CONF"
contains "non-UTF-8 byte in the conf: still reads 4"          'hand over after 4 compactions' "$(u8 master_at 4)"
printf '# MASTER profile \227 notes\n- MASTER handover after compactions: 1\n' > "$M/.claude/master.md"
contains "non-UTF-8 byte in the profile: still tightens to 1" 'hand over after 1 compaction ' "$(u8 master_at 1 "$SAME_DAY_NOW" "$M")"
printf '\357\273\277handover_after_compactions=4\n' > "$CONF"
contains "a conf saved with a byte-order mark: reads 4"       'hand over after 4 compactions' "$(master_at 4)"
if [ "$(id -u)" -ne 0 ]; then
  conf 'handover_after_compactions=4'; chmod 000 "$CONF"
  out="$(master_at 2)"
  contains "unreadable conf: default 2"                       'hand over after 2 compactions' "$out"
  contains "  ...and says so"                                 'owner setting could not be read' "$out"
  chmod 644 "$CONF"
fi
conf 'handover_after_compactions=4'
cp "$HERE/../templates/master-profile.md" "$M/.claude/master.md"
out="$(master_at 4 "$SAME_DAY_NOW" "$M")"
contains "the shipped template, unfilled: the owner's 4"      'hand over after 4 compactions' "$out"
lacks    "  ...with no ignored note"                          'ignored' "$out"
rm -f "$CONF"
mprofile '- **MASTER handover after compactions:** 4'
out="$(master_at 2 "$SAME_DAY_NOW" "$M")"
contains "no conf, profile 4: still due at the default 2"     'hand over after 2 compactions' "$out"
contains "  ...and says 4 was ignored"                        "project profile's value 4 was ignored" "$out"
mprofile '- **Worker restart after compactions:** 1'
contains "the worker limit does not change MASTER's"          'hand over after 2 compactions' "$(master_at 2 "$SAME_DAY_NOW" "$M")"
conf 'handover_after_compactions=4'
json "owner setting: still valid JSON" "$(master_at 4 "$SAME_DAY_NOW" "$M")"
conf 'handover_after_compactions=9'
contains "the owner's MASTER setting does not change workers" 'restart after 2 compactions' "$(run "$(mk wconf acme-share line_first line_worker_brief line_boundary line_boundary)")"
rm -f "$CONF"

# --- the setter -------------------------------------------------------------------------------------------
SET="$HERE/../skills/master/bin/handover-config"
hc() { bash "$SET" "$@" 2>&1; }
rm -rf "$HOME/.claude"
contains "show with no conf: default 2"                       '2 compactions (default' "$(hc show)"
expect   "get with no conf"                                   "2" "$(hc get)"
[ ! -e "$HOME/.claude" ] && ok "show and get write nothing" || bad "show and get write nothing" "no dir" "created"
out="$(hc set 4)"; rc=$?
expect   "set 4: exit 0"                                      "0" "$rc"
expect   "set 4: prints the one saved line and no errors"     "saved handover_after_compactions=4 to $CONF" "$out"
expect   "  ...writes exactly that line"                      "handover_after_compactions=4" "$(cat "$CONF")"
expect   "  ...and nothing else under HOME"                   "./.claude/project-master.conf" "$(cd "$HOME" && find . -type f)"
contains "  ...show reports it"                               '4 compactions (from' "$(hc show)"
printf '%s\n' '# mine' 'other=1' 'handover_after_compactions=3' 'last=x y' > "$CONF"
hc set off >/dev/null
expect   "set off: other lines are kept"                      "$(printf '%s\n' '# mine' 'other=1' 'last=x y' 'handover_after_compactions=off')" "$(cat "$CONF")"
expect   "  ...get says off"                                  "off" "$(hc get)"
contains "  ...show says only the day rule"                   'end-of-day rule' "$(hc show)"
printf 'other=1' > "$CONF"; hc set 5 >/dev/null
expect   "a file with no final newline is not glued"          "$(printf 'other=1\nhandover_after_compactions=5')" "$(cat "$CONF")"
for badv in 0 -1 four 4.5 '' 1000 '4 5'; do
  hc set "$badv" >/dev/null; rc=$?
  expect "set [$badv] is refused"                             "2" "$rc"
done
expect   "  ...and the file is untouched"                     "$(printf 'other=1\nhandover_after_compactions=5')" "$(cat "$CONF")"
hc set >/dev/null; expect "set with no value: exit 2"         "2" "$?"
hc bogus >/dev/null; expect "unknown subcommand: exit 2"      "2" "$?"
printf 'handover_after_compactions=4\n' > "$CONF"
out="$( (trap '' XFSZ; ulimit -f 0; bash "$SET" set 7) 2>&1 )"; rc=$?
expect   "a failed write (disk full) exits non-zero"          "1" "$rc"
lacks    "  ...does not claim it saved"                       'saved' "$out"
expect   "  ...and leaves the old setting"                    "handover_after_compactions=4" "$(cat "$CONF")"
expect   "  ...with no leftover file"                         "./.claude/project-master.conf" "$(cd "$HOME" && find . -type f)"
# A write that dies halfway (a `cat` that writes some bytes, then fails) must not touch the real file.
mkdir -p "$T/shim"; printf '#!/bin/sh\nprintf half\nexit 1\n' > "$T/shim/cat"; chmod 755 "$T/shim/cat"
halfway() { PATH="$T/shim:$PATH" bash "$SET" set 7 2>&1; }
printf 'other=1\nhandover_after_compactions=4\n' > "$CONF"; before="$(cat "$CONF")"
out="$(halfway)"; rc=$?
expect   "a write that dies halfway exits non-zero"           "1" "$rc"
expect   "  ...and the old file is whole"                     "$before" "$(cat "$CONF")"
expect   "  ...with no leftover file"                         "./.claude/project-master.conf" "$(cd "$HOME" && find . -type f)"
printf '%s\n' "$before" > "$T/real.conf"; rm -f "$CONF"; ln -s "$T/real.conf" "$CONF"
halfway >/dev/null
expect   "  ...the same through a symlink"                    "$before" "$(cat "$T/real.conf")"
rm -f "$CONF"; ln -s ../../real2.conf "$CONF"; printf 'other=2\n' > "$T/real2.conf"; hc set 8 >/dev/null
expect   "a relative symlink is followed"                     "$(printf 'other=2\nhandover_after_compactions=8')" "$(cat "$T/real2.conf")"
rm -f "$CONF"; printf '# r\351glage\nhandover_after_compactions=4\n' > "$CONF"
contains "show with a non-UTF-8 byte: reads 4"                'after 4 compactions' "$(LC_ALL=en_US.UTF-8 hc show)"
LC_ALL=en_US.UTF-8 bash "$SET" set 9 >/dev/null 2>&1; expect "  ...and set works" "9" "$(hc get)"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$CONF"; contains "show on an unreadable file does not say nothing is set" 'could not be read' "$(hc show)"; chmod 644 "$CONF"
fi
printf 'handover_after_compactions=lots\n' > "$CONF"
contains "show with a bad value says 2 is used"               'could not be read' "$(hc show)"
printf 'other=1\n' > "$T/real.conf"; rm -f "$CONF"; ln -s "$T/real.conf" "$CONF"
hc set 6 >/dev/null
[ -L "$CONF" ] && ok "a symlinked conf stays a symlink" || bad "a symlinked conf stays a symlink" "link" "file"
expect   "  ...and its target is updated"                     "$(printf 'other=1\nhandover_after_compactions=6')" "$(cat "$T/real.conf")"
rm -rf "$HOME/.claude"

# --- plugin wiring ---------------------------------------------------------------------------------------
HJ="$HERE/../hooks/hooks.json"
if command -v jq >/dev/null; then
  expect "hooks.json wires SessionStart compact|resume" "compact|resume" "$(jq -r '.hooks.SessionStart[0].matcher' "$HJ")"
else
  contains "hooks.json wires SessionStart compact|resume" '"matcher": "compact|resume"' "$(cat "$HJ")"
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
