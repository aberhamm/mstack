---
id: 103
title: Run prune at plan completion and report it from wrap-up
status: blocked
blocked-by: [102]
priority:
goal: prune-mstack-run-state
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-10
qa: automated
---

## Plain-English Summary

102: Report and optionally remove finished mstack run state and integrated
worktrees (prune.sh) gives a command that says what mstack left behind and
what is safe to remove. Nobody will remember to run it. This plan runs it at
the two moments where it matters: when a plan finishes, and when a session
is wrapped up. Matthew sees one short line ("prune: 3 entries, 4.1 GB can go;
run `prune.sh --apply` to remove them") instead of discovering a full disk
weeks later. Whether that line also removes things on its own is his decision
(Open Question 1); the default is that it only reports.

It also fixes the reason the improvised folders exist: the worktree-cleanup
step tells agents to save evidence "outside" a worktree before removing it
but never says where, so every run invented its own folder name
(`completed-worktree-state/`, `retained-worktree-evidence/`, `recovery-*`;
see the Summary of plan 102). This plan names one location keyed by plan id,
so prune can tie it to a finished plan.

**What changes in the code:** mstack-run's completion step gains a
report-only prune call after the completion tag, scoped to the repo, and
prints its footer. The worktree-cleanup step names
`.mstack/evidence/plan-<id>/worktree-<name>/` as the place to preserve ignored
files. Wrap-up's ending prints the repo-wide prune footer. No change to the
gates, the picker or the order of the completion steps.

**This plan changes the Step 7a completion sequence.** Per `AGENTS.md`
"MStack Modifying MStack Runs Manually First", it runs in a scoped, manual
`mstack-run` invocation (one plan, watched), and its smoke suites are run by
hand afterwards. It must not be swept up by an unattended `/goal` batch.
There is no characterization suite for Step 7a (086: complete-smoke
characterizes Step 7a is `skipped`); the addition is placed after the tag so
nothing before it moves, and the review should check that claim.

## Open Questions For Matthew

**Decided by Matthew (picker, 2026-12-10): "can it prompt the user".** Never
apply silently. At completion, when a user is present (a watched or scoped
run), print the footer and ask once whether to move the eligible entries to the
Trash; apply only on a yes. In an unattended run (`/goal`, loop), report only
and leave the offer for wrap-up. Wrap-up asks the same question (the Q2
default). Retention 14 days and Trash are inherited from 102.

1. **Automatic `--apply` at completion?** Default: no, report only. Option:
   apply only to run-state entries of the plan that just finished (its older
   retries), never worktrees. Option: full apply.
2. **Wrap-up offer.** Default: wrap-up prints the footer and, when anything
   is eligible, adds one option to its existing findings question ("remove
   N entries, X GB, via `prune.sh --apply`"). Option: print only.
3. Inherited from 102: retention days, Trash vs delete vs archive. Answer
   them there; this plan follows.

## Requirements

After a plan completes, and when a session wraps up, Matthew sees how much
finished-plan state is waiting to be removed, without running anything. New
runs put preserved worktree files where prune can recognise them.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] In `skills/mstack-run/SKILL.md` Step 7a, a new step 10 follows step 9
      (the annotated tag, `skills/mstack-run/SKILL.md:1170`) and the linear
      order line (`skills/mstack-run/SKILL.md:911-918`) gains
      `→ 10. prune report`. It runs
      `bash "$SKILL_DIR/scripts/prune.sh" --repo "$REPO_ROOT"` with no
      `--apply` (unless Open Question 1 is answered otherwise), prints only
      the footer, and a nonzero exit or missing script prints one
      `[mstack] prune report unavailable: <reason>` line and does not change
      the plan's outcome. Steps 0-9 are textually unchanged (checked by a
      `git diff` of that range in review).
- [ ] Step 7e (`skills/mstack-run/SKILL.md:1330-1356`) replaces "preserved
      outside it" (`skills/mstack-run/SKILL.md:1340-1341`) with the exact
      path `.mstack/evidence/plan-${PLAN_ID}/worktree-<worktree-name>/`, the
      shape `prune.sh` parses as plan id `${PLAN_ID}`.
- [ ] `skills/mstack-wrap-up/SKILL.md` "Git hygiene before the ending"
      (`skills/mstack-wrap-up/SKILL.md:649`) or "Ending"
      (`skills/mstack-wrap-up/SKILL.md:763`) prints the `prune.sh` footer for
      the wrap-up's repo in terminal mode, and prints
      `PRUNE=<path|none>` first, per the plan-045 rule that a component with
      a fail-safe default says which mode it is in. Mid-session mode prints
      nothing.
- [ ] `skills/mstack-run/scripts/wrapup-ending-smoke.sh` gains a case that
      greps `skills/mstack-wrap-up/SKILL.md` for the `PRUNE=` mode line and
      the `prune.sh` call, and `prune-smoke.sh` (from 102) gains a case
      proving `.mstack/evidence/plan-007/worktree-x/` groups under plan id 7.

## Design

**Files expected to change:**

- `skills/mstack-run/SKILL.md`: Step 7a step 10 and the order line; Step 7e
  evidence location.
- `skills/mstack-wrap-up/SKILL.md`: prune footer in the terminal ending.
- `skills/mstack-run/scripts/wrapup-ending-smoke.sh`: one case.
- `skills/mstack-run/scripts/prune-smoke.sh`: one case.

**Why after the tag.** Everything up to the tag decides whether the plan is
done. A report that runs after it cannot block or alter completion, and the
just-finished plan's own evidence is younger than the retention age, so it
is never eligible: the report at completion shows older plans' leftovers.

**Out of scope:** changing `prune.sh` rules; a multi-repo sweep; the weekly
report-only LaunchAgent across `~/dev`, which belongs in the homelab repo
(follow-up only); migrating existing improvised folders.

## Tasks

1. Add the `prune-smoke.sh` and `wrapup-ending-smoke.sh` cases; confirm they
   fail.
2. Edit Step 7a (step 10 and the order line) and Step 7e in
   `skills/mstack-run/SKILL.md`.
3. Edit `skills/mstack-wrap-up/SKILL.md`.
4. Run all smoke suites in `AGENTS.md`, then, in a separate invocation after
   the commit lands, run them again by hand.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/wrapup-ending-smoke.sh`
- [assert] `grep -n 'prune.sh' skills/mstack-run/SKILL.md` contains `prune.sh" --repo`
- [assert] `grep -n 'worktree-<worktree-name>' skills/mstack-run/SKILL.md` contains `.mstack/evidence/plan-`
- [assert] `grep -n 'PRUNE=' skills/mstack-wrap-up/SKILL.md` contains `PRUNE=<path|none>`
- [manual] Scoped manual `mstack-run 103` per AGENTS.md; suites re-run by hand after the commit.
