---
id: 075
title: self-heal stranded plan states at run startup
status: skipped
blocked-by: [074]
priority: 33
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
created: 2026-07-30
qa: automated
skipped: 2026-12-13
skipped-reason: "premises do not hold: pick-next.sh never writes status: blocked, and a pending dependent of a failed plan is picked as soon as the dependency is done (throwaway-clone probe), so plan 074 alone un-strands dependents; the dependency-failed blocked state exists only as an mstack-run SKILL.md prose step that no picker output triggers, with zero instances in docs/plans or C:/_projects; the in-progress reset keys on a checkpoint plan_status of in-progress that Step 7d never writes, and an unattended reset would re-claim plans a live session is implementing; hook self-reinstall was dropped at triage 2026-07-31"
---

## Requirements

This is the record of what was asked; the Eng Review below explains why it is
skipped.

Two states were believed to need a human even though the fix looked
deterministic:

(a) A plan skipped over a failed dependency gets `status: blocked` +
`blocked-reason: dependency failed (plan <id>: <title>)` (mstack-run
SKILL.md, "Skipped plans (blocked by failed dependencies)") and stays blocked
forever even after that dependency later completes, because `pick-next.sh`
selects only `status: pending`. With plan 074 making some failures retryable,
the belief was that 074 would bring the dependency back while every dependent
stayed blocked, a one-way ratchet.

(b) A crash mid-plan leaves `status: in-progress`; mstack-run's "Crash
recovery from checkpoint" step only reports "Plan remains in-progress;
pick-next will skip to the next plan". The actual reset lives only in
plan-doctor ("reset them automatically to `status: pending`").

Triage (2026-07-31) narrowed the plan to (a), with (b) as an optional prose
ride-along. It dropped a third case, (c) self-reinstalling the pre-commit hook
when `assert-hook-installed` fails (exit 26), because refusing to run without
the enforcement barrier is the correct design. That also removed the
dependency on plan 061, leaving `blocked-by: [074]`.

**Acceptance criteria (as asked)**

- [ ] AUTO-UNBLOCK: at run startup, a blocked plan whose `blocked-reason:`
      matches the dependency-failed pattern flips to `status: pending` only if
      the named dependency is now `status: done`. Plans carrying `deferred:`
      or `deferred-reason:` (mstack-backlog's defer) are exempt.
- [ ] IN-PROGRESS RESET: mstack-run Step 1 resets a checkpoint-diagnosed
      crashed `in-progress` plan to `status: pending` instead of only
      reporting it.
- [ ] Healing writes are frontmatter-only, committed by explicit file list,
      and logged one line per healed plan as `NNN: Title`.
- [ ] No healing pass touches `status: done/failed/skipped` plans, review
      state, or `review-required`.

## Design (as asked)

A new `skills/mstack-run/scripts/heal.sh`, run from mstack-run Step 1 after
crash recovery and before pick-next (not inside pick-next.sh, which stays a
read-only selector), with a `heal-smoke.sh` suite. It would parse the
dependency id out of `blocked-reason:`, check that plan's `status: done`
(including `docs/plans/archive/`), skip deferred plans, and reset the crashed
plan id handed over from the checkpoint read.

**Out of scope (as asked):** changing pick-next.sh selection semantics;
healing `failed` plans (plan 074's retry path); auto-unblocking deferred or
environment-blocked plans; hook self-reinstall (dropped at triage).

## Eng Review (2026-12-13)

**Verdict: skipped.** None of the stranded states this plan heals arises from
the code as it is, so there is nothing for `heal.sh` to do and no regression
case that fails on today's code. Checked against 7197983 (HEAD); plan 107's
uncommitted pick-next.sh edits restructure the scan loop but do not add any
status write.

1. **(a) Dependents are never stranded by the picker.** `pick-next.sh` writes
   nothing. Its candidate loop skips a `pending` plan whose `blocked-by` ids
   are not all in `DONE_IDS` and leaves its status alone, so the plan becomes
   eligible the moment the dependency reaches `done`. A throwaway-clone probe
   (fixture plan 001 `dep`, plan 002 `child` with `blocked-by: [1]`) printed:

   ```
   == dep failed, child pending
   all plans done
   exit=10
   == dep done, child pending
   /tmp/tmp.sYxAtexPNn/r/docs/plans/002-p.md
   exit=0
   == dep done, child blocked dependency-failed
   all plans done
   exit=10
   ```

   So once plan 074 brings a retryable failure back to `pending` and it then
   completes, its dependents are picked with no healing at all. The ratchet
   exists only if something writes `status: blocked`, which is the third case
   above.
2. **(a) Nothing writes the dependency-failed state.** The only writer is the
   mstack-run SKILL.md prose block "Skipped plans (blocked by failed
   dependencies)", which fires "if pick-next finds a plan whose `blocked-by`
   includes a plan with `status: failed`". pick-next never reports such a
   plan: it prints a chosen path or a no-candidate exit. `git log -S"dependency
   failed"` (c31475f, 5a19ade, fe3e7b7) touches only SKILL.md and plan files,
   never a script. `grep -rl "blocked-reason: dependency failed"` finds no instance
   in `docs/plans/` or `docs/plans/archive/` (only plan prose: 075 and skipped
   079), and none under `C:/_projects` (`~/dev` does not exist on this
   machine). A healer for a state no code produces and no repo contains is
   dead weight.
3. **(b) The crash diagnosis it depends on never fires.** mstack-run writes the
   checkpoint only at Step 7d, "after every plan completion (success or
   failure)", the sole `checkpoint.sh write` site in the skills, and the
   mstack-checkpoint schema and automatic mode record outcomes after
   completion. A session that crashes mid-plan leaves the previous plan's
   checkpoint (`done` or `failed`), so the `plan_status == "in-progress"`
   branch in "Crash recovery from checkpoint" is unreachable and there is no
   diagnosed plan id to hand to `heal.sh`. Resetting every `in-progress` plan
   at startup instead is unsafe: the orchestrator flow claims a plan with a
   commit (7197983, "chore(plan 107): claim, in progress") while a worker
   implements it in the same checkout, and a second run would re-queue that
   live plan.
4. **Plans 102 and 104 cover none of it.** prune.sh (102) reports and removes
   `.mstack/` run-state directories and integrated worktrees; it never reads
   or writes plan frontmatter. 104 moved the plan commit hash into the archive
   commit in Step 7a; it does not touch blocked or in-progress handling.

**Findings handed elsewhere, not owned here:**

- The unscoped "all plans done" exit 10 while pending plans wait on a failed
  dependency (the first probe case) is plan 054's bug; its exit-12 diagnosis
  counts dependency-blocked plans.
- Once 054 reports dependency-blocked plans, the "Skipped plans" prose block
  (and its `SKIPPED: blocked by failed plan` line in
  `references/progress-format.md`) would finally have a trigger and would
  strand dependents for real. Deleting that block, so dependents stay
  `pending`, fits 054, which already edits the same exit-code table and case
  statement.
- Plan 074's Design says dependents of a cap-terminal failure "get the existing
  dependency-skip handling"; in practice they stay `pending` and unpicked.
  074's out-of-scope line points environment-block auto-unblocking at this
  plan, which never planned it.
- Unowned: the dead `plan_status == "in-progress"` branch in mstack-run's Step 1
  and mstack-checkpoint's recovery flow, and plan-doctor's unconditional
  "reset them automatically to `status: pending`" for orphan in-progress
  plans, which would re-queue a plan a live session holds.

No plan lists 075 in `blocked-by`, so skipping it blocks nothing.
