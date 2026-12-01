#!/usr/bin/env bash
# Tests for skills/master/bin/read-profile: the profile comes from the remote's default branch, never silently
# from a stale checkout. Run: bash tests/read-profile.test.sh
# Uses real git against local bare remotes in a temp dir; no network.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
RP="$HERE/../skills/master/bin/read-profile"
T="$(mktemp -d "${TMPDIR:-/tmp}/pm-profile-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT

pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; echo "       expected: [$2]"; echo "       got:      [$3]"; }
expect()   { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1" "$2" "$3"; fi; }
contains() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "*$2*" "$3" ;; esac; }
lacks()    { case "$3" in *"$2"*) bad "$1" "no $2" "$3" ;; *) ok "$1" ;; esac; }

G() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch="${GB:-main}" "$@" >/dev/null 2>&1; }
rp() { bash "$RP" "$@" 2>&1; }
sum() { printf '%s\n' "$1" | shasum -a 256 | cut -d' ' -f1; }
put() { mkdir -p "$1/.claude"; printf '%s\n' "$2" > "$1/.claude/master.md"; }

OLD='# MASTER profile: acme (old)'
NEW='# MASTER profile: acme (new)
- **Verify now:** the post-merge conflict sweep'

setup() { # a bare remote, a pusher clone A and a reader clone B; B is then left behind by two commits from A
  rm -rf "$T/r.git" "$T/a" "$T/b"
  G init --bare "$T/r.git"; G clone "$T/r.git" "$T/a"
  put "$T/a" "$OLD"; G -C "$T/a" add -A; G -C "$T/a" commit -m old; G -C "$T/a" push origin HEAD
  G clone "$T/r.git" "$T/b"
  put "$T/a" "$NEW"; G -C "$T/a" commit -am new; G -C "$T/a" commit --allow-empty -m later; G -C "$T/a" push origin HEAD
}

# --- remote ahead of the checkout: origin's profile, fetched now, with a note ---------------------------------
setup
out=$(rp --repo "$T/b"); rc=$?
expect   "remote ahead: exit 0"                                       0 "$rc"
contains "  ...reads origin/main, fetched now"                        "PROFILE: origin/main (fetched now)" "$out"
contains "  ...prints origin's text, not the checkout's"              "the post-merge conflict sweep" "$out"
lacks    "  ...and not the stale text"                                "(old)" "$out"
contains "  ...hashes exactly origin's file"                          "SHA256: $(sum "$NEW")" "$out"
contains "  ...says the checkout differs and is 2 commits behind"     "differs from origin/main's (your checkout is 2 commit(s) behind origin/main); using origin/main's profile" "$out"
expect   "  ...and left the working tree alone"                      "$OLD" "$(cat "$T/b/.claude/master.md")"

out=$(rp --repo "$T/b/.claude"); rc=$?
contains "from a subfolder: still origin/main"                       "PROFILE: origin/main (fetched now)" "$out"

out=$(rp --repo "$T/b" --hash-only)
expect   "--hash-only: header and notes only"                         3 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
lacks    "  ...no file text"                                          "--- .claude/master.md ---" "$out"

# --- up to date: no note ------------------------------------------------------------------------------------
G -C "$T/b" pull --ff-only
out=$(rp --repo "$T/b")
contains "up to date: origin/main"                                    "PROFILE: origin/main (fetched now)" "$out"
lacks    "  ...and no NOTE"                                           "NOTE:" "$out"

# --- same profile, checkout behind: a note about the gap only ------------------------------------------------
G -C "$T/a" commit --allow-empty -m unrelated; G -C "$T/a" push origin HEAD
contains "same profile but behind: says so"                          "your checkout is 1 commit(s) behind origin/main (its profile is the same)" "$(rp --repo "$T/b")"

# --- a detached checkout, as in the incident ------------------------------------------------------------------
setup; G -C "$T/b" checkout --detach HEAD
out=$(rp --repo "$T/b")
contains "detached + behind: still origin/main's profile"            "SHA256: $(sum "$NEW")" "$out"

# --- fetch fails: the last-known origin ref, said out loud ------------------------------------------------------
setup; G -C "$T/b" fetch origin; G -C "$T/b" remote set-url origin "$T/gone.git"
out=$(rp --repo "$T/b"); rc=$?
expect   "fetch fails: exit 0"                                        0 "$rc"
contains "  ...uses the last-known ref and says it was NOT fetched"  "NOT fetched now" "$out"
contains "  ...names the failure"                                     "NOTE: git fetch origin main failed" "$out"
contains "  ...and still reads that ref's (newer) profile"            "SHA256: $(sum "$NEW")" "$out"

setup; G -C "$T/b" remote set-url origin "$T/gone.git"
out=$(rp --repo "$T/b")
contains "fetch fails before the remote moved: says not fetched"     "NOT fetched now" "$out"
contains "  ...and reads the older ref it has"                       "SHA256: $(sum "$OLD")" "$out"

setup
contains "--no-fetch: never fetches, and says so"                     "NOTE: not fetched (--no-fetch)" "$(rp --repo "$T/b" --no-fetch)"
contains "  ...reading the last-known ref"                            "SHA256: $(sum "$OLD")" "$(rp --repo "$T/b" --no-fetch)"

# --- no remote: the local default branch ------------------------------------------------------------------------
rm -rf "$T/c"; G init "$T/c"; put "$T/c" "$OLD"; G -C "$T/c" add -A; G -C "$T/c" commit -m p
out=$(rp --repo "$T/c")
contains "no remote: local main"                                      "PROFILE: local main (no remote)" "$out"
lacks    "  ...with no NOTE when the tree matches"                    "NOTE:" "$out"
put "$T/c" "$NEW"
out=$(rp --repo "$T/c")
contains "no remote, edited working copy: says it differs"           "differs from local main's" "$out"
contains "  ...and uses the committed one"                           "SHA256: $(sum "$OLD")" "$out"

# --- no git at all: the working tree ------------------------------------------------------------------------------
rm -rf "$T/d"; mkdir -p "$T/d"; put "$T/d" "$OLD"
contains "no git: the working tree"                                   "PROFILE: working tree (not a git repo)" "$(rp --repo "$T/d")"

# --- not committed yet (a new profile being drafted) ----------------------------------------------------------
rm -rf "$T/r2.git" "$T/e"; G init --bare "$T/r2.git"; G clone "$T/r2.git" "$T/e"
G -C "$T/e" commit --allow-empty -m init; G -C "$T/e" push origin HEAD; put "$T/e" "$NEW"
out=$(rp --repo "$T/e"); rc=$?
expect   "not committed yet: exit 0"                                  0 "$rc"
contains "  ...reads the working tree"                                "PROFILE: working tree (not on origin/main)" "$out"
contains "  ...and says it is not committed"                         "is not committed on origin/main yet" "$out"

# --- no profile anywhere ---------------------------------------------------------------------------------------------
rm "$T/e/.claude/master.md"
out=$(rp --repo "$T/e"); rc=$?
expect   "no profile anywhere: exit 1"                                1 "$rc"
contains "  ...PROFILE: none"                                         "PROFILE: none" "$out"

# --- a default branch that is not main is found through origin/HEAD ---------------------------------------------
rm -rf "$T/r3.git" "$T/f" "$T/h"
GB=trunk G init --bare "$T/r3.git"; GB=trunk G clone "$T/r3.git" "$T/f"
put "$T/f" "$NEW"; G -C "$T/f" add -A; G -C "$T/f" commit -m p; G -C "$T/f" push origin HEAD:trunk
G clone "$T/r3.git" "$T/h"
contains "default branch trunk: found via origin/HEAD"               "PROFILE: origin/trunk (fetched now)" "$(rp --repo "$T/h")"
contains "--branch overrides it"                                      "no origin/main ref" "$(rp --repo "$T/h" --branch main)"

# --- origin/HEAD unset: origin's master beats a leftover local main (the hook's --no-fetch path) ----------------
rm -rf "$T/r4.git" "$T/k" "$T/k2"
GB=master G init --bare "$T/r4.git"; GB=master G clone "$T/r4.git" "$T/k2"
put "$T/k2" "$NEW"; G -C "$T/k2" add -A; G -C "$T/k2" commit -m p; G -C "$T/k2" push origin HEAD:master
G clone "$T/r4.git" "$T/k"; G -C "$T/k" remote set-head origin -d; G -C "$T/k" branch main
G -C "$T/k" checkout main; put "$T/k" "$OLD"; G -C "$T/k" commit -am stale
out=$(rp --repo "$T/k" --no-fetch)
contains "no origin/HEAD: origin/master, not the stale local main"  "PROFILE: origin/master" "$out"
contains "  ...with origin's text"                                   "SHA256: $(sum "$NEW")" "$out"

# --- default branch unknown: falls back to the working tree, saying why --------------------------------------
rm -rf "$T/m"; GB=trunk G init "$T/m"; G -C "$T/m" commit --allow-empty -m init; put "$T/m" "$OLD"
out=$(rp --repo "$T/m"); rc=$?
expect   "default branch unknown: exit 0"                             0 "$rc"
contains "  ...says it can't tell the default branch"                "can't tell the default branch" "$out"
contains "  ...and reads the working tree"                            "PROFILE: working tree" "$out"

# --- the hash is always the hash of the text printed -----------------------------------------------------------
setup; out=$(rp --repo "$T/b")
expect   "SHA256 matches the printed file exactly" \
  "$(printf '%s\n' "$out" | sed -n 's/^SHA256: //p')" \
  "$(printf '%s\n' "$out" | sed '1,/^--- \.claude\/master\.md ---$/d' | shasum -a 256 | cut -d' ' -f1)"

# --- bad usage ---------------------------------------------------------------------------------------------------------
rp --repo "$T/nowhere" >/dev/null; expect "a missing --repo exits 2" 2 "$?"
rp --repo "$T/b" --remote 'x;y' >/dev/null; expect "a bad --remote exits 2" 2 "$?"
rp --repo >/dev/null; expect "an option with no value exits 2 (not 1, which means no profile)" 2 "$?"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
