#!/usr/bin/env bash
# prune-smoke.sh — fixture suite for prune.sh (plan 102).
#
# Every case builds throwaway git repos under one mktemp root that is removed
# on exit. `lsof` and `tmux` are always stubbed through a PATH directory, and
# HOME, XDG_CONFIG_HOME and TMUX_TMPDIR point at fixture directories, so the
# suite never talks to a real tmux server and never reads the real installed
# skills or the user's git config.
#
# Case numbers follow the plan's Verification list. Unless a case says
# otherwise it runs with --budget-gb 0, and plans 6, 7 and 8 are done, tagged
# and integrated AFTER plan 5, so the default --keep-plans 3 protects 6-8 and
# not 5. Media fixtures are 2 MB so du -k rounding cannot hide them.
#
# Usage: bash skills/mstack-run/scripts/prune-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PRUNE="$SCRIPT_DIR/prune.sh"
REAL_GIT="$(command -v git)"

SUITE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/prune-smoke-XXXXXX")" \
  || { echo "[prune-smoke] FAIL: mktemp failed" >&2; exit 1; }
SUITE_TMP="$(cd "$SUITE_TMP" && pwd -P)"
cleanup() { rm -rf "$SUITE_TMP"; }
trap cleanup EXIT

PASSED=0
fail() { echo "[prune-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[prune-smoke] ok: $*"; }

[ -f "$PRUNE" ] || fail "prune.sh not found at $PRUNE"
command -v jq >/dev/null 2>&1 || fail "jq not found. NOTHING WAS VERIFIED."

# --- isolated environment ----------------------------------------------------

STUBS="$SUITE_TMP/stubs"
SHIM="$SUITE_TMP/gitshim"
mkdir -p "$STUBS" "$SHIM"

# lsof stub: prints $STUBS/lsof.out, $STUBS/lsof.err to stderr, and exits with
# $STUBS/lsof.rc (default 0).
cat > "$STUBS/lsof" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
[ -f "$d/lsof.out" ] && cat "$d/lsof.out"
[ -f "$d/lsof.err" ] && cat "$d/lsof.err" >&2
exit "$(cat "$d/lsof.rc" 2>/dev/null || echo 0)"
EOF
# tmux stub: a "socket" is a plain file. First line: `live` (a server answers
# and later lines are pane paths), `stale` (no server: the stale-socket
# message), `fail` (info fails with another error), `listfail` (info works,
# list-panes fails).
cat > "$STUBS/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = -S ] || exit 1
sock="$2"; shift 2
state="$(head -n 1 "$sock" 2>/dev/null)"
case "${1:-}" in
  info)
    case "$state" in
      live|listfail) exit 0 ;;
      stale) echo "no server running on $sock" >&2; exit 1 ;;
      *) echo "open terminal failed: not a terminal" >&2; exit 1 ;;
    esac ;;
  list-panes)
    [ "$state" = live ] || { echo "server exited unexpectedly" >&2; exit 1; }
    tail -n +2 "$sock" ;;
  *) exit 1 ;;
esac
EOF
# git shim: logs argv (tab-separated) and can fail `worktree remove`.
cat > "$SHIM/git" <<EOF
#!/usr/bin/env bash
printf '%s\t' "\$@" >> "$SUITE_TMP/git-argv.log"; printf '\n' >> "$SUITE_TMP/git-argv.log"
if [ -n "\${SMOKE_FAIL_REMOVE:-}" ]; then
  prev=""
  for a in "\$@"; do
    [ "\$prev" = worktree ] && [ "\$a" = remove ] && exit 1
    prev="\$a"
  done
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$STUBS/lsof" "$STUBS/tmux" "$SHIM/git"

FHOME="$SUITE_TMP/home"
FTMUX="$SUITE_TMP/tmuxdir"
mkdir -p "$FHOME" "$FTMUX"
export HOME="$FHOME" XDG_CONFIG_HOME="$FHOME/.config" TMUX_TMPDIR="$FTMUX" PATH="$STUBS:$PATH"
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=smoke GIT_AUTHOR_EMAIL=smoke@example.invalid
export GIT_COMMITTER_NAME=smoke GIT_COMMITTER_EMAIL=smoke@example.invalid
unset MSTACK_SKILL_DIR MSTACK_TRASH_DIR PRUNE_TEST_BEFORE_ACT PRUNE_TEST_BUDGET_BYTES TMUX TMUX_PANE
SOCKDIR="$FTMUX/tmux-$(id -u)"
NOW="$(date +%s)"

reset_stubs() {
  rm -f "$STUBS/lsof.out" "$STUBS/lsof.err" "$STUBS/lsof.rc"
  rm -rf "$SOCKDIR" "$FHOME"
  mkdir -p "$FHOME"
}
reset_stubs

# --- fixture helpers ---------------------------------------------------------

# stamp <days ago>: a touch -t timestamp.
stamp() { perl -MPOSIX -e 'print strftime("%Y%m%d%H%M.%S", localtime(time - $ARGV[0] * 86400))' "$1"; }

# age <path> <days>: back-date the path and everything under it, symlinks
# themselves (touch -h), never their targets.
age() {
  local t
  t="$(stamp "$2")"
  find "$1" -exec touch -h -t "$t" {} +
}

# mkfile <path> <kb>: a file of <kb> KiB of non-zero bytes.
mkfile() {
  mkdir -p "$(dirname "$1")"
  perl -e 'print "x" x ($ARGV[0] * 1024)' "$2" > "$1"
}

kb() { du -k "$1" | awk '{print $1; exit}'; }
bytes() {
  local k
  k="$(du -sk "$1" 2>/dev/null | awk '{print $1; exit}')"
  echo $(( ${k:-0} * 1024 ))
}

# new_repo: an initialized repo on main; prints its physical path.
new_repo() {
  local r
  r="$(mktemp -d "$SUITE_TMP/repo-XXXXXX")"
  r="$(cd "$r" && pwd -P)"
  git -C "$r" init -q -b main
  printf '.mstack/\n.worktrees/\nnode_modules/\n' > "$r/.gitignore"
  mkdir -p "$r/docs/plans/archive"
  git -C "$r" add .gitignore
  git -C "$r" commit -q -m init
  printf '%s\n' "$r"
}

# add_plan <repo> <id-as-written> <status> [archive]
add_plan() {
  local dir="$1/docs/plans"
  [ "${4:-}" = archive ] && dir="$dir/archive"
  printf -- '---\nid: %s\ntitle: Plan %s\nstatus: %s\n---\n\nbody\n' "$2" "$2" "$3" > "$dir/$2-plan.md"
  git -C "$1" add -- "$dir/$2-plan.md"
  git -C "$1" commit -q -m "plan $2 $3"
}

# tag_at <repo> <tag> <days ago>: annotated tag with that tagger date.
tag_at() {
  GIT_COMMITTER_DATE="$((NOW - $3 * 86400)) +0000" git -C "$1" tag -a "$2" -m "done"
}

# done_plan <repo> <id-as-written> <tag-id> <tag days ago>
done_plan() {
  add_plan "$1" "$2" "done" archive
  tag_at "$1" "mstack/plan-$3-done" "$4"
}

# base_repo: plans 5 (oldest), 6, 7, 8 done, tagged and integrated.
base_repo() {
  local r
  r="$(new_repo)"
  done_plan "$r" 005 005 100
  done_plan "$r" 006 006 90
  done_plan "$r" 007 007 80
  done_plan "$r" 008 008 70
  printf '%s\n' "$r"
}

# media_entry <dir> <days>: a run-state directory holding one 2 MB media file.
media_entry() {
  mkfile "$1/blob.bin" 2048
  age "$1" "$2"
}

# run_prune <repo> [args...]: output into $OUT, exit code into $RC.
# age_worktrees <repo>: back-date every worktree under .worktrees/ (its
# directory and HEAD, index, logs/HEAD in its private git dir) past the
# worktree recency guard, so cases about other rules see an old worktree.
# SMOKE_FRESH_WT=1 skips it (the recency case).
WT_OLD_STAMP="$(stamp 30)"  # one fixed time, so repeated aging is idempotent
age_worktrees() {
  local t w gd f
  [ "${SMOKE_FRESH_WT:-0}" = 1 ] && return 0
  t="$WT_OLD_STAMP"
  for w in "$1"/.worktrees/*; do
    [ -d "$w" ] || continue
    touch -t "$t" "$w"
    gd="$(git -C "$w" rev-parse --absolute-git-dir 2>/dev/null)" || continue
    for f in "$gd/HEAD" "$gd/index" "$gd/logs/HEAD"; do
      if [ -e "$f" ]; then touch -t "$t" "$f"; fi
    done
  done
  return 0
}

run_prune() {
  local repo="$1"; shift
  age_worktrees "$repo"
  set +e
  OUT="$(cd "$repo" && bash "$PRUNE" "$@" 2>"$SUITE_TMP/stderr")"
  RC=$?
  set -e
}
rp() { local repo="$1"; shift; run_prune "$repo" --budget-gb 0 "$@"; }

# run_apply <repo> [args...]: --apply with the git argv shim on PATH.
run_apply() {
  local repo="$1"; shift
  age_worktrees "$repo"
  set +e
  OUT="$(cd "$repo" && PATH="$SHIM:$PATH" bash "$PRUNE" --apply "$@" 2>"$SUITE_TMP/stderr")"
  RC=$?
  set -e
}

expect_line() {  # <label> <exact line>
  grep -qxF -- "$2" <<< "$OUT" \
    || fail "$1: missing line [$2] in:"$'\n'"$OUT"$'\n'"stderr: $(cat "$SUITE_TMP/stderr")"
}
expect_no() {  # <label> <fixed substring>
  if grep -qF -- "$2" <<< "$OUT"; then fail "$1: unexpected [$2] in:"$'\n'"$OUT"; fi
}
expect_rc() {
  [ "$RC" = "$2" ] || fail "$1: expected exit $2, got $RC: $OUT"$'\n'"stderr: $(cat "$SUITE_TMP/stderr")"
}

# line <action> <class> <bytes> <path> <reason>
line() { printf '%s\t%s\t%s\t%s\t%s' "$@"; }
# keep_rs / keep_wt <path> <reason>: a keep line with the whole entry's bytes.
keep_rs() { line keep run-state "$(bytes "$1")" "$1" "$2"; }
keep_wt() { line keep worktree "$(bytes "$1")" "$1" "$2"; }
prune_wt() { line prune worktree "$(bytes "$1")" "$1" eligible; }
# prune_rs <path> <reason> <media file>...: a prune line with the media bytes.
prune_rs() {
  local p="$1" r="$2" k=0 f
  shift 2
  for f in "$@"; do k=$((k + $(kb "$f"))); done
  line prune run-state "$((k * 1024))" "$p" "$r"
}

# listing <dir>: every path with type, size, mtime (never atime) and content
# hash (link target for a symlink).
listing() {
  # shellcheck disable=SC2016 # perl code, not shell
  (cd "$1" && find . -print0 | sort -z | xargs -0 perl -MDigest::MD5 -e '
    for (@ARGV) {
      my @s = lstat($_); my $t = -l _ ? "l" : -d _ ? "d" : "f"; my $h = "-";
      if ($t eq "l") { $h = readlink($_) }
      elsif ($t eq "f" && open(my $fh, "<", $_)) { binmode $fh; $h = Digest::MD5->new->addfile($fh)->hexdigest }
      printf "%s\t%s\t%s\t%s\t%s\n", $_, $t, ($t eq "d" ? "-" : $s[7]), $s[9], $h;
    }')
}
md5() { perl -MDigest::MD5 -e 'open(my $f, "<", $ARGV[0]) or die; binmode $f; print Digest::MD5->new->addfile($f)->hexdigest' "$1"; }

json_field() {  # <path> <key>: the key's value on that path's --json line
  jq -r --arg p "$1" --arg k "$2" 'select(.path == $p) | .[$k]' <<< "$OUT"
}

# add_wt <repo> <name> [base]: a detached worktree under .worktrees/.
add_wt() {
  git -C "$1" worktree add -q --detach "$1/.worktrees/$2" "${3:-main}" 2>/dev/null
  printf '%s\n' "$1/.worktrees/$2"
}

# no_option_after_remove: every logged `worktree remove` call names exactly one
# argument after `remove`, and it is not an option.
no_option_after_remove() {
  local l rest seen=0
  while IFS= read -r l; do
    case "$l" in
      *worktree$'\t'remove$'\t'*)
        seen=1
        rest="${l#*worktree$'\t'remove$'\t'}"
        rest="${rest%$'\t'}"
        case "$rest" in -*|*$'\t'*) fail "$1: worktree remove carried an option or extra argument: [$l]" ;; esac
        ;;
    esac
  done < "$SUITE_TMP/git-argv.log"
  [ "$seen" = 1 ] || fail "$1: the git shim saw no worktree remove"
}

# --- run-state cases ---------------------------------------------------------

# Fixture A: plan 5 with three old media entries, one text-only entry and the
# .mstack/ files that are never scanned.
R="$(base_repo)"
E="$R/.mstack/evidence/plan-005"
C="$R/.mstack/completed-worktree-state/005"
RT="$R/.mstack/evidence/plan-005-retry"
TX="$R/.mstack/evidence/plan-005-text"
mkfile "$E/summary.md" 1
mkfile "$E/notes.txt" 2
mkfile "$E/result.json" 2
mkfile "$E/video.mp4" 2048
mkfile "$E/big.log" 2048
mkfile "$C/cache.bin" 2048
mkfile "$RT/shot.png" 2048
mkfile "$TX/summary.md" 1
mkfile "$TX/result.json" 2
age "$E" 30; age "$C" 30; age "$RT" 21; age "$TX" 30
mkdir -p "$R/.mstack/reviews" "$R/.mstack/handoffs"
echo r > "$R/.mstack/reviews/plan-005.json"
echo '{}' > "$R/.mstack/config.json"
echo '{}' > "$R/.mstack/execution-manifest.json"
echo '{}' > "$R/.mstack/recovery-012-x.json"

# Case 1: report-only changes nothing.
before="$(listing "$R")"
rp "$R"
expect_rc "case1" 0
rp "$R" --json --large-mb 1
expect_rc "case1 json" 0
rp "$R" --write-approval "$SUITE_TMP/approval-case1"
after="$(listing "$R")"
[ "$before" = "$after" ] || fail "case1: report-only run changed the fixture"$'\n'"$(diff <(echo "$before") <(echo "$after"))"
ok "case 1: report-only changes nothing (type, size, mtime, content listing identical)"

# Case 2: text stays, media is what the line counts.
rp "$R"
expect_line "case2" "$(prune_rs "$E" eligible "$E/video.mp4" "$E/big.log")"
expect_line "case2" "$(prune_rs "$C" eligible "$C/cache.bin")"
expect_line "case2" "$(prune_rs "$RT" eligible "$RT/shot.png")"
expect_no "case2" "newest-for-plan"
expect_no "case2" "canonical-evidence"
rp "$R" --json
want=$(( ($(kb "$E/summary.md") + $(kb "$E/notes.txt") + $(kb "$E/result.json")) * 1024 ))
[ "$(json_field "$E" text_bytes)" = "$want" ] || fail "case2: text_bytes $(json_field "$E" text_bytes) != $want"
ok "case 2: old plan-5 entries prune eligible; bytes are media only; text_bytes is the text"

# Case 3: text-only entry.
rp "$R"
expect_line "case3" "$(keep_rs "$TX" text-only)"
ok "case 3: an entry holding only summary.md and small JSON is keep text-only"

# Case 10: unscanned .mstack/ entries never appear.
for n in reviews handoffs config.json execution-manifest.json recovery-012-x.json; do
  expect_no "case10" "/.mstack/$n"
done
ok "case 10: reviews/, handoffs/, config, manifest and a top-level recovery file never listed"

# Case 13: footer shape and sums.
[ "$(grep -c '^total' <<< "$OUT")" = 4 ] || fail "case13: expected 4 total lines: $OUT"
tail2="$(tail -n 2 <<< "$OUT")"
[ "$(sed -n 1p <<< "$tail2" | cut -f1)" = text ] || fail "case13: text line not after the totals: $OUT"
[ "$(sed -n 2p <<< "$tail2" | cut -f1)" = budget ] || fail "case13: budget line not last: $OUT"
[ "$(grep -c '^text' <<< "$OUT")" = 1 ] && [ "$(grep -c '^budget' <<< "$OUT")" = 1 ] || fail "case13: one text and one budget line"
for act in prune keep; do
  for cls in run-state worktree; do
    sums="$(awk -F '\t' -v a="$act" -v c="$cls" '$1 == a && $2 == c { n++; b += $3 } END { printf "%d\t%d", n, b }' <<< "$OUT")"
    expect_line "case13" "$(printf 'total\t%s\t%s\t%s' "$act" "$cls" "$sums")"
  done
done
tk=$(( $(kb "$E/summary.md") + $(kb "$E/notes.txt") + $(kb "$E/result.json") ))
expect_line "case13" "$(printf 'text\tkept\t3\t%s' "$((tk * 1024))")"
grep -qE "^budget"$'\t'"0"$'\t'"[0-9]+"$'\t'"[0-9]+"$'\t'"off$" <<< "$OUT" || fail "case13: budget line not off: $OUT"
ok "case 13: four total lines summing their entries, then one text and one budget line"

# Case 22: --json.
rp "$R" --json
n=0
while IFS= read -r l; do
  [ -n "$l" ] || continue
  jq -e -c 'has("repo") and has("class") and has("path") and has("bytes") and has("action") and has("reason") and has("large") and has("text_bytes")' <<< "$l" >/dev/null \
    || fail "case22: bad json line: $l"
  n=$((n + 1))
done <<< "$OUT"
[ "$n" = 4 ] || fail "case22: expected 4 json lines, got $n: $OUT"
expect_no "case22" "total"
ok "case 22: --json lines parse with all eight keys and no footer"

# Case 4: text/media boundaries; a symlink is never media.
R="$(base_repo)"
M="$R/.mstack/evidence/plan-005-mix"
mkfile "$M/summary.md" 2048
mkfile "$M/trace.json" 2048
mkfile "$M/REPORT.MD" 2
mkfile "$SUITE_TMP/outside4/big.bin" 2048
ln -s "$SUITE_TMP/outside4/big.bin" "$M/link"
age "$M" 30
rp "$R"
expect_line "case4" "$(prune_rs "$M" eligible "$M/trace.json")"
rp "$R" --json
want=$(( ($(kb "$M/summary.md") + $(kb "$M/REPORT.MD") + $(kb "$M/link")) * 1024 ))
[ "$(json_field "$M" text_bytes)" = "$want" ] || fail "case4: text_bytes $(json_field "$M" text_bytes) != $want"
mkdir -p "$SUITE_TMP/trash4"
MSTACK_TRASH_DIR="$SUITE_TMP/trash4" run_apply "$R" --budget-gb 0
expect_rc "case4 apply" 0
[ ! -e "$M/trace.json" ] || fail "case4: trace.json not moved: $OUT"
[ -f "$M/summary.md" ] && [ -f "$M/REPORT.MD" ] && [ -L "$M/link" ] || fail "case4: text or symlink moved: $OUT"
[ -f "$SUITE_TMP/outside4/big.bin" ] || fail "case4: symlink target touched"
ok "case 4: 2 MB summary.md is text, 2 MB trace.json is media, REPORT.MD is text, symlink stays"

# Cases 5-9 share one repo.
R="$(base_repo)"
# Case 5: done only in the working tree.
add_plan "$R" 010 in-progress
tag_at "$R" mstack/plan-010-done 60
sed -i.bak 's/status: in-progress/status: done/' "$R/docs/plans/010-plan.md"
rm -f "$R/docs/plans/010-plan.md.bak"
P10="$R/.mstack/evidence/plan-010"; media_entry "$P10" 30
# Case 6: done plan whose tag is on an unmerged branch.
add_plan "$R" 011 "done" archive
git -C "$R" checkout -q -b side
echo x > "$R/side.txt"; git -C "$R" add side.txt; git -C "$R" commit -q -m side
tag_at "$R" mstack/plan-011-done 60
git -C "$R" checkout -q main
P11="$R/.mstack/evidence/plan-011"; media_entry "$P11" 30
# Case 7: padded and unpadded names group with either tag form.
done_plan "$R" 24 24 95
P5U="$R/.mstack/evidence/plan-5-old"; media_entry "$P5U" 30
P24="$R/.mstack/completed-worktree-state/024"; media_entry "$P24" 30
# Case 8: recent.
P5R="$R/.mstack/evidence/plan-005-recent"; media_entry "$P5R" 3
# Case 9: no plan id.
NG="$R/.mstack/evidence/native-glass-run-20261027"; media_entry "$NG" 30
EX="$R/.mstack/execution-20261116"; media_entry "$EX" 30
CL="$R/.mstack/retained-worktree-evidence/cleanup-20261021-diagnosis-01a155e5"; media_entry "$CL" 30
TF="$R/.mstack/retained-worktree-evidence/actual51-full-plan-repass.json"
mkfile "$TF" 2; age "$TF" 30
rp "$R"
expect_line "case5" "$(keep_rs "$P10" plan-not-done)"
ok "case 5: status is read from the integration ref, not the working tree"
expect_line "case6" "$(keep_rs "$P11" not-integrated)"
ok "case 6: a tag on an unmerged branch is not-integrated"
expect_line "case7" "$(prune_rs "$P5U" eligible "$P5U/blob.bin")"
expect_line "case7" "$(prune_rs "$P24" eligible "$P24/blob.bin")"
ok "case 7: plan-5 groups with mstack/plan-005-done and 024 with mstack/plan-24-done"
expect_line "case8" "$(keep_rs "$P5R" recent)"
rp "$R" --days 1
expect_line "case8" "$(prune_rs "$P5R" eligible "$P5R/blob.bin")"
ok "case 8: a 3-day-old entry is recent; --days 1 makes it eligible"
rp "$R"
expect_line "case9" "$(keep_rs "$NG" no-plan-id)"
expect_line "case9" "$(keep_rs "$EX" no-plan-id)"
expect_line "case9" "$(keep_rs "$CL" no-plan-id)"
expect_line "case9" "$(keep_rs "$TF" no-plan-id)"
ok "case 9: unparseable names and a file entry are keep no-plan-id"

# Case 11: --keep-plans ranks by tag date, not plan id.
R="$(base_repo)"
done_plan "$R" 009 009 105
for id in 005 006 007 008 009; do media_entry "$R/.mstack/evidence/plan-$id" 30; done
K() { printf '%s\n' "$R/.mstack/evidence/plan-$1"; }
rp "$R"
for id in 006 007 008; do expect_line "case11" "$(keep_rs "$(K $id)" keep-plans)"; done
expect_line "case11" "$(prune_rs "$(K 009)" eligible "$(K 009)/blob.bin")"
expect_line "case11" "$(prune_rs "$(K 005)" eligible "$(K 005)/blob.bin")"
rp "$R" --keep-plans 2
expect_line "case11 keep 2" "$(prune_rs "$(K 006)" eligible "$(K 006)/blob.bin")"
expect_line "case11 keep 2" "$(keep_rs "$(K 007)" keep-plans)"
expect_line "case11 keep 2" "$(keep_rs "$(K 008)" keep-plans)"
rp "$R" --keep-plans 0
for id in 006 007 008; do expect_line "case11 keep 0" "$(prune_rs "$(K $id)" eligible "$(K $id)/blob.bin")"; done
ok "case 11: newest 3 completions protected; --keep-plans 2 and 0 release them; plan 9 tagged first is not"

# Case 12: budget walk.
budget_fixture() {
  R="$(base_repo)"
  done_plan "$R" 004 004 110
  add_plan "$R" 013 in-progress
  B4="$R/.mstack/evidence/plan-004"; media_entry "$B4" 3
  B5="$R/.mstack/evidence/plan-005"; media_entry "$B5" 3
  B6="$R/.mstack/evidence/plan-006"; media_entry "$B6" 30
  BT="$R/.mstack/evidence/plan-004-text"; mkfile "$BT/summary.md" 1; age "$BT" 30
  B13="$R/.mstack/evidence/plan-013"; media_entry "$B13" 30
  BN="$R/.mstack/evidence/scratch-run"; media_entry "$BN" 30
  TOTAL="$(bytes "$R/.mstack")"
}
budget_unchanged() {
  expect_line "$1" "$(keep_rs "$B6" keep-plans)"
  expect_line "$1" "$(keep_rs "$BT" text-only)"
  expect_line "$1" "$(keep_rs "$B13" plan-not-done)"
  expect_line "$1" "$(keep_rs "$BN" no-plan-id)"
}
budget_fixture
m4=$(( $(kb "$B4/blob.bin") * 1024 )) m5=$(( $(kb "$B5/blob.bin") * 1024 ))
PRUNE_TEST_BUDGET_BYTES=$((TOTAL - 1048576)) run_prune "$R"
expect_line "case12 one" "$(prune_rs "$B4" over-budget "$B4/blob.bin")"
expect_line "case12 one" "$(keep_rs "$B5" recent)"
expect_line "case12 one" "$(printf 'budget\t%s\t%s\t%s\tunder' "$((TOTAL - 1048576))" "$TOTAL" "$((TOTAL - m4))")"
budget_unchanged "case12 one"
PRUNE_TEST_BUDGET_BYTES=1 run_prune "$R"
expect_line "case12 all" "$(prune_rs "$B4" over-budget "$B4/blob.bin")"
expect_line "case12 all" "$(prune_rs "$B5" over-budget "$B5/blob.bin")"
expect_line "case12 all" "$(printf 'budget\t1\t%s\t%s\tover' "$TOTAL" "$((TOTAL - m4 - m5))")"
budget_unchanged "case12 all"
run_prune "$R" --budget-gb 0
expect_line "case12 off" "$(keep_rs "$B4" recent)"
expect_line "case12 off" "$(keep_rs "$B5" recent)"
expect_line "case12 off" "$(printf 'budget\t0\t%s\t%s\toff' "$TOTAL" "$TOTAL")"
budget_unchanged "case12 off"
# Approved over-budget selection survives the act-time re-check.
budget_fixture
mkdir -p "$SUITE_TMP/trash12a"
PRUNE_TEST_BUDGET_BYTES=1 run_prune "$R" --write-approval "$SUITE_TMP/approval12a"
[ "$(wc -l < "$SUITE_TMP/approval12a" | tr -d ' ')" = 2 ] || fail "case12: approval should list 2 entries: $(cat "$SUITE_TMP/approval12a")"
PRUNE_TEST_BUDGET_BYTES=1 MSTACK_TRASH_DIR="$SUITE_TMP/trash12a" run_apply "$R" --paths-from "$SUITE_TMP/approval12a"
expect_rc "case12 apply" 0
[ ! -e "$B4/blob.bin" ] && [ ! -e "$B5/blob.bin" ] || fail "case12: over-budget media not moved: $OUT"
[ "$(find "$SUITE_TMP/trash12a" -type f -name blob.bin | wc -l | tr -d ' ')" = 2 ] || fail "case12: trash does not hold both files"
expect_no "case12 apply" "changed-since-report"
# Budget raised before --apply: the fresh scan no longer selects them.
budget_fixture
mkdir -p "$SUITE_TMP/trash12b"
PRUNE_TEST_BUDGET_BYTES=1 run_prune "$R" --write-approval "$SUITE_TMP/approval12b"
b4="$(listing "$B4")" b5="$(listing "$B5")"
PRUNE_TEST_BUDGET_BYTES="$TOTAL" MSTACK_TRASH_DIR="$SUITE_TMP/trash12b" run_apply "$R" --paths-from "$SUITE_TMP/approval12b"
expect_line "case12 raised" "$(printf 'skip\trun-state\t%s\tchanged-since-report' "$B4")"
expect_line "case12 raised" "$(printf 'skip\trun-state\t%s\tchanged-since-report' "$B5")"
[ "$b4" = "$(listing "$B4")" ] && [ "$b5" = "$(listing "$B5")" ] || fail "case12: raised-budget apply moved something"
[ -z "$(find "$SUITE_TMP/trash12b" -mindepth 1)" ] || fail "case12: raised-budget apply wrote to the trash"
ok "case 12: budget walk oldest plan first, protected entries untouched, approval honoured at act time"

# Case 18: no resolvable ref.
R="$(mktemp -d "$SUITE_TMP/noref-XXXXXX")"
git -C "$R" init -q -b trunk
git -C "$R" commit -q --allow-empty -m init
media_entry "$R/.mstack/evidence/plan-001-x" 30
rp "$R"
expect_rc "case18" 41
[ -z "$OUT" ] || fail "case18: expected no entry lines, got: $OUT"
rp "$R" --ref nosuchref
expect_rc "case18 --ref" 41
ok "case 18: no resolvable ref exits 41 with no entry lines"

# Case 23: large flag.
R="$(base_repo)"
LP="$R/.mstack/evidence/plan-005"; media_entry "$LP" 30
LK="$R/.mstack/evidence/plan-005-new"; media_entry "$LK" 3
rp "$R"
footer_before="$(grep -E '^(total|text|budget)' <<< "$OUT")"
expect_no "case23 default" "large"$'\t'
rp "$R" --large-mb 1
pl="$(prune_rs "$LP" eligible "$LP/blob.bin")"
kl="$(keep_rs "$LK" recent)"
expect_line "case23" "$pl"
expect_line "case23" "$kl"
[ "$(grep -A1 -xF -- "$pl" <<< "$OUT" | tail -n 1)" = "$(printf 'large\trun-state\t%s\t%s\tover-1MB' "$(bytes "$LP")" "$LP")" ] \
  || fail "case23: no large line after the prune entry: $OUT"
[ "$(grep -A1 -xF -- "$kl" <<< "$OUT" | tail -n 1)" = "$(printf 'large\trun-state\t%s\t%s\tover-1MB' "$(bytes "$LK")" "$LK")" ] \
  || fail "case23: no large line after the keep entry: $OUT"
[ "$(grep -E '^(total|text|budget)' <<< "$OUT")" = "$footer_before" ] || fail "case23: footer changed"
rp "$R" --large-mb 1 --json
[ "$(json_field "$LK" large)" = true ] || fail "case23: json large not true"
rp "$R" --large-mb 0
expect_no "case23" "large"$'\t'
ok "case 23: large lines follow their entries, actions and footer unchanged, 0 disables"

# --- worktree cases ----------------------------------------------------------

# Case 14: clean, integrated worktree with only node_modules ignored.
R="$(new_repo)"
W="$(add_wt "$R" clean)"
mkfile "$W/node_modules/pkg/i.js" 1
W2="$(add_wt "$R" evid)"
mkfile "$W2/.mstack/evidence/x/f" 1
W3="$(add_wt "$R" "a b")"
W4="$(add_wt "$R" evid-regen)"
mkfile "$W4/.mstack/evidence/plan-9/test-results/run.webm" 1
W5="$(add_wt "$R" nested)"
git init -q "$W5/node_modules/clone"
git -C "$W5/node_modules/clone" -c user.name=t -c user.email=t@t commit -q --allow-empty -m only-here
rp "$R"
expect_line "case14" "$(prune_wt "$W")"
expect_line "case14" "$(keep_wt "$W2" ignored-content:.mstack/)"
expect_line "case14" "$(prune_wt "$W3")"
expect_line "case14" "$(keep_wt "$W4" ignored-content:.mstack/)"
expect_line "case14" "$(keep_wt "$W5" ignored-content:node_modules/)"
ok "case 14: node_modules-only worktree eligible (a path with a space too); ignored .mstack/ (even under a regenerable name) and a nested repo keep it"

# Case 24: worktree recency guard (Matthew, 2026-12-13). A clean, integrated
# worktree created or changed within --days is `keep recent` (an agent may be
# working in it by absolute path); one back-dated with touch -t is eligible.
R="$(new_repo)"
WF="$(add_wt "$R" fresh)"
WO="$(add_wt "$R" old)"
OLD="$(stamp 30)"
touch -t "$OLD" "$WO"
GO="$(git -C "$WO" rev-parse --absolute-git-dir)"
touch -t "$OLD" "$GO/HEAD" "$GO/index" "$GO/logs/HEAD"
SMOKE_FRESH_WT=1 rp "$R"
expect_line "case24" "$(keep_wt "$WF" recent)"
expect_line "case24" "$(prune_wt "$WO")"
SMOKE_FRESH_WT=1 rp "$R" --days 40
expect_line "case24 --days 40" "$(keep_wt "$WO" recent)"
# A commit-free index refresh is enough to make an old worktree recent again.
touch "$GO/index"
SMOKE_FRESH_WT=1 rp "$R"
expect_line "case24 index touched" "$(keep_wt "$WO" recent)"
# A worktree that becomes recent between report and --apply is skipped.
touch -t "$OLD" "$GO/index"
SMOKE_FRESH_WT=1 rp "$R"
expect_line "case24 re-aged" "$(prune_wt "$WO")"
mkdir -p "$SUITE_TMP/trash24"
# shellcheck disable=SC2016 # the hook expands $1 inside prune.sh, not here
SMOKE_FRESH_WT=1 MSTACK_TRASH_DIR="$SUITE_TMP/trash24" \
  PRUNE_TEST_BEFORE_ACT='touch "$(git -C "$1" rev-parse --absolute-git-dir)/index"' \
  run_apply "$R" --budget-gb 0
expect_line "case24 apply" "$(printf 'skip\tworktree\t%s\tchanged-since-report' "$WO")"
[ -d "$WO" ] || fail "case24: recent-at-apply worktree was removed"
ok "case 24: a recent clean, integrated worktree keeps as recent; a back-dated one is eligible; recent at apply time is skipped"

# Case 17: worktree outside .worktrees/ is never listed.
OUTSIDE="$SUITE_TMP/outside-wt"
git -C "$R" worktree add -q --detach "$OUTSIDE" main 2>/dev/null
rp "$R"
expect_no "case17" "$OUTSIDE"
ok "case 17: a worktree outside .worktrees/ is absent from output"

# Case 15: dirty, not-integrated, locked, missing.
R="$(new_repo)"
W1="$(add_wt "$R" dirty)"; echo u > "$W1/untracked.txt"
W2="$(add_wt "$R" ahead)"
echo a > "$W2/a.txt"; git -C "$W2" add a.txt; git -C "$W2" commit -q -m ahead
W3="$(add_wt "$R" locked)"; git -C "$R" worktree lock "$W3"
W4="$(add_wt "$R" gone)"; rm -rf "$W4"
W5="$(add_wt "$R" evid)"; mkfile "$W5/.mstack/evidence/x" 1
rp "$R"
expect_line "case15" "$(keep_wt "$W1" dirty)"
expect_line "case15" "$(keep_wt "$W2" not-integrated)"
expect_line "case15" "$(keep_wt "$W3" locked)"
expect_line "case15" "$(line keep worktree 0 "$W4" missing)"
git -C "$R" config status.showUntrackedFiles no
rp "$R"
expect_line "case15 showUntracked=no" "$(keep_wt "$W1" dirty)"
expect_line "case15 showUntracked=no" "$(keep_wt "$W5" ignored-content:.mstack/)"
ok "case 15: dirty (even with showUntrackedFiles=no, skip-worktree or assume-unchanged edits), not-integrated, locked and missing keep"

# Case 16: liveness probes.
R="$(new_repo)"
W="$(add_wt "$R" live)"
W5="$(add_wt "$R" other)"
printf 'p123\nfcwd\nn%s/sub\n' "$W" > "$STUBS/lsof.out"
rp "$R"
expect_line "case16 lsof" "$(keep_wt "$W" in-use)"
expect_line "case16 lsof" "$(prune_wt "$W5")"
reset_stubs
echo 2 > "$STUBS/lsof.rc"
rp "$R"
expect_line "case16 lsof rc2" "$(keep_wt "$W" liveness-unknown)"
expect_line "case16 lsof rc2" "$(keep_wt "$W5" liveness-unknown)"
reset_stubs
echo 1 > "$STUBS/lsof.rc"
echo "lsof: WARNING: can't stat() fuse file system /x: Permission denied" > "$STUBS/lsof.err"
rp "$R"
expect_line "case16 lsof rc1+stderr" "$(keep_wt "$W" liveness-unknown)"
expect_line "case16 lsof rc1+stderr" "$(keep_wt "$W5" liveness-unknown)"
reset_stubs
echo 1 > "$STUBS/lsof.rc"
rp "$R"
expect_line "case16 lsof rc1 quiet" "$(prune_wt "$W")"
reset_stubs
mkdir -p "$SOCKDIR"
printf 'live\n/somewhere/else\n' > "$SOCKDIR/default"
printf 'live\n%s\n' "$W" > "$SOCKDIR/fleet"
printf 'stale\n' > "$SOCKDIR/old"
rp "$R"
expect_line "case16 tmux" "$(keep_wt "$W" in-use)"
expect_line "case16 tmux" "$(prune_wt "$W5")"
printf 'fail\n' > "$SOCKDIR/fleet"
rp "$R"
expect_line "case16 tmux info error" "$(keep_wt "$W" liveness-unknown)"
expect_line "case16 tmux info error" "$(keep_wt "$W5" liveness-unknown)"
printf 'listfail\n' > "$SOCKDIR/fleet"
rp "$R"
expect_line "case16 tmux list error" "$(keep_wt "$W5" liveness-unknown)"
reset_stubs
mkdir -p "$R/.claude/skills"
ln -s "$W" "$R/.claude/skills/mstack-run"
rp "$R"
expect_line "case16 primary root" "$(keep_wt "$W" in-use)"
expect_line "case16 primary root" "$(prune_wt "$W5")"
rm -rf "$R/.claude"
O2="$SUITE_TMP/second-wt"
git -C "$R" worktree add -q --detach "$O2" main 2>/dev/null
mkdir -p "$O2/.claude/skills"
ln -s "$W" "$O2/.claude/skills/mstack-run"
rp "$R"
expect_line "case16 sibling root" "$(keep_wt "$W" in-use)"
expect_line "case16 sibling root" "$(prune_wt "$W5")"
rm -rf "$O2/.claude"
mkdir -p "$O2/.github"
ln -s "$W5" "$O2/.github/skills"
rp "$R"
expect_line "case16 sibling root symlink" "$(keep_wt "$W5" in-use)"
expect_line "case16 sibling root symlink" "$(prune_wt "$W")"
rm -rf "$O2/.github"
mkdir -p "$FHOME/.claude/skills"
ln -s "$W" "$FHOME/.claude/skills/mstack-run"
rp "$R"
expect_line "case16 home symlink" "$(keep_wt "$W" in-use)"
expect_line "case16 home symlink" "$(prune_wt "$W5")"
reset_stubs
mkdir -p "$FHOME/.agents/skills/mstack-run"
printf '%s\n' "$W5" > "$FHOME/.agents/skills/mstack-run/.mstack-source-root"
rp "$R"
expect_line "case16 source-root" "$(keep_wt "$W5" in-use)"
expect_line "case16 source-root" "$(prune_wt "$W")"
reset_stubs
ok "case 16: lsof cwd, lsof failures, tmux sockets, repo-local and home skill roots, source-root"

# --- apply cases -------------------------------------------------------------

# apply_fixture: plan 5 with two eligible run-state entries, a keep-plans
# entry, one eligible worktree and one dirty worktree.
apply_fixture() {
  R="$(base_repo)"
  E="$R/.mstack/evidence/plan-005"
  C="$R/.mstack/completed-worktree-state/005"
  KEEPE="$R/.mstack/evidence/plan-006"
  mkfile "$E/summary.md" 1
  mkfile "$E/notes.txt" 2
  mkfile "$E/result.json" 2
  mkfile "$E/video.mp4" 2048
  mkfile "$E/big.log" 2048
  mkfile "$E/sub/clip.mp4" 2048
  mkfile "$C/cache.bin" 2048
  age "$E" 30; age "$C" 30
  media_entry "$KEEPE" 30
  WE="$(add_wt "$R" "done one")"
  WK="$(add_wt "$R" busy)"; echo u > "$WK/untracked.txt"
  age_worktrees "$R"
}

# Case 19: --apply moves media to the trash, keeps text, removes the worktree.
apply_fixture
T="$SUITE_TMP/trash19"; mkdir -p "$T"
keep_before="$(listing "$KEEPE")$(listing "$WK")"
text_before="$(md5 "$E/summary.md") $(md5 "$E/notes.txt") $(md5 "$E/result.json")"
: > "$SUITE_TMP/git-argv.log"
MSTACK_TRASH_DIR="$T" run_apply "$R" --budget-gb 0
expect_rc "case19" 0
rn="$(basename "$R")"
TE="$(find "$T" -mindepth 1 -maxdepth 1 -name "$rn-evidence-plan-005-*")"
TC="$(find "$T" -mindepth 1 -maxdepth 1 -name "$rn-completed-worktree-state-005-*")"
[ -n "$TE" ] && [ -n "$TC" ] || fail "case19: trash folders not <repo>-<entry>-<timestamp>: $(ls "$T")"
[ -f "$TE/video.mp4" ] && [ -f "$TE/big.log" ] && [ -f "$TE/sub/clip.mp4" ] && [ -f "$TC/cache.bin" ] \
  || fail "case19: media not at their relative paths in the trash: $(find "$T")"
[ ! -e "$E/video.mp4" ] && [ ! -e "$E/sub/clip.mp4" ] && [ -d "$E/sub" ] || fail "case19: media left or directory removed"
[ "$text_before" = "$(md5 "$E/summary.md") $(md5 "$E/notes.txt") $(md5 "$E/result.json")" ] || fail "case19: text changed"
[ -z "$(find "$T" -name summary.md -o -name notes.txt -o -name result.json)" ] || fail "case19: text moved to the trash"
grep -qxF "worktree $WE" <<< "$(git -C "$R" worktree list --porcelain)" && fail "case19: eligible worktree still registered"
[ ! -e "$WE" ] || fail "case19: eligible worktree directory still exists"
[ "$keep_before" = "$(listing "$KEEPE")$(listing "$WK")" ] || fail "case19: a keep entry changed"
expect_line "case19" "$(printf 'removed\tworktree\t%s\t-' "$WE")"
expect_line "case19" "$(printf 'trashed\trun-state\t%s\t%s' "$E" "$TE")"
no_option_after_remove "case19"
ok "case 19: --apply trashes media only, keeps text, removes the worktree, keeps the rest"

# Case 20: worktree changes between scan and act; a failed remove exits 42.
apply_fixture
T="$SUITE_TMP/trash20"; mkdir -p "$T"
: > "$SUITE_TMP/git-argv.log"
# shellcheck disable=SC2016 # the hook expands $1 inside prune.sh, not here
MSTACK_TRASH_DIR="$T" PRUNE_TEST_BEFORE_ACT='case "$1" in */.worktrees/*) echo n > "$1/new-untracked.txt" ;; esac' \
  run_apply "$R" --budget-gb 0
expect_rc "case20" 0
expect_line "case20" "$(printf 'skip\tworktree\t%s\tchanged-since-report' "$WE")"
[ -d "$WE" ] || fail "case20: changed worktree was removed"
rm -f "$WE/new-untracked.txt"
SMOKE_FAIL_REMOVE=1 MSTACK_TRASH_DIR="$T" run_apply "$R" --budget-gb 0
expect_rc "case20 remove fails" 42
expect_line "case20" "$(printf 'failed\tworktree\t%s\tworktree-remove-failed' "$WE")"
no_option_after_remove "case20"
ok "case 20: changed-since-report skip exits 0; a failed worktree remove exits 42; no remove option"

# Case 21: no trash; approval file limits; fingerprint; symlink swap.
apply_fixture
before_e="$(listing "$E")"
MSTACK_TRASH_DIR="$SUITE_TMP/no-such-trash" run_apply "$R" --budget-gb 0
expect_rc "case21 no-trash" 0
expect_line "case21" "$(printf 'skip\trun-state\t%s\tno-trash' "$E")"
expect_line "case21" "$(printf 'skip\trun-state\t%s\tno-trash' "$C")"
[ "$before_e" = "$(listing "$E")" ] || fail "case21: no-trash run moved something"

apply_fixture
T="$SUITE_TMP/trash21"; mkdir -p "$T"
A="$SUITE_TMP/approval21"
rp "$R" --write-approval "$A"
[ "$(wc -l < "$A" | tr -d ' ')" = 3 ] || fail "case21: approval should list 3 entries: $(cat "$A")"
grep -F "$E"$'\t' "$A" > "$A.one"
before_c="$(listing "$C")"
MSTACK_TRASH_DIR="$T" run_apply "$R" --budget-gb 0 --paths-from "$A.one"
expect_rc "case21 approved" 0
[ ! -e "$E/video.mp4" ] && [ -f "$E/summary.md" ] || fail "case21: approved entry's media not moved: $OUT"
expect_line "case21" "$(printf 'skip\trun-state\t%s\tnot-approved' "$C")"
expect_line "case21" "$(printf 'skip\tworktree\t%s\tnot-approved' "$WE")"
[ "$before_c" = "$(listing "$C")" ] || fail "case21: unapproved entry changed"

for mode in fresh backdated; do
  apply_fixture
  rp "$R" --write-approval "$A"
  grep -F "$E"$'\t' "$A" > "$A.one"
  mkfile "$E/extra.mp4" 2048
  [ "$mode" = backdated ] && age "$E/extra.mp4" 21
  before_e="$(listing "$E")"
  MSTACK_TRASH_DIR="$T" run_apply "$R" --budget-gb 0 --paths-from "$A.one"
  expect_line "case21 $mode" "$(printf 'skip\trun-state\t%s\tchanged-since-report' "$E")"
  [ "$before_e" = "$(listing "$E")" ] || fail "case21 $mode: changed entry moved"
done

apply_fixture
OUTD="$SUITE_TMP/outside21"
mkfile "$OUTD/clip.mp4" 2048
age "$OUTD" 30
before_out="$(listing "$OUTD")"
# shellcheck disable=SC2016 # the hook expands $1 inside prune.sh, not here
MSTACK_TRASH_DIR="$T" PRUNE_TEST_BEFORE_ACT='case "$1" in */evidence/plan-005) rm -rf "$1/sub"; ln -s "'"$OUTD"'" "$1/sub" ;; esac' \
  run_apply "$R" --budget-gb 0
expect_line "case21 swap" "$(printf 'skip\trun-state\t%s\tchanged-since-report' "$E")"
[ "$before_out" = "$(listing "$OUTD")" ] || fail "case21: the outside directory changed"
[ -f "$E/video.mp4" ] || fail "case21: swapped entry partly moved"
ok "case 21: no-trash, not-approved, changed fingerprint and symlink swap all leave entries alone"

# Case 22 (plan 103): the location mstack-run Step 7e names for files kept
# from a removed worktree, .mstack/evidence/plan-<id>/worktree-<name>/, is part
# of its plan's evidence entry, never an entry of its own. Plans 9 and 10 are
# newer, so plan 7 falls outside the default --keep-plans 3. The apply goes
# through the same --write-approval / --paths-from pair the removal offer uses.
R="$(base_repo)"
done_plan "$R" 009 009 60
done_plan "$R" 010 010 50
E7="$R/.mstack/evidence/plan-007"
mkfile "$E7/summary.md" 1
mkfile "$E7/worktree-x/notes.txt" 2
mkfile "$E7/worktree-x/capture.mp4" 2048
age "$E7" 30
APPROVAL22="$SUITE_TMP/approval22"
rp "$R" --write-approval "$APPROVAL22"
expect_rc "case22 report" 0
expect_line "case22" "$(prune_rs "$E7" eligible "$E7/worktree-x/capture.mp4")"
[ "$(grep -cF -- "$E7" <<< "$OUT")" = 1 ] || fail "case22: plan-007 is not exactly one entry:"$'\n'"$OUT"
expect_no "case22" "$E7/worktree-x"
[ "$(cut -f1 "$APPROVAL22")" = "$E7" ] || fail "case22: approval file does not name exactly plan-007: $(cat "$APPROVAL22")"
T="$SUITE_TMP/trash22"; mkdir -p "$T"
text_before="$(md5 "$E7/summary.md") $(md5 "$E7/worktree-x/notes.txt")"
MSTACK_TRASH_DIR="$T" run_apply "$R" --budget-gb 0 --paths-from "$APPROVAL22"
expect_rc "case22 apply" 0
TE="$(find "$T" -mindepth 1 -maxdepth 1 -name "$(basename "$R")-evidence-plan-007-*")"
[ -n "$TE" ] && [ -f "$TE/worktree-x/capture.mp4" ] || fail "case22: media not in the trash at worktree-x/: $(find "$T")"
expect_line "case22" "$(printf 'trashed\trun-state\t%s\t%s' "$E7" "$TE")"
[ ! -e "$E7/worktree-x/capture.mp4" ] || fail "case22: media left in place"
[ "$text_before" = "$(md5 "$E7/summary.md") $(md5 "$E7/worktree-x/notes.txt")" ] || fail "case22: text changed or moved"
ok "case 22: a worktree-<name>/ folder in plan evidence is part of its plan's entry; its media goes, its text stays"

echo "[prune-smoke] all $PASSED cases passed"
