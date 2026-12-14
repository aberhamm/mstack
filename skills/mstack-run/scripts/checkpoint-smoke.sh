#!/usr/bin/env bash
# checkpoint-smoke.sh — fixture suite for checkpoint.sh prune (plan 068).
#
# Every case runs in a throwaway git repo under one mktemp root that is removed
# on exit, so the suite never touches the real .mstack/ directory.
#
# Usage: bash skills/mstack-run/scripts/checkpoint-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CP="$SCRIPT_DIR/checkpoint.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/checkpoint-smoke-XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT

PASSED=0
fail() { echo "[checkpoint-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[checkpoint-smoke] ok: $*"; }

# new_repo <dir>: a git repo with a checkpoint directory and an empty reviews
# directory.
new_repo() {
  mkdir -p "$1/.mstack/checkpoints" "$1/.mstack/reviews"
  git -C "$1" init -q
}

# expect_prune <dir> <label> <expected stdout>: prune exits 0 with exactly the
# expected output.
expect_prune() {
  local dir="$1" label="$2" want="$3" out rc=0
  out="$(cd "$dir" && bash "$CP" prune 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] || fail "$label: exit $rc, expected 0: $out"
  [ "$out" = "$want" ] || fail "$label: output '$out', expected '$want'"
  ok "$label"
}

# B: nothing old enough to delete is the normal path, not a failure.
R="$TMP/nothing-old"
new_repo "$R"
expect_prune "$R" "prune with an empty reviews directory exits 0" 'pruned 0 old checkpoints'

# A review older than 30 days is still pruned and reported.
R="$TMP/old-review"
new_repo "$R"
old="$R/.mstack/reviews/plan-001.json"
echo '{}' > "$old"
touch -d '40 days ago' "$old" 2>/dev/null \
  || touch -t "$(date -v-40d '+%Y%m%d%H%M')" "$old" \
  || fail "cannot backdate the review fixture"
expect_prune "$R" "prune deletes a review older than 30 days" \
  "$(printf '%s\n' 'pruned 0 old checkpoints' 'pruned 1 old reviews')"
[ ! -e "$old" ] || fail "old review was not deleted"
ok "old review file removed"

echo "[checkpoint-smoke] all $PASSED checks passed"
