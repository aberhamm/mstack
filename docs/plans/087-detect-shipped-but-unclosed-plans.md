---
id: 087
title: detect plans whose work shipped but whose status never closed
status: blocked
blocked-by: []
priority: 34
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-07-31
qa: automated
reviews:
  - type=eng verdict=changes-requested date=2026-11-11 by=mstack-review
---

## Plain-English Summary

Sometimes the work for a plan gets finished and committed, but the plan is never
marked finished, so the automatic runner keeps offering it as the next job and
a worker wastes a run on work that is already done. This plan adds a read-only
check that notices when a waiting plan's own success checks already pass, warns
about it on the status screen, and makes the runner stop and report such a plan
instead of working on it. It never marks anything finished by itself.

**What changes in the code:** The existing plan-check probe gains a mode that
answers "does this waiting plan already look satisfied?", with a cautious
default of "can't tell" whenever any check can't be safely run. The status
screen shows a warning line for satisfied plans, and the runner refuses to start
one. A test suite covers the satisfied, not-satisfied and can't-tell cases.

## Requirements

A plan can be fully implemented — code shipped, committed, verification passing
— and still sit at `status: pending` forever, because the completion bookkeeping
(Step 7a: the `status: done` write, the archive, the tag) never ran. Nothing in
mstack detects this. The picker selects on `status: pending` alone, so the next
unscoped run hands a worker a plan with nothing left to do, and that worker
either re-implements shipped work or thrashes trying to find something to change.

**This is an observed failure, not a hypothetical.** Plans 045, 046, and 047 in
this repository are all in exactly this state right now: every acceptance
criterion verified passing, shipped code present (`review-gate.sh plan-authored`,
`verify-lint.sh probe`, `health-reach.sh` + its smoke suite), commits landed
(`ba4e5b3`, `2c889da`, `56020fe`) — and all three still read `status: pending`.
They are the picker's first three picks. It happened three times in one backlog
and no plan in the backlog covers it.

Plan 075 (stranded state self-healing) covers three adjacent stranding modes:
a plan blocked by a dependency that later succeeded, a plan left `in-progress`
by a crash, and a stale hook aborting a run. It does NOT cover "the work is
done and the plan file doesn't know." That is a distinct mode with a distinct
detector.

**Acceptance criteria:**

- [ ] A deterministic check reports, for each `pending` plan, whether that
      plan's own `## Verification` executable checks ALL already pass against
      the current tree — i.e. the plan appears already satisfied.
- [ ] The check is READ-ONLY. It never edits frontmatter, never marks anything
      done, never archives, never tags. Closing a plan stays Step 7a's job via
      the honest path; this only reports.
- [ ] It reuses the existing probe machinery from plan 046
      (`verify-lint.sh probe`) rather than inventing a second executor.
- [ ] `[manual]` checks are ignored (they prove nothing automatically) and a
      plan whose verification is ENTIRELY `[manual]` is reported as
      `UNDETERMINED`, never as satisfied.
- [ ] Any check that errors, times out, or cannot be probed makes the plan
      `UNDETERMINED`, never `SATISFIED`. Fail-closed: a false "already done"
      would strand real work, which is the more expensive error.
- [ ] `mstack-status` surfaces satisfied-but-pending plans as a distinct
      warning line, citing each as `NNN: Title` per the plan citation
      convention.
- [ ] `mstack-run` runs the check at startup for the plan it is about to pick
      and refuses to execute a `SATISFIED` plan, reporting it instead of
      burning an iteration on it.
- [ ] A smoke suite covers: satisfied plan detected, genuinely-pending plan not
      flagged, all-`[manual]` plan reported UNDETERMINED, erroring check
      reported UNDETERMINED.

## Design

The detector is a new subcommand rather than a new script where possible —
`verify-lint.sh` already parses a plan's Verification block and already knows
how to classify check types, so extending it keeps one parser. A plan is
`SATISFIED` only when it has at least one executable check and every executable
check exits 0.

The `mstack-run` integration is deliberately a REFUSAL, not an auto-close. An
agent that auto-marked plans done from a heuristic would be exactly the
gate-bypassing behavior AGENTS.md forbids: only the honest Step 7a path, with
its review-gate assertions, may write `status: done`. The correct response to
a satisfied-but-pending plan is to tell the human, who runs the completion path.

Note the interaction with review gates: a plan can be satisfied AND still have
an open review gate (046 is exactly this — code shipped, `assert-completable`
returns 23 because no eng verdict was ever recorded). The report must
distinguish "satisfied, gate clear, ready to close" from "satisfied, gate open,
needs a review recorded first" so the human knows which action to take.

**Files expected to change:**

- `skills/mstack-run/scripts/verify-lint.sh`: add the satisfied-check subcommand
- `skills/mstack-run/scripts/lib.sh`: exit code for the new state, if one is
  needed. **Use 35.** Codes 32/33/34 are no longer "claimed by pending plans
  045/046/047" — all three are already IN `lib.sh` (`EXIT_PLAN_SCAFFOLD=32`
  at :88, `EXIT_VERIFY_BROKEN=33` at :97, `EXIT_HEALTH_UNREACHABLE=34` at
  :109), so 35 is the next free code and there is no allocation race left to
  lose. Verify against `lib.sh` before adding; do not collide with 10-19, 20,
  21-22, 23-28, 30-34.
- `skills/mstack-status/SKILL.md`: surface the warning
- `skills/mstack-run/SKILL.md`: startup refusal for a satisfied plan
- `skills/mstack-run/scripts/verify-lint-smoke.sh`: extend with the new cases
- `AGENTS.md`: document the state and the fact that it never auto-closes

**Out of scope:** auto-closing anything; changing Step 7a; retroactively
closing 045/046/047 (do that through the honest path, separately); detecting
partially-satisfied plans, which is a judgment call this check must not make.

## Tasks

1. Read `verify-lint.sh cmd_probe` and determine whether the satisfied-check
   is a new subcommand there or a thin wrapper around it.
2. Implement the check with fail-closed UNDETERMINED semantics.
3. Add the gate-state distinction (satisfied+clear vs satisfied+gate-open) by
   calling `review-gate.sh assert-completable`.
4. Wire the `mstack-status` warning line, using `plan_label` for citations.
5. Wire the `mstack-run` startup refusal.
6. Extend `verify-lint-smoke.sh` with the four cases.
7. Document in AGENTS.md, including the explicit never-auto-closes rule.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/verify-lint.sh skills/mstack-run/scripts/lib.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/verify-lint.sh`
- [cmd] `bash skills/mstack-run/scripts/verify-lint-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/status.sh`
- [assert] `bash skills/mstack-run/scripts/verify-lint.sh --help 2>&1 | grep -c satisfied`
- [assert] `grep -c "never auto-close" AGENTS.md`
- [cmd] `grep -q "EXIT_PLAN_SATISFIED=35" skills/mstack-run/scripts/lib.sh`
- [manual] run the check against plans 045 and 047 and confirm both report SATISFIED with a clear gate, and 046 reports SATISFIED with an open eng gate

## Eng review findings (2026-11-11) — changes requested

Recorded verdict: `eng changes-requested`. The goal is right and the
never-auto-close refusal is the right shape; the detector as specified cannot
produce its own motivating result. Resolve these before re-review.

1. **[P1] AC3 + AC5 make the motivating cases unsatisfiable.** AC3 reuses
   `verify-lint.sh probe`, which classifies every check whose head is not on
   its read-only allowlist as UNPROBED (`bash` and `shellcheck` are not on it).
   AC5 makes any unprobeable check force UNDETERMINED. Measured on `35e8765`:
   045 has 7 UNPROBED checks, 046 has 1 (`bash .../verify-lint-smoke.sh`), 047
   has 1 (`bash .../health-reach-smoke.sh`). So under this design none of the
   three plans named in Requirements can ever read SATISFIED, and the
   `[manual]` acceptance check ("045 and 047 report SATISFIED") fails by
   construction. Across all 18 pending/blocked plans in the backlog, a
   fail-closed reading of the probe flags 0. Decide one of: (a) a separate,
   explicitly-scoped executor for the satisfied check that may run declared
   smoke suites (a new trust boundary; say who may run it — `mstack-status`
   is read-only and must not execute plan-supplied commands), (b) accept that
   only fully-probeable plans can be SATISFIED and rewrite Requirements and the
   manual check to match, or (c) change the signal (for example: the plan's
   declared "Files expected to change" all exist AND every probeable check
   passes, reported as LIKELY-SATISFIED, advisory only). This is an
   architectural call, not an auto-fix.
2. **[P1] "every executable check exits 0" is not "the work is done".** Plans
   routinely carry checks that pass before implementation (`bash -n` on an
   existing file, `config.sh show`, `status.sh`, `test -f` on a file the plan
   only edits). A plan whose probeable checks are all of that kind reads
   SATISFIED while none of its work exists, and AC7 then makes `mstack-run`
   refuse to execute real work. That is the "strand real work" outcome the AC5
   rationale calls the more expensive error. The design needs a
   discrimination rule (for example, require at least one check that names a
   declared new file or a post-condition that is PENDING at plan creation), or
   the `mstack-run` integration must be a warning, not a refusal. Note also
   that `verify-lint.sh` scores an `[assert]` whose expectation is not
   machine-checkable (numeric or prose tail) on exit code alone, so
   `grep -c X f` with an expected count passes on a single match.
3. **[P2] Dead verification check.** `shellcheck skills/mstack-run/scripts/verify-lint.sh`
   fails on unmodified main with SC1091 (single-file shellcheck cannot follow
   `lib.sh`; see the `shellcheck-sc1091-needs-glob-gate` learning). Use the
   canonical glob gate `shellcheck skills/mstack-run/scripts/*.sh`.
4. **[P2] Stale exit-code collision list.** Design says "do not collide with
   10-19, 20, 21-22, 23-28, 30-34"; `lib.sh` now also defines 36-40. 35 is
   still free and is reserved for this plan in `lib.sh` comments; update the
   list so the worker does not pick 36+.
5. **[P3] Stale premise.** "Plans 045, 046, and 047 ... still read
   `status: pending`" and "046 ... assert-completable returns 23" describe the
   backlog on 2026-07-31. 046/047 received eng review on 2026-11-11; re-measure
   before citing them as fixtures, or build the smoke fixtures in a temp repo
   instead of depending on live backlog state (the manual check does the
   latter wrong today). Specifics: 045 is not fully satisfied (its
   `grep -c 'What user-visible problem does this solve' skills/mstack-wrap-up/SKILL.md`
   check is PENDING on `35e8765`); 047's eng gate was open too, not "clear";
   and the claim that 045-047 are "the picker's first three picks" is false,
   since `pick-next.sh` also filters on `needs-review`/`blocked-by` and sorts by
   priority (it returns 058 on `35e8765`).
