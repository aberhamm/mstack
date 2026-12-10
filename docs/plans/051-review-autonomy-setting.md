---
id: 051
title: add a review autonomy setting so backlog clearing is not interactive
status: blocked
blocked-by: []
priority: 30
goal: pipeline-hardening
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-07-29
qa: automated
reviews:
  - type=eng verdict=changes-requested date=2026-11-11 by=mstack-review
---

## Plain-English Summary

Plan reviews used to stop and ask a separate question for every finding, which
made clearing a backlog of reviews slow even when the answers were obvious. This
plan adds one setting that chooses how reviews present their decisions: one at
a time, grouped, or decided automatically with a full written record of each
choice. Unknown values fall back to the most careful mode, and no mode ever lets
a review approve a plan on its own authority.

**What changes in the code:** The project settings tool learns a new review
setting with three allowed values and a safe fallback. The plan checker's review
step and the code-review skill read it to decide how to present findings. A test
covers the fallback, and the project guide documents the modes and the fact that
the external review skills can only honor it where mstack controls the prompt.

## Requirements

`plan-eng-review` hard-codes one AskUserQuestion per finding plus a STOP after
each of its four sections. That is right when shaping something and is the main
tax when clearing a backlog.

Measured across one session: the interactive first two reviews versus the
batched last two showed a **~3x time difference with nil quality difference**.
The batched mode was adopted mid-session on instruction and nothing got worse.

**Acceptance criteria**

- [ ] `review.autonomy` in `.mstack/config.json` accepts exactly
      `interactive | batched | auto`.
- [ ] `interactive` (default) preserves today's behavior **byte for byte** — a
      user who sets nothing sees no change.
- [ ] `batched` presents all of a section's findings in one decision point.
- [ ] `auto` decides using stated principles and **reports every decision it
      made**, with enough detail to reverse any one of them.
- [ ] Unknown or malformed values fall back to `interactive` with a warning —
      the most conservative mode, never the most autonomous. A typo must not
      silently grant autonomy.
- [ ] `auto` never self-clears a review gate. Recording a verdict stays with the
      named review skills (plan 035); this setting governs how findings are
      *presented*, never who may approve.

## Design

The reach limit must be stated plainly rather than discovered later:
`plan-eng-review` is a **gstack** skill outside this repo. mstack can set this
key and honor it in **mstack's own** review paths (`mstack-plan-doctor` Step 5
orchestration, `mstack-code-review`), but it cannot change gstack's interaction
policy. Full effect on `plan-eng-review` needs an upstream change there.

So this plan delivers: the config key, the semantics, mstack-side enforcement,
and a documented contract gstack can adopt. It does **not** claim to make
`plan-eng-review` batched.

`auto` reuses the decision principles already written in plan-doctor's built-in
auto-decision framework (mechanical / taste / user-challenge). A
**user-challenge** class decision is never auto-decided even under `auto` —
scope changes, architectural bets, and anything one-way still stop and ask.

**Files expected to change:**

- `skills/mstack-run/scripts/config.sh`: validate and expose `review.autonomy`.
- `skills/mstack-plan-doctor/SKILL.md`: honor it in Step 5 orchestration.
- `skills/mstack-code-review/SKILL.md`: honor it.
- `skills/mstack-run/scripts/config-smoke.sh`: new or extended; covers the
  invalid-value fallback.
- `AGENTS.md`: document the three modes and the gstack reach limit.

**Out of scope:** modifying gstack skills; auto-deciding user-challenge
decisions; anything that records or clears a review verdict.

## Tasks

1. Add validation and a defaulting accessor to `config.sh`.
2. Honor the mode in plan-doctor Step 5 and mstack-code-review.
3. Smoke-test the three modes plus the invalid-value fallback.
4. Document the modes and the reach limit.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/config.sh show`
- [cmd] `grep -q "review.autonomy" skills/mstack-run/scripts/config.sh`
- [cmd] `grep -q "review.autonomy" AGENTS.md`
- [assert] `grep -c "interactive" skills/mstack-run/scripts/config.sh`
- [manual] confirm an invalid value warns and falls back to interactive

## Eng review findings (2026-11-11) — changes requested

Recorded verdict: `eng changes-requested`. The guardrails in AC5/AC6 (typo falls
back to the most conservative mode; `auto` never records or clears a verdict)
are right. The plan's baseline moved underneath it.

1. **[P1] The "today's behavior" premise is stale, and AC2 is now
   self-contradictory.** Since `4b1f1b5` (2026-08-31) mstack already batches
   review decisions: `review.question_batch_size` (1-3, default 3) is validated
   in `skills/mstack-run/scripts/config.sh` (`cmd_set`, the
   `review.question_batch_size)` case), and `mstack-plan-doctor` Step 5 injects
   a "Review-question batching (mstack policy)" block into every review
   invocation that supersedes one-question-at-a-time pacing. So `interactive`
   cannot both mean "one AskUserQuestion per finding" (Requirements) and
   "today's behavior byte for byte" (AC2): today's default is batches of up to
   3. Decide: does `review.autonomy` subsume `question_batch_size`
   (`interactive` = batch size 1, `batched` = today's default), sit beside it
   with an explicit precedence rule, or is only `auto` still needed? Two
   un-ordered knobs governing the same pacing is the outcome to avoid.
2. **[P2] Verification does not run the test the plan requires.** The plan
   creates `config-smoke.sh` but no Verification check runs it; the three
   greps pass on any string match (`grep -c "interactive" config.sh` proves
   nothing about fallback), so testability caps at 5/10. Add
   `bash skills/mstack-run/scripts/config-smoke.sh` and a fallback assertion.
   Note `config.sh set` already rejects invalid values at write time (the
   pattern above); AC5's warn-and-fall-back must therefore specify the READ
   path (a hand-edited or garbled config), mirroring `rule_enabled`/
   `rule_mode_line` in `lib.sh`, including a printed mode line so a fallback is
   legible (plan 045 doctrine).
3. **[P2] `auto` has no defined consumer in mstack-code-review.** The plan
   lists `skills/mstack-code-review/SKILL.md` as honoring the mode but never
   says which decision points there are interactive today, so the worker has
   to guess what "batched" or "auto" changes in that skill. Its frontmatter
   `allowed-tools` carries no AskUserQuestion and the skill asks no review
   questions today, so there may be nothing for the setting to govern there.
   Name the decision points, or drop code-review from scope.
4. **[P2] `auto` inherits a framework that does not report everything.** The
   Design reuses plan-doctor's built-in auto-decision framework, whose
   Mechanical class is "applied without reporting". AC4 requires `auto` to
   report EVERY decision. State that under `review.autonomy=auto` mechanical
   decisions are reported too, or AC4 is unmet by construction.
