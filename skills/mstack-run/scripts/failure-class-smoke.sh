#!/usr/bin/env bash
# Smoke test for the failure taxonomy helpers in lib.sh (plan 074):
# failure_class, retry_cap and save_plan_patch, plus the retry.max_attempts
# config key they read.
#
# failure_class decides whether mstack-run re-queues a failed plan, parks it as
# blocked, or fails it for good. Its one safety property is FAIL CLOSED: an
# unknown, misspelled or empty reason must be `permanent`, because a reason
# wrongly read as retryable loops a broken plan through the backlog.
#
# Every case runs in a throwaway git repo under mktemp.
#
# Usage: bash skills/mstack-run/scripts/failure-class-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_SH="$SCRIPT_DIR/config.sh"
# shellcheck source=skills/mstack-run/scripts/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

SUITE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/failure-class-smoke-XXXXXX")"
trap 'rm -rf -- "$SUITE_TMP"' EXIT
PASSED=0
fail() { echo "[failure-class-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[failure-class-smoke] ok: $*"; }

# new_repo: a fresh git repo under SUITE_TMP, echoed as Bash's physical path.
new_repo() {
  local t
  t="$(mktemp -d "$SUITE_TMP/repo-XXXXXX")" || fail "mktemp failed"
  git -C "$t" init -q || fail "git init failed in $t"
  git -C "$t" config user.email s@e.com
  git -C "$t" config user.name s
  git -C "$t" config core.autocrlf false
  git -C "$t" config commit.gpgsign false
  (cd "$t" && pwd -P)
}

# --- failure_class: every table row, composite reasons, fail closed ---------
expect_class() {
  local reason="$1" want="$2" got
  got="$(failure_class "$reason")"
  [ "$got" = "$want" ] || fail "failure_class '$reason' printed '$got', expected '$want'"
}
expect_class agent-error retryable
expect_class health-gate-unavailable environment
expect_class 'health-gate-unavailable (mypy: command not found)' environment
expect_class context-exhausted permanent
expect_class missing-verification-checks permanent
expect_class 'verification: [cmd] bash -n lib.sh' permanent
expect_class investigation-exhausted permanent
ok "failure_class maps every taxonomy token, matching on the first word of a composite reason"

expect_class bogus-reason permanent
expect_class agent-errors permanent
expect_class '' permanent
got="$(failure_class)"
[ "$got" = permanent ] || fail "failure_class with no argument printed '$got', expected 'permanent'"
ok "failure_class fails closed: unknown, near-miss and empty reasons are permanent"

# --- retry_cap and config.sh retry.max_attempts ------------------------------
R="$(new_repo)"
got="$(cd "$R" && retry_cap)"
[ "$got" = 3 ] || fail "retry_cap with no config printed '$got', expected 3"
got="$(cd "$R" && bash "$CONFIG_SH" get retry.max_attempts)"
[ "$got" = 3 ] || fail "config.sh get retry.max_attempts with no config printed '$got', expected 3"
ok "with no .mstack/config.json the cap defaults to 3"

mkdir -p "$R/.mstack"
expect_cap() {
  local json="$1" want="$2" got
  printf '%s\n' "$json" > "$R/.mstack/config.json"
  got="$(cd "$R" && retry_cap)"
  [ "$got" = "$want" ] || fail "retry_cap with config $json printed '$got', expected $want"
}
expect_cap '{"retry":{"max_attempts":5}}' 5
expect_cap '{"retry":{"max_attempts":"abc"}}' 3
expect_cap '{"retry":{"max_attempts":0}}' 3
ok "retry_cap reads a positive retry.max_attempts and falls back to 3 for non-numeric or 0"

rm -f "$R/.mstack/config.json"
for bad in 0 abc -1 2.5; do
  if (cd "$R" && bash "$CONFIG_SH" set retry.max_attempts "$bad") >/dev/null 2>&1; then
    fail "config.sh set retry.max_attempts $bad succeeded; only a positive integer is valid"
  fi
done
(cd "$R" && bash "$CONFIG_SH" set retry.max_attempts 4) >/dev/null \
  || fail "config.sh set retry.max_attempts 4 was rejected"
got="$(cd "$R" && retry_cap)"
[ "$got" = 4 ] || fail "after set retry.max_attempts 4, retry_cap printed '$got'"
ok "config.sh set retry.max_attempts accepts only a positive integer"

# --- save_plan_patch: modify, delete and create survive the rollback ---------
R="$(new_repo)"
printf 'original a\n' > "$R/a.txt"
printf 'doomed b\n' > "$R/b.txt"
git -C "$R" add a.txt b.txt
git -C "$R" commit -qm seed
printf 'changed a\n' > "$R/a.txt"
rm "$R/b.txt"
mkdir -p "$R/new dir"
printf 'created c\n' > "$R/new dir/c file.txt"
PATCH=".mstack/evidence/plan-001/env-blocked.patch"
(cd "$R" && save_plan_patch "$PATCH" a.txt b.txt "new dir/c file.txt") \
  || fail "save_plan_patch exited nonzero"
[ -s "$R/$PATCH" ] || fail "save_plan_patch wrote no patch at $PATCH"

# The standard Step C rollback recipe.
git -C "$R" checkout HEAD -- a.txt b.txt
rm -f "$R/new dir/c file.txt"
[ "$(cat "$R/a.txt")" = 'original a' ] || fail "rollback did not restore a.txt"

git -C "$R" apply "$PATCH" || fail "git apply could not restore the saved patch"
[ "$(cat "$R/a.txt")" = 'changed a' ] || fail "git apply did not restore the modification to a.txt"
[ ! -e "$R/b.txt" ] || fail "git apply did not restore the deletion of b.txt"
[ "$(cat "$R/new dir/c file.txt")" = 'created c' ] || fail "git apply did not restore the created file"
ok "save_plan_patch round trip: modified, deleted and created paths come back with git apply"

echo "[failure-class-smoke] all $PASSED checks passed"
