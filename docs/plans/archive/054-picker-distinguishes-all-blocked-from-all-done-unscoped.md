---
id: 054
title: Picker distinguishes all-blocked from all-done in unscoped mode
status: done
blocked-by: [057, 074]
priority: 21
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-30
completed: 2026-12-13
reviewed: false
qa: automated
reviews:
  - type=eng verdict=approved date=2026-07-30 by=mstack-plan-doctor
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

When the plan picker finds nothing it can start, it has two answers: "all
plans done" (exit 10), which makes `/mstack-run` print `Backlog clear.`,
run the final validation and send the success notification, or "blocked"
(exit 12), which stops the run with the reason. Today it only answers
"blocked" for one case: a scoped run whose plans wait on a plan outside the
scope. Every other stuck backlog reads as finished. A backlog of one plan
awaiting an engineering review and one plan waiting on it says "all plans
done"; so does a plan whose dependency failed, a plan left `in-progress` by
a crashed session, and a scoped run whose only plan a readiness gate just
set to `blocked`. The run then reports success over work that never
happened. A plan skipped because it awaits review also leaves no trace on
the picker's output. The outcome: the picker exits 10 only when every plan
it considers is done, failed or skipped; any other no-pick exits 12 with a
count of why each remaining plan cannot run and one line per plan naming it
and its reason, and `/mstack-run` and the status dashboard both report that
instead of success.

**What changes in the code:** `pick-next.sh`, after its candidate loop
picks nothing, classifies every remaining not-done plan as
dependency-blocked, review-gated, status-blocked or retry-capped (the cap
plan 074 adds), prints the counts and labelled plan lines to stderr and
exits 12, keeping exit 10 for a backlog with nothing left; it notes each
review-gated skip on stderr when it does pick. `lib.sh` gains
`format_plan_label` (moved from `status.sh`). `mstack-run`'s `SKILL.md`
documents the new exit 12 and the missing exit 15, and drops the "Skipped
plans" prose no code path triggers. `status.sh`'s Next-ready line shows the
picker's count line.

**Out of scope:** the wording of exits 11, 13, 14 and 15 and the scoped
out-of-scope-dependency message; marking dependents of a failed plan
`blocked`; what Step 8 does on exit 10; the retry cap itself (plan 074);
plans-dir resolution (plan 056, skipped).

## Requirements

Who hits it: every unscoped `/mstack-run` loop (`/goal all pending mstack
plans are done or failed`) that ends with any plan still waiting, and every
scoped loop whose remaining plans are gated, held or behind a failed
in-scope plan. Measured 2026-12-13 in a throwaway clone of this repository
with plan 107's working-tree files copied over, Git Bash; each fixture is a
fresh git repo whose `docs/plans/` holds only the plans listed:

| Fixture | Today | After this plan |
|---|---|---|
| A. 060 `pending`, `needs-review: eng`; 061 `pending`, `blocked-by: [060]`; unscoped | stderr `all plans done`, rc 10; `status.sh` prints `Next ready:  none (all pending plans are blocked or awaiting review)` | rc 12; stderr first line `nothing to pick: 1 dependency-blocked, 1 review-gated, 0 status-blocked, 0 retry-capped`; dashboard prints `Next ready:  none (nothing to pick: 1 dependency-blocked, 1 review-gated, 0 status-blocked, 0 retry-capped)` |
| B. 001 `status: blocked`; scope `1` | stderr `all scoped plans done`, rc 10 | rc 12, `1 status-blocked` |
| C. 001 `failed`; 002 `pending`, `blocked-by: [001]`; unscoped | `all plans done`, rc 10 | rc 12; 002's line names `001: root (failed)` |
| D. 001 `skipped`; 002 `done`; unscoped | `all plans done`, rc 10 | unchanged |
| E. 070 `pending`, `needs-review: eng`; 071 `pending`, `needs-review: none`; unscoped | picks 071, stderr empty (0 bytes) | picks 071, stderr is one note naming 070 |

Why: in `pick-next.sh` the only exit-12 logic is the block under
`[ -n "$SCOPE_FILTER" ]` at the end of the script, and it counts only
`pending`/`in-progress` scoped plans whose unmet dependency is out of
scope. Everything else falls through to `all plans done` or `all scoped
plans done`. The candidate loop's `needs-review` filter is a bare
`continue`. `pick-next-smoke.sh` pins both defects as characterization
cases 5 and 15, each saying "plan 054 must flip this".

Consequences beyond the picker: `mstack-run`'s Step 2 `case` sends exit 10
to the final validation pass, the simplify pass, the completion
notification and `Backlog clear.`, so a stuck loop ends as a success and,
once plan 073 lands, sends the `clear` notification (073 maps exit 12 to
`blocked` and exit 10 to `clear`). `status.sh` carries a workaround for
this bug in `cmd_dashboard`'s picker `case` (exit 10 with its own `pending`
count above zero), added in 1840708.

Bucket names follow the candidate loop's filter order, so a plan's bucket
names the first filter that rejected it: status, `needs-review`, the retry
cap, dependencies. Terminal statuses are `done`, `failed` and `skipped`;
any other status that is not `pending` (`blocked`, `in-progress`, a typo)
is status-blocked.

**Acceptance criteria**

- [ ] Fixture A, unscoped: `pick-next.sh` exits 12 with empty stdout; the
      first stderr line is exactly `nothing to pick: 1 dependency-blocked, 1
      review-gated, 0 status-blocked, 0 retry-capped`, followed by
      `  061: blocked on the gated plan - waits on 060: review-gated, cannot be
      picked (pending)` and `  060: review-gated, cannot be picked -
      needs-review: eng` (the titles are `pick-next-smoke.sh` case 5's).
- [ ] A plan matching several buckets counts once, in the first bucket in
      filter order: a `pending` plan with `needs-review: eng` and an unmet
      dependency counts as review-gated only.
- [ ] Fixture C: exit 12, and 002's line reads `  002: dependent - waits on
      001: root (failed)`. A dependency with no plan file reads `waits on
      <goal>:<id> (no such plan)`, with `<goal>:` omitted when the
      dependency's goal is empty.
- [ ] Unscoped, only `status: blocked` and `status: in-progress` plans
      beside done ones: exit 12, `2 status-blocked`, each line ending
      `status: blocked` or `status: in-progress`.
- [ ] A `pending` plan with `needs-review: none`, no unmet dependency and
      `attempts:` at or above plan 074's `retry_cap`: exit 12,
      `1 retry-capped`, the line ending `attempts: <n>, cap <cap>`.
- [ ] Fixture D, a `done`-only backlog and an empty `docs/plans/` still exit
      10 with `all plans done` on stderr.
- [ ] Fixture B, scoped: exit 12 with the same count line, not `all scoped
      plans done`. A scope whose plans are all `done`, `failed` or
      `skipped` still exits 10 with `all scoped plans done`.
- [ ] Scoped, a plan blocked by an out-of-scope dependency: unchanged, exit
      12 with `<N> scoped plans blocked by out-of-scope deps: <deps>` as the
      only stderr line (`pick-next-smoke.sh` cases 4 and 9 pass unedited).
- [ ] With `--goal`, only plans in that goal are classified.
- [ ] Fixture E: exit 0, stdout is 071's path, stderr is exactly
      `070: awaiting eng review - skipped, needs-review: eng` (case 15's
      titles). A gated plan outside the scope or goal prints no note. When
      nothing is picked, no skip note prints; the classification lists
      gated plans instead, so the count line is always stderr's first line.
- [ ] Labels come from the one `plan_records` read (`title` added to its key
      list) through `format_plan_label`, with no subprocess per plan:
      `status-smoke.sh`'s five-plan versus sixty-plan fork-count comparison
      for `pick-next.sh` still passes.
- [ ] `status.sh` on fixture A prints `  Next ready:  none (nothing to pick:
      1 dependency-blocked, 1 review-gated, 0 status-blocked, 0
      retry-capped)`; `cmd_dashboard` no longer carries the exit-10
      `pending -gt 0` workaround or its "plan 054 fixes" comment.
- [ ] `format_plan_label` is defined once, in `lib.sh`; `status.sh` keeps
      calling it and its dashboard output is unchanged
      (`status-smoke.sh` passes).
- [ ] `skills/mstack-run/SKILL.md` Step 2: the exit table's 12 row reads as
      "nothing pickable, backlog not done" for scoped and unscoped runs and
      says it never reaches `Backlog clear.` or the completion
      notification; the table gains a 15 row (goal not found) and the
      `case` a `15)` arm that prints `[mstack] ERROR: $PICKER_STDERR` and
      exits the iteration; the `12)` arm's comment covers both modes and
      keeps printing `[mstack] ERROR: $PICKER_STDERR` (and plan 073's
      `notify.sh blocked` call, if landed).
- [ ] The "Skipped plans (blocked by failed dependencies)" paragraph and its
      code block in `SKILL.md`'s "Parse the result" section, and the
      `SKIPPED: blocked by failed plan` line in
      `references/progress-format.md`, are deleted. Dependents of a failed
      plan stay `pending` and show in the exit-12 diagnosis.
- [ ] `README.md`'s picker exit table: the 12 row's meaning covers review
      gates, held statuses, failed dependencies and the retry cap, not only
      "unfinished dependencies".
- [ ] `pick-next-smoke.sh` cases 5 and 15 assert the new behavior, with no
      remaining "plan 054 must" characterization text.

Already landed, dropped from scope:

- README's picker table rows for exit 15 and the resolver table for 21/22
  (289446e, plan 072). The SKILL.md table still lacks 15 (above). Exit 22
  is never a picker exit: `pick-next.sh` maps `EXIT_REF_NOT_FOUND` to 11.
- `status.sh` asking the picker instead of reimplementing it, so it agrees
  on priority order and goal-qualified dependencies (1840708), with the
  priority case pinned by `status-smoke.sh` (9223bdb).
- Single-line rendering of exit 13/14 stderr on the dashboard: `status.sh`
  joins stderr lines with `; ` (1840708). This plan does not change 13/14
  output, and neither message uses plan labels.

## Design

**Classification.** In `pick-next.sh`, add `title` to the `plan_records`
key list and a `titles` array beside `statuses`. After the candidate loop
picks nothing and the `--goal` existence check passes:

1. Scoped runs keep the existing out-of-scope-dependency block first,
   unchanged; if it counts any plan it prints its message and exits 12.
2. Otherwise a new function, `report_unpickable`, walks every row that
   passes `in_scope` and the goal filter and whose status is not `done`,
   `failed` or `skipped`, and assigns the first matching bucket:
   status-blocked (status is not `pending`), review-gated (`needs-review`
   set and not `none`), retry-capped (`attempts` an integer at or above
   the cap 074 computes once per run), dependency-blocked (a token in
   `deps_by_row` absent from `DONE_IDS`; the line names the first one).
   A comment above the function states the order and that a plan counts
   once.
3. Zero plans classified: print `all plans done` or `all scoped plans done`
   as today and exit 10. Otherwise print the count line, then one line per
   plan in bucket order and then file order: two spaces, the plan's label,
   ` - `, the reason (`waits on <label> (<status>)`, `needs-review:
   <value>`, `status: <value>`, `attempts: <n>, cap <cap>`). Exit 12.

A dependency's label comes from a linear scan of the in-memory rows for the
matching goal and normalized id (no associative arrays, so bash 3.2 still
runs it). A pending plan that passes every filter is picked, so every row
the function visits lands in a bucket.

**Skip note.** Move the `needs-review` check in the candidate loop below the
scope and goal filters, and append `<label> - skipped, needs-review:
<value>` to a buffer instead of a bare `continue`. Print the buffer to
stderr only before `exit "$EXIT_PLAN_FOUND"`.

**Labels.** Move `format_plan_label` from `status.sh` to `lib.sh` unchanged;
`status.sh` and `pick-next.sh` both call it. It sets a variable by name, so
it costs no subshell.

**`status.sh`.** In `cmd_dashboard`'s picker `case`, the `EXIT_ALL_DONE` arm
becomes `next_note="none (all plans done)"`, deleting the `pending -gt 0`
branch and its comment: after this plan, exit 10 with pending plans happens
only when an explicit `PLANS_DIR` sends the picker to another directory, and
the note then reports that directory's answer, as the exit-0 arm already
does. The `EXIT_ALL_BLOCKED` arm shows `none (<first stderr line>)`, taken
from `picker_err` up to its first `; `.

**`SKILL.md`, Step 2.** Table rows 12 and 15 and `case` arms 12 and 15 as in
the criteria. 12 still ends the iteration without the final validation pass:
that pass checks a finished backlog, and a scoped exit 12 already skips it.
In the "Parse the result" section, delete the "Skipped plans" paragraph and
code block. In `references/progress-format.md`, delete the `SKIPPED:` line.
Update `pick-next.sh`'s header comment to name exits 10 and 12.

**Tests.**

- `pick-next-smoke.sh` case 5: flip to fixture A's expected exit, count
  line and two plan lines. Write it first and run it against the unchanged
  script; it must fail.
- Case 15: flip to require fixture E's exact note.
- New cases: fixture C (failed dependency named); blocked plus in-progress
  only (status-blocked 2); a plan both gated and dependency-blocked
  (review-gated only); `attempts: 3` with no config (retry-capped 1, cap
  3); fixture D (exit 10, the control that keeps terminal statuses out:
  without it, counting `skipped` passes every other case); fixture B
  scoped; a scoped pick with a gated out-of-scope plan (no note); `--goal`
  with a gated plan in another goal (exit 10).
- `status-smoke.sh`: a fixture-A repository whose dashboard prints the
  expected `Next ready:` line.

**Files expected to change:**

- `skills/mstack-run/scripts/pick-next.sh`: `title` key, `report_unpickable`,
  skip-note buffer, header comment.
- `skills/mstack-run/scripts/lib.sh`: `format_plan_label` moved in.
- `skills/mstack-run/scripts/status.sh`: `format_plan_label` removed;
  `cmd_dashboard` picker `case` arms for exits 10 and 12.
- `skills/mstack-run/scripts/pick-next-smoke.sh`: cases 5 and 15 and the
  new cases.
- `skills/mstack-run/scripts/status-smoke.sh`: the blocked-dashboard case.
- `skills/mstack-run/SKILL.md`: Step 2 table and `case`; "Parse the result"
  "Skipped plans" block.
- `skills/mstack-run/references/progress-format.md`: the `SKIPPED:` line.
- `README.md`: picker exit table, row 12.
- `CHANGELOG.md`: Unreleased, Fixed.

**Out of scope:**

- Exit 11, 13, 14 and 15 messages, and the scoped out-of-scope-dependency
  message.
- Writing `status: blocked` on dependents of a failed plan.
- Running the final validation pass on exit 12.
- The `attempts` field, `retry_cap` and the cap skip itself (plan 074).
- Showing a Next-ready line when no plan is `pending`.
- Plans-dir resolution (plan 056, skipped).

Testing approach: unit-only

## Tasks

1. Flip `pick-next-smoke.sh` case 5 to fixture A's expectations; run it
   against the unchanged `pick-next.sh` and record the failure.
2. Move `format_plan_label` to `lib.sh`; add `title` to `pick-next.sh`'s
   `plan_records` read.
3. Add `report_unpickable` and the exit-10/12 decision after the scoped
   out-of-scope block; update the header comment.
4. Move the `needs-review` filter below the scope and goal filters and
   buffer its skip note.
5. Flip case 15 and add the new `pick-next-smoke.sh` cases and the
   `status-smoke.sh` case; update `status.sh`'s picker `case`.
6. Update `SKILL.md` Step 2, delete the "Skipped plans" block and the
   `progress-format.md` line, update `README.md` row 12 and `CHANGELOG.md`.
7. Run Verification from Git Bash.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/pick-next-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `bash -n skills/mstack-run/scripts/pick-next.sh && bash -n skills/mstack-run/scripts/status.sh && bash -n skills/mstack-run/scripts/lib.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/pick-next.sh skills/mstack-run/scripts/status.sh skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/pick-next-smoke.sh skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `! grep -n 'plan 054' skills/mstack-run/scripts/pick-next-smoke.sh skills/mstack-run/scripts/status.sh`
- [cmd] `! grep -n 'SKIPPED: blocked by failed plan' skills/mstack-run/SKILL.md skills/mstack-run/references/progress-format.md`
- [cmd] `grep -q '^| 15 |' skills/mstack-run/SKILL.md && grep -qE '^ *15\)' skills/mstack-run/SKILL.md`
- [cmd] `grep -q '^format_plan_label()' skills/mstack-run/scripts/lib.sh && ! grep -q '^format_plan_label()' skills/mstack-run/scripts/status.sh`

## Eng Review (2026-12-13)

### Decision ledger

- Retry-capped plans: 074 adds the `attempts` field, `retry_cap` and a
  silent cap skip, and hands the no-pick count to this plan. Counting them
  needs 074's code, so this plan now waits on 074 (`blocked-by`) rather than
  naming a helper that does not exist. 054 keeps priority 21; it runs after
  073 and 074 either way.
- Scoped runs: the old criterion "scoped behavior unchanged" kept fixture
  B's false `all scoped plans done`, and the Step 3b readiness gate, JIT
  seam re-validation and the approved-but-uncommitted gate all set a plan
  `status: blocked`, which makes that state routine in a scoped loop. Scoped
  mode now gets the same
  classification after its unchanged out-of-scope message.
- `status.sh`'s exit-10 workaround is deleted rather than kept as a guard:
  after this plan it fires only under an explicit `PLANS_DIR`, where the
  dashboard already shows the other directory's pick.

Corrections applied (native outside review, no `codex` on this machine;
probes ran in a throwaway clone with 107's working tree, Git Bash):

- No Plain-English Summary, `**What changes in the code:**` paragraph or
  top-level out-of-scope line; line numbers throughout had drifted after
  107 rewrote `pick-next.sh`. Rewritten to the readiness format, anchored on
  107's code (the candidate loop, the scoped block, `plan_records`) (High).
- The design classified every plan "not `done`/`failed`", which counts the
  backlog's `skipped` plans as blocked; terminal is now done, failed or
  skipped, with fixture D as the control (High).
- Calling `plan_label` per plan would rescan every plan file per label,
  undoing 107 and failing `status-smoke.sh`'s fork-count comparison; labels
  come from the single read via `format_plan_label` (High).
- The skip note printed during the loop would come first on stderr and
  become the dashboard's Next-ready text; it now prints only on a pick, and
  is filtered by scope and goal (Medium).
- The unused "Skipped plans" prose (no code path finds a failed
  dependency) is deleted here, as earlier reviews assigned (Medium).
- The status-dashboard criteria for priority order, goal-qualified deps and
  13/14 rendering already hold (1840708, 9223bdb); replaced with the one
  that fails today, fixture A's dashboard line (Medium).
- README rows 15 and 21/22 landed in 289446e; only README row 12 and the
  SKILL.md 15 row remain. Verification used `/Users/matthew/dev/...` paths
  and smoke suites unrelated to the picker; now repo-relative and the
  picker's and dashboard's suites (Low).
- The two amendment sections are folded into the body (Low).

Failing today, measured as in Requirements: fixture A gives rc 10 with
`all plans done`, fixture B rc 10 with `all scoped plans done`, fixture C
and D rc 10, and fixture E 0 bytes of stderr.

Overlap with other pending plans: 073 adds a `notify.sh blocked` call to
Step 2's `12)` arm and lands first; this plan rewords that arm's comment
and keeps the call. 074 adds `attempts`, `retry_cap` and the cap skip to
`pick-next.sh` and `lib.sh` and lands first; this plan owns the no-pick
count and the "Skipped plans" deletion. 068 edits `status.sh`'s
`cmd_dashboard` last-activity code and appends `status-smoke.sh` cases;
this plan owns the picker `case` arms and `format_plan_label`, and a merge
keeps both suites' new cases (068's note that 054 does not edit `status.sh`
is now out of date). 064 edits `lib.sh`'s `json_get` only. 103 adds a step
to `SKILL.md`'s Step 7a, not Step 2 or "Parse the result".

Approval readiness: PASS.

### What already exists

- The scoped out-of-scope-dependency block and its stderr message, kept as
  the first scoped check.
- `deps_by_row`, `DONE_IDS` and the parsed rows from the one
  `plan_records` read, which the classification reuses.
- `format_plan_label` in `status.sh`, which formats a label from fields
  already read.
- `pick-next-smoke.sh`'s `new_repo`, `plan` and `run_pick` helpers, and
  characterization cases 5 and 15 written to be flipped by this plan.

## Implementation Notes

When `pick-next.sh` picks nothing, a new `report_unpickable` function sorts
each remaining in-scope, in-goal plan that is not done, failed or skipped into
one bucket (status-blocked, review-gated, retry-capped or dependency-blocked),
checked in the candidate loop's filter order. It then exits 12 with a count
line and one labelled line per plan, so exit 10 now only means every plan is
done, failed or skipped. The scoped out-of-scope-dependency message is
unchanged. Plans skipped for review are noted on stderr only when another plan
is picked. `format_plan_label` moved unchanged from `status.sh` to `lib.sh`,
and pick-next reads titles from its single existing `plan_records` call. The
dashboard drops its exit-10 workaround and shows the picker's count line on
exit 12. SKILL.md gains the new exit-12 meaning, a row and case arm for exit
15, and loses the unused "Skipped plans" block. No deviations from Design.

Independent review (Claude Opus 5.5): approved, no findings at confidence 7+.
It ran the full `repo-smoke.sh` under WSL (25 suites passed) and noted that
068's `blocked-by: [107]` resolves to "no such plan" under `--goal
audit-remediation-roadmap`, because the done plan 107 is in another goal: a
backlog-data issue the old picker hid.

**Files changed:**

- `skills/mstack-run/scripts/pick-next.sh` (modified)
- `skills/mstack-run/scripts/lib.sh` (modified)
- `skills/mstack-run/scripts/status.sh` (modified)
- `skills/mstack-run/scripts/pick-next-smoke.sh` (modified)
- `skills/mstack-run/scripts/status-smoke.sh` (modified)
- `skills/mstack-run/SKILL.md` (modified)
- `skills/mstack-run/references/progress-format.md` (modified)
- `README.md` (modified)
- `CHANGELOG.md` (modified)

**Commit:** `600fef9` - `fix(pick-next): report stuck plans instead of claiming all done`
