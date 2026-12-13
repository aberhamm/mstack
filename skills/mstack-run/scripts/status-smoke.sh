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
plan 001-first-done 001 'First done' done 'completed: 2026-01-01'
plan 002-review-offender 002 'Review offender' done 'review-required: eng' 'completed: 2026-01-02'
plan 003-lower-priority 003 'Lower priority' pending 'priority: 30'
plan 004-first-pick 004 'First pick' pending 'priority: 2'
plan 005-waiting 005 Waiting pending 'blocked-by: [010]'
plan 006-open-gate 006 'Open gate' blocked 'needs-review: eng' 'review-required: eng'
plan 007-approved 007 Approved pending 'review-required: eng' 'reviews:' '  - type=eng verdict=approved'
plan 008-failed 008 Failed failed
plan 009-skipped 009 Skipped skipped
plan 010-in-progress 010 'In progress' in-progress
plan archive/011-archived 011 '' done 'completed: 2026-01-06'
plan archive/012-archived 012 'Archived twelve' done 'completed: 2026-01-04'
plan archive/013-archived 013 'Archived thirteen' done 'completed: 2026-01-05'
plan 014-waived 014 Waived pending
fixture_commit 01 'Seed backlog'
waiver='  - category=lint mode=blanket approver=matthew date=2026-01-02 expires=2026-01-12 ref=decision-1 reason=baseline fallback=manual'
plan 014-waived 014 Waived pending 'waivers:' "$waiver"
# The waiver must be introduced in a non-root commit and preceded by an
# unwaived version of the plan.
fixture_commit 02 'Approve waiver'
plan 014-waived 014 Waived in-progress 'waivers:' "$waiver"
fixture_commit 03 'Claim waived plan'
plan 014-waived 014 Waived done 'completed: 2026-01-04' 'waivers:' "$waiver"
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
