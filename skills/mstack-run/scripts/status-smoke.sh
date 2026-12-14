#!/usr/bin/env bash
# Characterize status.sh using an isolated repository with fixed history.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/status-smoke-XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
export LC_ALL=C TZ=UTC0

new_repo() {
  mkdir -p "$1/docs/plans/archive" "$1/no-hooks"
  git -C "$1" init -q --object-format=sha1
  git -C "$1" symbolic-ref HEAD refs/heads/main
  git -C "$1" config core.hooksPath "$1/no-hooks"
  git -C "$1" config core.autocrlf false
  git -C "$1" config commit.gpgsign false
  git -C "$1" config core.abbrev 7
  git -C "$1" config user.name 'Smoke Fixture'
  git -C "$1" config user.email smoke@example.invalid
}

fixture_commit() {
  local stamp="2026-01-$1T12:00:00+00:00"
  git add -- docs/plans
  GIT_AUTHOR_NAME='Smoke Fixture' GIT_AUTHOR_EMAIL=smoke@example.invalid \
    GIT_COMMITTER_NAME='Smoke Fixture' GIT_COMMITTER_EMAIL=smoke@example.invalid \
    GIT_AUTHOR_DATE="$stamp" GIT_COMMITTER_DATE="$stamp" git commit -qm "$2"
}

# Arguments: relative plan stem, ID, title, status, extra frontmatter lines.
plan() {
  local stem="$1" id="$2" title="$3" status="$4"
  shift 4
  printf '%s\n' '---' "id: $id" "title: $title" "status: $status" "$@" '---' > "docs/plans/$stem.md"
}

fixture="$TMP/status-fixture"
new_repo "$fixture"
cd "$fixture"
mkdir -p docs/plans/waivers
printf '%s\n' matthew > docs/plans/waivers/APPROVERS
plan 001-first-done 001 'First done' 'done' 'completed: 2026-01-01'
plan 002-review-offender 002 'Review offender' 'done' 'review-required: eng' 'completed: 2026-01-02'
plan 003-lower-priority 003 'Lower priority' pending 'priority: 30'
plan 004-first-pick 004 'First pick' pending 'priority: 2'
plan 005-waiting 005 Waiting pending 'blocked-by: [010]'
plan 006-open-gate 006 'Open gate' blocked 'needs-review: eng' 'review-required: eng'
plan 007-approved 007 Approved pending 'review-required: eng' 'reviews:' '  - type=eng verdict=approved'
plan 008-failed 008 Failed failed
plan 009-skipped 009 Skipped skipped
plan 010-in-progress 010 'In progress' in-progress
plan archive/011-archived 011 '' 'done' 'completed: 2026-01-06'
plan archive/012-archived 012 'Archived twelve' 'done' 'completed: 2026-01-04'
plan archive/013-archived 013 'Archived thirteen' 'done' 'completed: 2026-01-05'
plan 014-waived 014 Waived pending
fixture_commit 01 'Seed backlog'
waiver='  - category=lint mode=blanket approver=matthew date=2026-01-02 expires=2026-01-12 ref=decision-1 reason=baseline fallback=manual'
plan 014-waived 014 Waived pending 'waivers:' "$waiver"
# The waiver must be introduced in a non-root commit and preceded by an
# unwaived version of the plan.
fixture_commit 02 'Approve waiver'
plan 014-waived 014 Waived in-progress 'waivers:' "$waiver"
fixture_commit 03 'Claim waived plan'
plan 014-waived 014 Waived 'done' 'completed: 2026-01-04' 'waivers:' "$waiver"
fixture_commit 04 'Complete waived plan'
printf '\nApproved plan has a working tree edit.\n' >> docs/plans/007-approved.md

# Only clock-derived text varies: today, elapsed time since the pinned first
# completion date, and relative commit ages. Keep the hashes/dates visible.
bash "$SCRIPT_DIR/status.sh" dashboard | sed \
  -e 's/^Date:    .*/Date:    <today>/' \
  -e 's/^Last activity: .* (/Last activity: <age> (/' \
  -e 's/^\(  [0-9a-f]* .*\) ([^()]*)$/\1 (<age>)/' > "$TMP/dashboard.actual"
cat > "$TMP/dashboard.expected" <<'EXPECTED'
MSTACK STATUS
=============
Project: status-fixture
Branch:  main
Date:    <today>
Last activity: <age> (2026-01-01)

BACKLOG
  Done:        6 plans
  Failed:      1 plans
  In Progress: 1 plans
  Blocked:     1 plans
  Pending:     4 plans
  Next ready:  004: First pick

  Recent completions:
  014: Waived  done   2026-01-04
  011: archived  done   2026-01-06
  012: Archived twelve  done   2026-01-04
  013: Archived thirteen  done   2026-01-05


  Open gates (review required but not recorded):
  006: Open gate  blocked: review required but not recorded (not completable: review 'eng' has no passing record)


  Approved but uncommitted (commit the recorded approval):
  007: Approved  approved but uncommitted: commit the approval (git add <plan> && git commit)


  Review audit (done/archived plans missing a required review record):
  002: Review offender — missing passing record for review 'eng'
completed under waiver:
  014: Waived — lint:blanket approver=matthew ref=decision-1

HEALTH TREND
  No data yet

STASHED
  None

REVIEWS
  No data yet

RECENTLY SHIPPED
  a68e9be Complete waived plan (<age>)
  2eac59c Claim waived plan (<age>)
  ad5948b Approve waiver (<age>)
  90c70d0 Seed backlog (<age>)

LEARNINGS
  None yet

SESSION
  No checkpoint data
EXPECTED
diff -u "$TMP/dashboard.expected" "$TMP/dashboard.actual"

bash "$SCRIPT_DIR/status.sh" plan 005 > "$TMP/plan.actual"
cat > "$TMP/plan.expected" <<EXPECTED
PLAN 005: Waiting
=================
Status:     pending
Blocked by: 010: In progress

File: $(pwd)/docs/plans/005-waiting.md
EXPECTED
diff -u "$TMP/plan.expected" "$TMP/plan.actual"
echo '[status-smoke] ok: dashboard and per-plan output'

# Pin first-fence, first-scalar, and repeated-list behavior at the command
# boundaries, not just at the reader. These files also exercise empty IDs.
edge="$TMP/parser-fixture"
new_repo "$edge"
cd "$edge"
printf '%s\n' '# No frontmatter' 'id: 099' 'status: done' > docs/plans/099-no-fence.md
: > docs/plans/098-empty-file.md
plan 097-empty-id '' 'Empty ID' 'done' 'completed: 2026-01-01'
printf '%s\r\n' '---' 'id: 000' 'status: done' 'title: Zero' 'completed: 2026-01-01' '---' > docs/plans/000-zero.md
printf '%s\n' '---' 'id: 001' 'status: done' 'title: Unclosed' 'completed: 2026-01-01' > docs/plans/001-unclosed.md
plan 002-body 002 Body 'done' 'completed: 2026-01-01'
printf '%s\n' '---' 'id: 001' 'status: pending' '---' >> docs/plans/002-body.md
printf '%s\n' 'body' '--- ' 'id: 003' 'status: done' 'title: Mid-body fence' 'completed: 2026-01-01' '---' > docs/plans/003-mid-body.md
plan 004-picked 004 Picked pending 'blocked-by: [000,001,002,003]'
plan 005-boundary 005 Boundary 'done' 'completed: 2026-01-01' 'review-required: eng' 'reviews:' \
  '  - type=eng verdict=approved' '  an indented line ends the list' '  - type=eng verdict=fail' \
  'reviews:' '  - type=eng verdict=approved' '- unindented dash ends the list' '  - type=eng verdict=fail'
plan 006-repeat 006 Repeat 'done' 'completed: 2026-01-01' 'review-required: eng' 'reviews:' \
  '  - type=eng verdict=approved' 'reviews:' '  - type=eng verdict=fail'
fixture_commit 01 'Parser fixtures'
[[ "$(bash "$SCRIPT_DIR/pick-next.sh" 004)" == */docs/plans/004-picked.md ]]
bash "$SCRIPT_DIR/status.sh" dashboard > "$TMP/edge.dashboard"
grep -Fx '  Done:        7 plans' "$TMP/edge.dashboard"
grep -Fx '  Next ready:  004: Picked' "$TMP/edge.dashboard"
rc=0
bash "$SCRIPT_DIR/review-gate.sh" audit > "$TMP/edge.review" || rc=$?
[ "$rc" -eq 27 ]
cat > "$TMP/edge.expected" <<'EXPECTED'
audit: done/archived plans missing a required review record:
  006: Repeat — missing passing record for review 'eng'
EXPECTED
diff -u "$TMP/edge.expected" "$TMP/edge.review"
bash "$SCRIPT_DIR/waiver.sh" audit > "$TMP/edge.waiver"
[ ! -s "$TMP/edge.waiver" ]

# Every table consumer must propagate the input error, not ignore the file.
printf '%s\n' '---' 'id: 999' $'status: pending\037done' '---' > docs/plans/999-separator.md
for spec in 'status.sh dashboard' 'pick-next.sh' 'review-gate.sh audit' 'waiver.sh audit'; do
  read -r script arg <<< "$spec"
  rc=0
  bash "$SCRIPT_DIR/$script" ${arg:+"$arg"} > "$TMP/bad.out" 2> "$TMP/bad.err" || rc=$?
  [ "$rc" -ne 0 ]
  [ ! -s "$TMP/bad.out" ]
  grep -F '999-separator.md: status contains a reserved record separator' "$TMP/bad.err"
done
# The alternate list separator must fail before it can fabricate an entry.
printf '%s\n' '---' 'id: 999' 'status: done' 'reviews:' $'  - type=eng\036verdict=approved' '---' > docs/plans/999-separator.md
rc=0
bash "$SCRIPT_DIR/review-gate.sh" audit > "$TMP/bad.out" 2> "$TMP/bad.err" || rc=$?
[ "$rc" -ne 0 ]
[ ! -s "$TMP/bad.out" ]
grep -F '999-separator.md: reviews contains a reserved record separator' "$TMP/bad.err"
echo '[status-smoke] ok: frontmatter compatibility and invalid delimiters'

# A backlog with pending plans and nothing pickable shows the picker's count
# line, not "all plans done".
stuck="$TMP/stuck-fixture"
new_repo "$stuck"
cd "$stuck"
plan 060-gated 060 'review-gated, cannot be picked' pending 'needs-review: eng'
plan 061-blocked 061 'blocked on the gated plan' pending 'blocked-by: [060]' 'needs-review: none'
fixture_commit 01 'Stuck backlog'
bash "$SCRIPT_DIR/status.sh" dashboard > "$TMP/stuck.dashboard"
grep -Fx '  Next ready:  none (nothing to pick: 1 dependency-blocked, 1 review-gated, 0 status-blocked, 0 retry-capped)' "$TMP/stuck.dashboard"
echo '[status-smoke] ok: a stuck backlog shows the picker count line'

# A backlog whose only done plan has no completed: date still renders, lists
# the plan with '?' as its date, and prints no Last activity: line.
undated="$TMP/undated-fixture"
new_repo "$undated"
cd "$undated"
plan 001-done-no-date 001 'Done no date' 'done'
fixture_commit 01 'Undated done plan'
rc=0
bash "$SCRIPT_DIR/status.sh" dashboard > "$TMP/undated.dashboard" || rc=$?
[ "$rc" -eq 0 ]
grep -Fx '  Done:        1 plans' "$TMP/undated.dashboard"
grep -Fx '  001: Done no date  done   ?' "$TMP/undated.dashboard"
# A bare `! grep` is exempt from set -e, so fail explicitly.
if grep '^Last activity:' "$TMP/undated.dashboard"; then
  echo '[status-smoke] FAIL: Last activity: printed without a dated done plan' >&2
  exit 1
fi
echo '[status-smoke] ok: no dated done plan still renders the dashboard'

# A crashed audit is shown as unavailable, not as a clean audit. The RS byte
# is in waivers, which only the audit reads, so the dashboard itself succeeds.
crashed="$TMP/crashed-audit-fixture"
new_repo "$crashed"
cd "$crashed"
plan archive/001-bad-waiver 001 'Bad waiver' 'done' 'completed: 2026-01-01' 'waivers:' $'  - category=lint\036x'
fixture_commit 01 'Archived plan with a malformed waiver'
rc=0
bash "$SCRIPT_DIR/review-gate.sh" audit > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ]
rc=0
bash "$SCRIPT_DIR/status.sh" dashboard > "$TMP/crashed.dashboard" || rc=$?
[ "$rc" -eq 0 ]
grep -Fx '  Review audit: UNAVAILABLE (review-gate.sh audit exited 1); run it directly to see why' "$TMP/crashed.dashboard"
echo '[status-smoke] ok: a crashed audit is shown as unavailable'

# Count external launches via PATH, and shell forks via exported xtrace.
# Do not put fixture setup or counting commands on the instrumented PATH.
real_bash="$(command -v bash)"
shim_dir="$TMP/shims"
mkdir -p "$shim_dir"
for cmd in awk grep sed git tr head tail sort find basename dirname cat xargs date wc ls stat cut jq mktemp rm cp bash seq uname diff cmp mkdir rmdir readlink realpath; do
  real="$(type -P "$cmd")" || continue
  {
    printf '#!%s\n' "$real_bash"
    # shellcheck disable=SC2016  # expand the counter path in the shim
    printf 'printf "%%s\\n" %q >> "$MSTACK_LAUNCHES"\n' "$cmd"
    printf 'exec %q "$@"\n' "$real"
  } > "$shim_dir/$cmd"
  chmod +x "$shim_dir/$cmd"
done
cat > "$TMP/trace-env" <<'TRACE'
PS4='+$BASHPID '
TRACE

# Keep the two expensive open-review paths fixed across both sizes.
scale="$TMP/scale-fixture"
new_repo "$scale"
cd "$scale"
plan 001-reviewed 001 Reviewed 'done' 'completed: 2026-01-01' 'review-required: eng' 'reviews:' '  - type=eng verdict=approved'
plan 002-done 002 Done 'done' 'completed: 2026-01-02'
plan 003-ready 003 Ready pending 'blocked-by: [001,002]' 'needs-review: none'
plan 004-open 004 Open blocked 'review-required: eng' 'needs-review: eng'
plan 005-approved 005 Approved pending 'review-required: eng' 'reviews:' '  - type=eng verdict=approved'
fixture_commit 01 'Five plans'

measure() (
  local script="$1" arg="$2" out="$3" phase="$4" rc=0 programs forks
  export MSTACK_LAUNCHES="$TMP/$phase.launch"
  : > "$MSTACK_LAUNCHES"
  if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
    exec 9>"$TMP/$phase.trace"
    ( export SHELLOPTS BASH_XTRACEFD=9 BASH_ENV="$TMP/trace-env"; set -x
      PATH="$shim_dir:$PATH" "$real_bash" "$SCRIPT_DIR/$script" ${arg:+"$arg"}
    ) > "$TMP/scale.out" 2> "$TMP/scale.err" || rc=$?
    exec 9>&-
    forks="$(awk '/^\++[0-9]+ / { sub(/^\++/, "", $1); seen[$1]=1 } END { for (pid in seen) n++; print n+0 }' "$TMP/$phase.trace")"
    if [ "$forks" -eq 0 ]; then
      printf 'status smoke: no traced PIDs for %s (%s)\n' "$script" "$phase" >&2
      cat "$TMP/scale.err" >&2
      exit 1
    fi
  else
    PATH="$shim_dir:$PATH" "$real_bash" "$SCRIPT_DIR/$script" ${arg:+"$arg"} > "$TMP/scale.out" 2> "$TMP/scale.err" || rc=$?
    forks=skipped
  fi
  if [ "$rc" -ne 0 ]; then cat "$TMP/scale.out" "$TMP/scale.err" >&2; exit "$rc"; fi
  programs="$(wc -l < "$MSTACK_LAUNCHES")"
  if [ "$programs" -eq 0 ]; then
    printf 'status smoke: no program launches captured for %s (%s)\n' "$script" "$phase" >&2
    cat "$TMP/scale.err" >&2
    exit 1
  fi
  printf '%s: programs=%s forks=%s\n' "$script ${arg:-unscoped}" "$((programs))" "$forks" >> "$out"
)

# Scope every added row so the 60-plan scoped run exercises the cycle and
# selection passes too. The accepted plan and fixed set of open gates stay put.
measure_all() {
  local phase="$1" scope="$2" out="$TMP/$1.counts"
  measure status.sh dashboard "$out" "$phase"
  measure pick-next.sh '' "$out" "$phase"
  measure pick-next.sh "$scope" "$out" "$phase"
  # Label the scoped row consistently even though the scope argument grows.
  sed 's/^pick-next.sh [0-9,]*:/pick-next.sh scoped:/' "$out" > "$out.normalized"
  measure review-gate.sh audit "$out.normalized" "$phase"
  measure waiver.sh audit "$out.normalized" "$phase"
}
[ "${BASH_VERSINFO[0]}" -ge 4 ] || echo '[status-smoke] bash < 4: skipping BASHPID fork counts'
scope=001,002,003,004,005
measure_all five "$scope"
renames=()
for ((i = 6; i <= 60; i++)); do
  printf -v id '%03d' "$i"
  scope="$scope,$id"
  case $((i % 4)) in
    0) plan "$id-reviewed" "$id" "Reviewed $id" 'done' 'completed: 2026-01-01' 'review-required: eng' 'reviews:' '  - type=eng verdict=approved' ;;
    1) plan "$id-done" "$id" "Done $id" 'done' 'completed: 2026-01-01' ;;
    2) plan "$id-pending" "$id" "Pending $id" pending 'needs-review: none' 'blocked-by: [001,002]' ;;
    3) plan "$id-archived" "$id" "Archived $id" 'done' 'completed: 2026-01-01'; renames+=("docs/plans/$id-archived.md") ;;
  esac
done
fixture_commit 02 'Grow to 60 plans'
git mv -- "${renames[@]}" docs/plans/archive/
fixture_commit 03 'Archive completed plans'
measure_all sixty "$scope"
diff -u "$TMP/five.counts.normalized" "$TMP/sixty.counts.normalized"
cat "$TMP/sixty.counts.normalized"
echo '[status-smoke] ok: program and fork counts do not grow with the backlog'
