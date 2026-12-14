---
id: 068
title: Small-script correctness sweep with smoke coverage
status: done
blocked-by: [make-the-status-dashboard-read-each-plan-file-once:107]
priority: 26
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-30
completed: 2026-12-13
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

Three small mstack helpers fail in ways that look like something else.
`/mstack-status` exits with an error and prints nothing at all when no
finished plan records a completion date, so the dashboard looks broken
rather than reporting a missing field. `checkpoint.sh prune`, which
`/mstack-run` calls at startup, reports failure on the normal path where
nothing was old enough to delete. And the retroactive review audit, the
backstop that catches completions made with `git commit --no-verify`, can
look clean when it never ran: run from a directory with no plans folder it
exits 0 with no output, and when it crashes the dashboard drops the audit
section exactly as it does for a clean result. The outcome: the dashboard
always renders, prune succeeds when there was nothing to prune, a missing
plans folder is an error, and a crashed audit is shown on the dashboard as
unavailable instead of clean.

**What changes in the code:** `status.sh`'s `cmd_dashboard` stops aborting
when no done plan has a `completed:` date and branches the audit section on
`review-gate.sh audit`'s exit code instead of its output text;
`checkpoint.sh`'s `cmd_prune` returns 0 when no review was old enough to
delete; `review-gate.sh`'s and `waiver.sh`'s `cmd_audit` stop on a missing
plans directory instead of exiting 0.

**Out of scope:** the items the 2026-07-31 triage dropped (listed under
Design), anything already landed (the `health-reach.sh` exact match), and
`lib.sh`, which this plan no longer touches.

## Requirements

Who hits it: anyone running `/mstack-status`, `/mstack-run` (Step 1
"Prune stale checkpoints") or `/mstack-plan-doctor` (its retroactive review
audit). Measured 2026-12-13 in a throwaway clone of this repository with
plan 107's working-tree changes copied over, Git Bash, each fixture a fresh
git repository:

| Fixture | Today | After this plan |
|---|---|---|
| A. one plan, `status: done`, no `completed:` line; `status.sh dashboard` | rc 1, 0 bytes stdout, 0 bytes stderr | rc 0, full dashboard, `  001: Done no date  done   ?` under recent completions, no `Last activity:` line |
| B. `.mstack/checkpoints/` and an empty `.mstack/reviews/`; `checkpoint.sh prune` | prints `pruned 0 old checkpoints`, rc 1 | same line, rc 0 |
| C. `review-gate.sh audit` from a directory with no `docs/plans/` or `plans/` (outside any repository) | rc 0, no output: reads as a clean audit | nonzero, an `error:` line on stderr naming the missing plans directory |
| D. an archived done plan whose `waivers:` entry contains a RS byte (0x1e); `review-gate.sh audit` exits 1 with a parse error on stderr; `status.sh dashboard` | dashboard rc 0, no audit section: identical to a clean audit | dashboard rc 0, prints a `Review audit: UNAVAILABLE` line naming the exit code |

Why A: `cmd_dashboard` takes the last-activity date with `echo
"$recent_done" | grep -o '<date>' | head -1` inside a plain assignment
under `set -euo pipefail`. Every done plan contributes its `completed:`
value or `?`; when none has a date, `grep` exits 1, `pipefail` makes the
assignment fail, and `set -e` kills the script before any `echo`. One dated
done plan anywhere in the backlog hides it.

Why B: `cmd_prune`'s review-directory branch ends on `[ "$rcount" -gt 0 ]
&& echo ...`, the last command in the function, so a zero count makes the
function, and the script, return 1. Without a `.mstack/reviews/` directory
the branch is skipped and prune returns 0.

Why C: `cmd_audit` in `review-gate.sh` opens with `pdir="$(plans_dir
2>/dev/null)" || exit 0`. `plans_dir` fails only when neither `docs/plans/`
nor `plans/` exists under the repo root (`repo_root` falls back to `$PWD`
outside a repository), so a wrong working directory reports all-clean.
`waiver.sh`'s `cmd_audit` has the same line; `review-gate.sh` only calls it
after its own `plans_dir` succeeded, so it matters only for direct calls.
Every documented caller (`status.sh`, which already exits 2 with "No plans
directory found.", and `/mstack-plan-doctor`) runs where a plans directory
exists; no hook runs the audit.

Why D: `cmd_dashboard` captures `review-gate.sh audit 2>/dev/null || true`
and prints the section only when stdout is non-empty. A crash prints
nothing to stdout, so it renders exactly like a clean audit. The audit
reads `waivers`, which the dashboard's own `plan_records` call does not, so
the dashboard can succeed while the audit fails. Exit codes the audit uses
on purpose: 0 (clean, or an informational `completed under waiver:` list)
and `EXIT_GATE_AUDIT_FOUND` (27, offenders printed).

Already landed, removed from scope: the `health-reach.sh` substring match
(`grep -qF` → `grep -qxF` in `cmd_reach`'s reachability check) landed in
`7fbedec` (2026-08-31, "Fix mstack plan validation under pipefail").

Acceptance criteria:

- [ ] Fixture A: `status.sh dashboard` exits 0 and prints the dashboard,
      with `  Done:        1 plans`, the done plan listed with `?` as its
      date, and no `Last activity:` line.
- [ ] With at least one dated done plan, the `Last activity:` line is
      unchanged (still the first date in path order, as plan 107 pins).
- [ ] Fixture B: `checkpoint.sh prune` exits 0 and prints exactly
      `pruned 0 old checkpoints`. With a review file older than 30 days it
      still prints `pruned 1 old reviews` and exits 0.
- [ ] Fixture C: `review-gate.sh audit` exits nonzero, prints nothing on
      stdout, and prints an `error:` line on stderr naming the missing
      plans directory. `waiver.sh audit` behaves the same from the same
      directory.
- [ ] In a repository with a plans directory, `review-gate.sh audit` and
      `waiver.sh audit` exit codes and output are unchanged (every existing
      `waiver-smoke.sh` and `status-smoke.sh` audit assertion passes).
- [ ] Fixture D: `status.sh dashboard` exits 0 and prints
      `  Review audit: UNAVAILABLE (review-gate.sh audit exited 1); run it directly to see why`.
- [ ] When the audit exits 0 or 27, the dashboard's audit section is
      unchanged: printed when stdout is non-empty, with `audit:` header
      lines filtered as today; omitted when the audit is clean. The pinned
      dashboard in `status-smoke.sh` (which includes an audit offender)
      passes unchanged.
- [ ] Fixtures A, C and D are cases in `status-smoke.sh`,
      `review-gate-smoke.sh` and `waiver-smoke.sh`; fixture B is a case in
      a new `checkpoint-smoke.sh`, committed executable and listed in the
      `suites` array of `repo-smoke.sh`. Each case fails against today's
      scripts; the worker records the failing runs in Implementation Notes.
- [ ] `skills/mstack-status/SKILL.md`'s Review audit paragraph names the
      `UNAVAILABLE` line, and `CHANGELOG.md` records the fixes under
      Unreleased, Fixed.

## Design

Each fix is a local edit to one function; no output changes beyond the
bug.

**`status.sh` last activity.** In `cmd_dashboard`, end the pipeline inside
the command substitution with `|| true`, so a no-match leaves
`last_activity_date` empty and the existing `if [ -n "$last_activity_date"
]` skips the `Last activity:` line. The first-date-in-path-order rule plan
107 pinned is kept.

**`status.sh` audit section.** Capture the exit code instead of discarding
it:

```bash
local audit_out="" audit_rc=0
audit_out="$(bash "$SCRIPT_DIR/review-gate.sh" audit 2>/dev/null)" || audit_rc=$?
```

Print the existing section when `audit_out` is non-empty (unchanged). When
`audit_rc` is neither 0 nor `$EXIT_GATE_AUDIT_FOUND`, also print a blank
line and `  Review audit: UNAVAILABLE (review-gate.sh audit exited
$audit_rc); run it directly to see why`. The dashboard's own exit code is
unchanged: it is a read-only report, and the line is what the operator
sees. A nonzero exit that is not 27 is not laundered into findings here;
`review-gate.sh` mapping a `waiver.sh` failure to 27 stays as it is (that
path fails closed).

**`checkpoint.sh` prune.** In `cmd_prune`, replace the trailing `[
"$rcount" -gt 0 ] && echo ...` with an `if … fi`, so the function returns
the status of the last command that ran.

**Audit without a plans directory.** In `review-gate.sh` and `waiver.sh`
`cmd_audit`, replace `pdir="$(plans_dir 2>/dev/null)" || exit 0` with a
`die` naming `docs/plans/` or `plans/` under `$(repo_root)`. `die` is
`lib.sh`'s (`error: …` on stderr, exit 1), already sourced by both.

**Tests.** Each new case is written first and run against the unchanged
script; it must fail.

- `status-smoke.sh`, using its `new_repo`, `plan` and `fixture_commit`
  helpers: fixture A (rc 0, the done line with `?`, no `Last activity:`),
  and fixture D (an archived done plan with `$'  - category=lint\036x'`
  under `waivers:`; rc 0 and the `UNAVAILABLE` line). Fixture D's RS byte
  is in `waivers`, which the dashboard's own read does not request; a
  separator in a field the dashboard reads would fail the dashboard first,
  which the existing invalid-delimiter case already pins.
- `checkpoint-smoke.sh` (new): a temp git repo with
  `.mstack/checkpoints/` and an empty `.mstack/reviews/`; `prune` exits 0
  with exactly `pruned 0 old checkpoints`. A second case backdates one
  review file past 30 days (`touch -d`, falling back to `touch -t` for
  BSD) and expects `pruned 1 old reviews`, rc 0. Follow the existing suite
  pattern: self-contained, `mktemp -d` fixtures, nonzero on first failure.
  Commit it executable (`chmod +x`, `git update-index --chmod=+x`);
  `script-mode-smoke.sh` enforces this.
- `review-gate-smoke.sh`: fixture C, from a `mktemp -d` directory that is
  not a repository and has no plans directory.
- `waiver-smoke.sh`: the same for `waiver.sh audit`.

Registering one more suite in `repo-smoke.sh` adds one short parallel job;
plan 101's 300 s WSL limit is not at risk.

Testing approach: unit-only

**Files expected to change:**

- `skills/mstack-run/scripts/status.sh`: `cmd_dashboard` last-activity
  pipeline and audit section.
- `skills/mstack-run/scripts/checkpoint.sh`: `cmd_prune` return code.
- `skills/mstack-run/scripts/review-gate.sh`: `cmd_audit` missing plans
  directory.
- `skills/mstack-run/scripts/waiver.sh`: `cmd_audit` missing plans
  directory.
- `skills/mstack-run/scripts/status-smoke.sh`: fixtures A and D.
- `skills/mstack-run/scripts/review-gate-smoke.sh`: fixture C.
- `skills/mstack-run/scripts/waiver-smoke.sh`: fixture C for `waiver.sh`.
- `skills/mstack-run/scripts/checkpoint-smoke.sh`: NEW, fixture B.
- `skills/mstack-run/scripts/repo-smoke.sh`: `checkpoint-smoke` in
  `suites`.
- `skills/mstack-status/SKILL.md`: Review audit paragraph.
- `CHANGELOG.md`: Unreleased, Fixed.

**Out of scope:**

- `lib.sh`. Its `json_get` reader and the `EXIT_HEALTH_INTERNAL` comment
  belong to plan 064. The `kv_get` glob guard was dropped by the 2026-07-31
  triage (it needs a `*` in a reviews value and a matching file in the
  working directory).
- Dropped by the 2026-07-31 triage, not revived: the
  `.mstack/pre-dirty-*.txt` exclusion in `cmd_assert_work_committed`
  (`.mstack/` is gitignored), the `normalize_id`/`fm_get` dedup (no
  behavioural defect), the `sed` regex in `health-reach.sh`'s `_collect`,
  moving `EXIT_STALE_SEAM=20` from `seam-check.sh` into `lib.sh` (no
  behavioural defect), the blank `Branch:` on a detached HEAD (cosmetic),
  and registering `handoff.sh self-test` in `repo-smoke.sh` (coverage, not
  a correctness bug).
- `learnings.sh` (plan 044 deletes it).
- `review-gate.sh` mapping a failing `waiver.sh audit` to exit 27: it fails
  closed.
- The dashboard's exit code when the audit is unavailable.

## Tasks

1. Add fixtures A and D to `status-smoke.sh`, fixture C to
   `review-gate-smoke.sh` and `waiver-smoke.sh`, and write
   `checkpoint-smoke.sh` with fixture B; run each against the unchanged
   scripts and record the failures.
2. `status.sh` `cmd_dashboard`: `|| true` on the last-activity pipeline;
   capture `audit_rc` and print the `UNAVAILABLE` line.
3. `checkpoint.sh` `cmd_prune`: `if … fi` for the reviews message.
4. `review-gate.sh` and `waiver.sh` `cmd_audit`: `die` on a missing plans
   directory.
5. Make `checkpoint-smoke.sh` executable in the index and add it to
   `suites` in `repo-smoke.sh`.
6. Update `skills/mstack-status/SKILL.md` and `CHANGELOG.md`.
7. Run Verification from Git Bash.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/checkpoint-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [cmd] `bash -n skills/mstack-run/scripts/status.sh && bash -n skills/mstack-run/scripts/checkpoint.sh && bash -n skills/mstack-run/scripts/review-gate.sh && bash -n skills/mstack-run/scripts/waiver.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/status.sh skills/mstack-run/scripts/checkpoint.sh skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/waiver.sh skills/mstack-run/scripts/status-smoke.sh skills/mstack-run/scripts/checkpoint-smoke.sh skills/mstack-run/scripts/review-gate-smoke.sh skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `grep -q 'checkpoint-smoke' skills/mstack-run/scripts/repo-smoke.sh`
- [cmd] `! grep -nF 'audit 2>/dev/null || true' skills/mstack-run/scripts/status.sh`
- [cmd] `! grep -nF 'plans_dir 2>/dev/null)" || exit 0' skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/waiver.sh`
- [cmd] `grep -q 'UNAVAILABLE' skills/mstack-status/SKILL.md`

## Eng Review (2026-12-13)

### Decision ledger

No decisions needed: every finding had one clear fix.

Corrections applied (native outside review, no `codex` on this machine;
probes ran in a throwaway clone with plan 107's working-tree changes copied
over, Git Bash):

- The Requirements, Design, Tasks and Verification still described the
  original eleven-item sweep; only the 2026-07-31 triage amendment at the
  bottom narrowed it to five, so a worker reading top-down would have built
  the dropped items (`kv_get`, `EXIT_STALE_SEAM`, dedup, `pre-dirty`, a
  `misc-scripts-smoke.sh`). Rewritten to the readiness format around the
  surviving items, both amendments folded in (High).
- Every item cited line numbers (`status.sh:172`, `:166`, `:240`,
  `checkpoint.sh:98`, `health-reach.sh:155`) that plan 107's rewrite of
  `status.sh` moved; functions named instead (High).
- The `health-reach.sh` exact match already landed in `7fbedec`; dropped
  (Medium).
- The `status.sh` crash premise changed under plan 107: today it fires only
  when no done plan has a `completed:` date (any dated plan hides it), not
  when one lacks it. Fixture A states the real trigger (Medium).
- The wrong-cwd audit fix had no defined behaviour; it is now an `error:`
  and exit 1, applied to `waiver.sh`'s identical guard too so a direct call
  cannot stay silent (Medium).
- The audit-capture fix said "branch on the exit code" without saying what
  to print or how exit 27 and an informational exit-0 listing are kept;
  defined, with the dashboard's exit code left alone (Medium).
- `blocked-by: [101]` is satisfied (101 is done, archived in `0697bd7`);
  the plan now builds on plan 107's `status.sh`, `review-gate.sh` and
  `waiver.sh`, so it is blocked by 107 instead (Low).
- The plan listed `lib.sh` under files to change; it no longer touches it.
  `json_get` and the `EXIT_HEALTH_INTERNAL` comment belong to plan 064
  alone (Low).

Failing today, measured as in Requirements: fixture A gives rc 1 with 0
bytes on stdout and stderr (control with one dated done plan: rc 0);
fixture B gives rc 1 after `pruned 0 old checkpoints` (control without
`.mstack/reviews/`: rc 0); fixture C gives rc 0 with no output; fixture D
gives an audit rc 1 with `waivers contains a reserved record separator` on
stderr while the dashboard exits 0 with no audit section.

Overlap with other pending plans: 064 owns `lib.sh` and `health-check.sh`;
none shared. 107 owns the `plan_records` reads in `status.sh`,
`review-gate.sh` and `waiver.sh` and the `status-smoke.sh` suite; this plan
lands after it and adds cases without changing its pinned output. 054 edits
`pick-next.sh` (`status.sh`'s Next-ready branch reads its exit code but 054
does not edit `status.sh`). 074 also adds a suite to `repo-smoke.sh`'s
`suites` array; each plan owns its own entry, and a merge keeps both. 073
and 103 share no files (103 edits Step 9 of `skills/mstack-run/SKILL.md`
and `prune.sh`'s smoke, not `checkpoint.sh prune`).

Checked with no finding: no hook or skill depends on `review-gate.sh audit`
exiting 0 without a plans directory; `/mstack-run` reads nothing from
`checkpoint.sh prune` but its exit status.

Approval readiness: PASS.

### What already exists

- `status-smoke.sh` (plan 107) has `new_repo`, `plan` and `fixture_commit`
  helpers and already pins the dashboard with an audit offender.
- `lib.sh`'s `die` prints `error: …` and exits 1.
- `script-mode-smoke.sh` fails any tracked script not committed 100755.

## Implementation Notes

New cases run against the unchanged scripts first (Git Bash, 2026-12-13):

- Fixture A (`status-smoke.sh`): the suite stopped with rc 1 right after
  `ok: a stuck backlog shows the picker count line`, with no message: the
  undated-fixture `status.sh dashboard` exited 1 with empty output.
- Fixture B (`checkpoint-smoke.sh`): `FAIL: prune with an empty reviews
  directory exits 0: exit 1, expected 0: pruned 0 old checkpoints`.
- Fixture C (`review-gate-smoke.sh`): `FAIL: audit without a plans directory
  (exit 0)` with empty stdout and stderr. The same command against
  `waiver.sh audit`: rc 0, 0 bytes stdout, 0 bytes stderr.
- Fixture D (`status-smoke.sh`, run with only the last-activity fix
  applied): `review-gate.sh audit` exited 1 with `waivers contains a reserved
  record separator`, and the dashboard exited 0 with no `UNAVAILABLE` line
  and no audit section.

The `die` message is `error: audit: no plans directory (docs/plans/ or
plans/) under <root>`. The Verification `shellcheck` line, run as written,
reports SC1091 (info) for every script that sources `lib.sh`, because `lib.sh`
is not one of its inputs; that holds at HEAD too. With `-x`, or with `lib.sh`
added as an input, the same eight files are clean.

**Commit:** `e725d57` - `fix(scripts): small-script correctness sweep with smoke coverage`
