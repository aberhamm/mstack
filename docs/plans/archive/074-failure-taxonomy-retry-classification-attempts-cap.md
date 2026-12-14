---
id: 074
title: classify failures as retryable vs permanent with a capped attempts counter
status: done
blocked-by: [057]
priority: 32
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-30
qa: automated
reviews:
  - type=eng verdict=approved date=2026-07-30 by=mstack-plan-doctor
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---
## Plain-English Summary

When a plan fails, mstack-run marks it `failed` and never touches it again,
whatever the cause. A worker that crashed or came back with nothing (often a
passing glitch such as a rate limit) is treated the same as a bug the
investigation could not fix after nine tries. The only way back is a person
editing the plan file by hand, in a loop meant to run unattended. Worse, when
the health gate cannot run at all because a tool is missing from the machine,
the plan is marked `failed` and its finished work is thrown away, although
nothing is wrong with the plan. The outcome: a passing glitch puts the plan
back in the queue, up to a configurable limit of attempts (three by default);
a missing tool parks the plan as `blocked` with the cause named and the work
saved to a patch file; every other failure stays final, as today.

**What changes in the code:** A shared helper sorts each failure reason into
one of three classes: worth retrying, caused by the environment, or final. Any
reason it does not recognise counts as final, so a new or misspelled reason
can never cause an endless retry. The failure step in mstack-run asks that
helper what to do: it puts a retryable failure back in the queue and counts
the attempt in the plan's frontmatter, marks the plan failed once the count
reaches the limit, and parks an environment failure as blocked. Before the
work is rolled back on an environment failure, it is saved as a patch that
`git apply` restores. The plan picker refuses any plan whose attempt count has
reached the limit, so a hand-edited plan cannot loop either. The limit is a
new config setting.

## Requirements

`status: failed` is terminal today. mstack-run's "Recovery from a failed
iteration's commit" section tells the user to edit the frontmatter back to
`status: pending` by hand. Yet the `failed-reason` values are different kinds
of failure handled identically:

- `agent-error`: the worker errored or returned no result block (mstack-run
  SKILL.md, "Parse the result", the sentence after "Skipped plans"). Often
  transient.
- `health-gate-unavailable`: the gate crashed, found no tools, or could not
  score (`references/subagent-prompt.md` STEP C "CRASHED GATE";
  `references/health-gate-spec.md` NO-TOOLS and exit 36; SKILL.md Step 7a
  item 0 when `assert-health-result` rejects the worker's health fields). An
  environment or configuration problem, yet the worker reverts the work and
  the plan is failed.
- Investigation exhaustion after 9 strikes (`skills/mstack-investigate/SKILL.md`,
  verdict FAILED), `context-exhausted` (`references/implement-spec.md`),
  `missing-verification-checks` and `verification: <check>`
  (`references/verification-spec.md`): problems with the plan or the change
  that a fresh attempt will not fix.

**Acceptance criteria**

- [ ] `failure_class <reason>` in `lib.sh` prints `retryable` for
      `agent-error`, `environment` for `health-gate-unavailable`, and
      `permanent` for `context-exhausted`, `missing-verification-checks`,
      `verification:` and `investigation-exhausted`, matching on the first
      whitespace-delimited token (so `health-gate-unavailable (mypy: command
      not found)` is `environment`).
- [ ] `failure_class` prints `permanent` for an unknown reason and for an
      empty one (fail closed).
- [ ] `retry_cap` in `lib.sh` prints `retry.max_attempts` from config when it
      is a positive integer, and 3 when the key is unset, non-numeric or 0.
- [ ] `config.sh get retry.max_attempts` prints 3 with no `.mstack/config.json`,
      and `config.sh set retry.max_attempts <v>` rejects anything but a
      positive integer.
- [ ] Step 7b, retryable reason, incremented `attempts` below the cap: writes
      `status: pending`, `attempts: <n>`, `failed-reason`, `failed-at`, and
      commits `chore(plan <id>): retry <n>/<cap> (<reason>)`.
- [ ] Step 7b, retryable reason, incremented `attempts` reaching the cap:
      writes terminal `status: failed` with `attempts: <n>`.
- [ ] Step 7b, permanent reason: writes `status: failed` exactly as today and
      leaves `attempts` untouched.
- [ ] Step 7b, environment reason: writes `status: blocked` with
      `blocked-reason:` naming the cause and the saved patch path.
- [ ] On an environment failure the plan's changes are saved to
      `.mstack/evidence/plan-<id>/env-blocked.patch` before the rollback, both
      in the worker's CRASHED GATE branch and at Step 7a item 0.
- [ ] `save_plan_patch <out> <path>...` in `lib.sh` writes one patch covering
      modified, deleted and newly created paths; after the rollback,
      `git apply <out>` restores all three.
- [ ] `pick-next.sh` does not pick a `pending` plan whose `attempts` is at or
      above `retry_cap`, and still picks one below it.
- [ ] The `agent-error` path in "Parse the result" goes through Step 7b instead
      of writing `status: failed` itself.
- [ ] `plan-template.md` and plan-doctor's field vocabulary list `attempts`.
- [ ] `AGENTS.md` carries the taxonomy table and the fail-closed rule.

## Design

**Classification** lives in one place, `failure_class` in
`skills/mstack-run/scripts/lib.sh` (beside `code_verdict_from_findings`). It
takes the first whitespace-delimited token of the reason and maps it through a
`case`:

| Token | Class |
|---|---|
| `agent-error` | retryable |
| `health-gate-unavailable` | environment |
| `context-exhausted` | permanent |
| `missing-verification-checks` | permanent |
| `verification:` | permanent |
| `investigation-exhausted` | permanent |
| anything else, or empty | permanent |

`context-exhausted` is permanent, not retryable as the July draft had it: the
worker reports it when the plan will not fit in one context, and a fresh worker
gets the same plan and the same limit. The fix is splitting the plan, a human
step. `investigation-exhausted` is the value skipped plan 079 would have
written; listing it costs one line and keeps a hand-written reason from being
read as unknown.

**The cap.** `retry_cap` in `lib.sh` runs `config.sh get retry.max_attempts`
the way `rule_enabled` does and prints the value if it is a positive integer,
else 3. `config.sh` gains `"retry": {"max_attempts": 3}` in `DEFAULT_CONFIG`
and a `retry.max_attempts)` arm in `cmd_set` that dies unless the value is a
positive integer. Two levels on purpose, so `json_get`'s awk fallback reads it
where jq is missing. `skills/mstack-config/SKILL.md` documents the key in its
default config block and schema reference.

`attempts: <n>` counts failed attempts. With the default cap: first failure
writes `pending` + `attempts: 1`, second `pending` + `attempts: 2`, third
`failed` + `attempts: 3`. A missing or non-numeric `attempts` reads as 0 at
Step 7b.

**Step 7b ("7b. On failure")** keeps its rollback check, then sources `lib.sh`
and branches on `failure_class "<reason>"`:

- `permanent`: today's write and commit, unchanged.
- `retryable`: `n = attempts + 1`, `cap = $(retry_cap)`. If `n < cap`, write
  `status: pending`, `attempts: n`, `failed-reason`, `failed-at` (kept as the
  last attempt's history), commit
  `chore(plan <id>): retry <n>/<cap> (<reason>)` and print
  `[mstack] └─ re-queued: attempt <n> of <cap>`. If `n >= cap`, write
  `status: failed` with `attempts: n` and commit
  `chore(plan <id>): failed (<reason>, attempt <n>/<cap>)`.
- `environment`: write `status: blocked` and
  `blocked-reason: "health gate unavailable: <cause>; saved work: .mstack/evidence/plan-<id>/env-blocked.patch"`
  (`saved work: none` when nothing was saved), commit
  `chore(plan <id>): blocked (health-gate-unavailable)`.

Paperclip reporting: the terminal-`failed` and retry branches emit `failed`
(the retry's notes say `re-queued, attempt <n>/<cap>`; the next claim emits
`claimed` again); the environment branch emits `blocked`. Notifications: plan
073 (priority 31) adds `notify.sh failed` after the Step 7b commit. If it has
landed, keep that call on the terminal-`failed` branches (permanent and cap
reached), drop it from the retry branch, and call `notify.sh blocked` with the
`blocked-reason` on the environment branch. If 073 has not landed, add no
notify calls.

The `agent-error` sentence in "Parse the result" ("If the implementation agent
errors or returns no result block...") becomes: revert as now, then Step 7b
with `failed-reason: agent-error`.

**Environment failures keep their work.** Plan 039's rule (no
plan-attributable dirt survives an iteration) still holds: the work is saved,
then reverted. `save_plan_patch <out> <path>...` writes
`git diff --binary HEAD -- <path>` for each path tracked at HEAD and
`git diff --binary --no-index -- /dev/null <path>` for each untracked one
(exit 1 from `--no-index` means "differs" and is expected), creating the
parent directory. A clone probe confirmed the round trip: modify, delete and
create, save, revert with the standard recipe, `git apply` restored all three.
It is called with MODIFIED + DELETED + CREATED (minus PRE_DIRTY) at two sites,
both before their revert:

- `references/subagent-prompt.md`, STEP C "CRASHED GATE". The worker also
  reports `FAILED_REASON: health-gate-unavailable (<one-line cause>)`, which
  becomes the `<cause>` in `blocked-reason`.
- SKILL.md Step 7a item 0 (the `assert-health-result` abort): the worker
  claimed `pass` and did not revert, so the orchestrator saves, reverts and
  goes to Step 7b with `health-gate-unavailable (<result-gate diagnostic>)`.
  A worker that invented a verdict is not an environment fault, but parking
  it as blocked with the work saved is the safe outcome: a person looks at it
  and nothing is lost.

`references/health-gate-spec.md` (NO-TOOLS, exit 36, crashed gate) changes
"Step 7 failure path with reason `health-gate-unavailable`" to "Step 7b
environment branch: blocked, work saved". The worktree question does not
arise: the worker runs in the orchestrator's checkout (Step 7b reverts its
files there), and `.mstack/evidence/plan-<id>/` is the evidence sink that
`verification-spec.md` already uses.

**Picker backstop.** Step 7b writes `failed` at the cap, so a plan only sits
`pending` at or over the cap if someone edits the counter by hand. In
`pick-next.sh`, add `attempts` to the `plan_records` key list and, in the
candidate loop (the `status = pending` / `needs-review` filter), skip a plan
whose `attempts` is an integer at or above `retry_cap`, computed once per run.
The skip is silent, like the `needs-review` skip; counting skipped plans in
the no-candidate diagnosis is plan 054's job.

**Recovery section** ("Recovery from a failed iteration's commit") gains two
cases: a retryable failure re-queues itself up to the cap; an environment
block clears when the operator fixes the tool, runs
`git apply .mstack/evidence/plan-<id>/env-blocked.patch` if they want the
work, and sets `status: pending`. Terminal `failed` still needs the hand edit.

**Dependents.** pick-next never picks a `pending` plan whose `blocked-by` is
not `done` and writes nothing to it, so dependents of a terminal failure stay
`pending` until the dependency is done (plan 075's review probed this). A
retried dependency that then succeeds unblocks them with no extra code.

Testing approach: unit-only (lib helpers and picker fixtures; Step 7b is
prose).

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: add `failure_class`, `retry_cap`,
  `save_plan_patch`.
- `skills/mstack-run/scripts/pick-next.sh`: `attempts` key, cap skip.
- `skills/mstack-run/scripts/config.sh`: `DEFAULT_CONFIG` entry, `cmd_set`
  validation.
- `skills/mstack-config/SKILL.md`: default config block and schema entry.
- `skills/mstack-run/SKILL.md`: Step 7b branches, the `agent-error` sentence,
  Step 7a item 0, the recovery section.
- `skills/mstack-run/references/subagent-prompt.md`: CRASHED GATE saves the
  patch and reports the cause.
- `skills/mstack-run/references/health-gate-spec.md`: environment routing.
- `skills/mstack-run/plan-template.md`: `# attempts:` comment line.
- `skills/mstack-plan-doctor/SKILL.md`: field vocabulary gains `attempts`.
- `AGENTS.md`: taxonomy section.
- `skills/mstack-run/scripts/failure-class-smoke.sh`: new suite, committed
  100755.
- `skills/mstack-run/scripts/pick-next-smoke.sh`: attempts-cap case.
- `skills/mstack-run/scripts/repo-smoke.sh`: register `failure-class-smoke`.

**Out of scope:** auto-unblocking environment-blocked plans when the tool
appears (no plan owns it; plan 075, which this used to point at, never planned
it and is skipped); marking dependents of a failed plan `blocked` or deleting
the unreached "Skipped plans (blocked by failed dependencies)" prose (plan 054);
backoff between retries (a re-queued plan is usually picked again next
iteration, bounded by the cap); any retry inside one iteration; the
investigate 9-strike rule; checkpoint counters.

## Tasks

1. Write `failure-class-smoke.sh` (temp repos, `trap` cleanup, `ok`/`fail`
   like `status-smoke.sh`): every table row including composite reasons;
   unknown and empty map to `permanent`; `retry_cap` gives 3 with no config,
   5 with `{"retry":{"max_attempts":5}}`, 3 for `"abc"` and for 0;
   `config.sh get retry.max_attempts` prints 3 with no config;
   `config.sh set retry.max_attempts 0` exits nonzero; `save_plan_patch` round
   trip (modify, delete, create; save; revert; `git apply`; content matches).
   Add the pick-next-smoke case: pending plans with `attempts: 3` (lower id)
   and `attempts: 2`, picker picks the `attempts: 2` plan; with only the
   `attempts: 3` plan it prints no path and exits nonzero (not asserting 10
   vs 12, which plan 054 may change). Run both and see them fail.
2. Add `failure_class`, `retry_cap` and `save_plan_patch` to `lib.sh`;
   add the `config.sh` default and `cmd_set` arm.
3. Add the `attempts` key and cap skip to `pick-next.sh`'s candidate loop.
4. Rewrite Step 7b, the `agent-error` sentence, Step 7a item 0 and the
   recovery section in `mstack-run/SKILL.md`; update the CRASHED GATE branch
   in `subagent-prompt.md` and the routing lines in `health-gate-spec.md`.
5. Update `plan-template.md`, plan-doctor's field vocabulary,
   `mstack-config/SKILL.md` and `AGENTS.md`; register the suite in
   `repo-smoke.sh`; `chmod +x` and `git update-index --chmod=+x` the new
   suite.

## Verification

Regression cases that fail on today's code (probed 2026-12-13 in a throwaway
clone of HEAD 57bcf7a, Git Bash). The picker picked a plan at the cap, in both
fixtures:

```
case cap: rc=0 out=/tmp/tmp.2CcOTIKhTr/r/docs/plans/070-capped.md
case cap-only: rc=0 out=/tmp/tmp.2CcOTIKhTr/r/docs/plans/070-capped.md
```

and the helper does not exist:

```
failure_class: command not found
failure_class rc=127
```

Checks (Git Bash, repo root):

- [cmd] `bash -n skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/pick-next.sh skills/mstack-run/scripts/config.sh skills/mstack-run/scripts/failure-class-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/pick-next.sh skills/mstack-run/scripts/config.sh skills/mstack-run/scripts/failure-class-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/failure-class-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/pick-next-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [cmd] `grep -q 'failure-class-smoke' skills/mstack-run/scripts/repo-smoke.sh`
- [cmd] `grep -q 'failure_class' skills/mstack-run/SKILL.md && grep -q 'retry_cap' skills/mstack-run/SKILL.md`
- [cmd] `grep -q 'save_plan_patch' skills/mstack-run/references/subagent-prompt.md && grep -q 'save_plan_patch' skills/mstack-run/SKILL.md`
- [cmd] `grep -q 'attempts' skills/mstack-run/plan-template.md && grep -q 'attempts' skills/mstack-plan-doctor/SKILL.md`
- [cmd] `grep -q 'retry.max_attempts' skills/mstack-config/SKILL.md`

## Eng Review (2026-12-13)

### Decision ledger

No decisions needed: every finding had one clear fix.

Corrections applied (native review, no `codex` on this machine; probes ran in
a throwaway clone under Git Bash):

1. **Nothing has landed.** `git log -S failure_class`, `-S retry.max_attempts`
   and `-S env-blocked` find only the plan's own commits (fe3e7b7, 5a19ade,
   0247e35); no `attempts:` field exists in any skill file. Blocker 057 is
   `done` (archived).
2. **Two environment sites, not one.** The July design rewrote only Step 7a
   item 0, but the common case (a missing binary) is the worker's CRASHED GATE
   branch in `subagent-prompt.md`, which reverts before returning, so Step 7b
   would have had no work left to save. The patch is now saved in both places,
   through one helper, `save_plan_patch`, whose round trip a clone probe
   confirmed (including a newly created file through `--no-index`).
3. **`blocked-reason` needs the cause.** The worker reported the bare
   `health-gate-unavailable`, so "naming the missing tool" had no source. The
   worker now appends the cause, which first-token matching already allows.
4. **`context-exhausted` moved to permanent.** A fresh worker hits the same
   context limit on the same plan.
5. **Dependents claim corrected.** The July cap-terminal rule said dependents
   "get the existing dependency-skip handling". pick-next writes nothing; they
   stay `pending` and unpicked (plan 075's review probed it). The design now
   says so, and the "Skipped plans" prose stays with plan 054.
6. **Out-of-scope pointer fixed.** Auto-unblocking environment blocks pointed
   at plan 075, which excluded it and is now skipped. It is unowned and stays
   a manual step, documented in the recovery section.
7. **`agent-error` site routed through Step 7b.** It wrote `status: failed`
   directly, so the classification would never have seen the one reason it
   retries.
8. **Cap read in one place.** `retry_cap` serves the picker and Step 7b, with
   the config default and validation in `config.sh`.
9. **Plan 073 coordination.** Notify placement per branch is spelled out,
   conditional on 073 having landed.
10. **Line-number citations replaced** with function and section names (plan
    107 is rewriting `lib.sh` and `pick-next.sh`); the July line numbers had
    drifted (Step 7b was cited at 1076-1089, it is near 1229).
11. **Verification made runnable here:** dropped the `[assert] grep -c`
    check (it asserted nothing) and the unrelated `plan-ref-smoke` and
    `review-gate-smoke`; added `shellcheck`, `pick-next-smoke`, `status-smoke`
    (the picker's consumer), and the registry and mode checks.

Overlap: plan 073 adds notify calls in Step 7b and edits `config.sh` /
`mstack-config/SKILL.md` for other keys (073 owns notification, 074 owns
classification and the branch layout). Plan 064 adds a `jq-missing` cause
under `health-gate-unavailable` in `health-gate-spec.md`; this plan only
reroutes that reason. Plan 054 owns the unscoped no-candidate diagnosis and
the dead "Skipped plans" prose.

Approval readiness: PASS

## Implementation Notes

`lib.sh` gains `failure_class` (first word of the reason; unknown or empty
reads as `permanent`), `retry_cap` (`retry.max_attempts`, default 3, which
`config.sh` now defaults and validates as a positive integer on `set`) and
`save_plan_patch` (one binary-safe patch of modified, deleted and new files,
restored with `git apply`). `pick-next.sh` skips a pending plan whose
`attempts` is at or over the cap, reading the cap once per run and only when
some plan carries `attempts`. Step 7b prints `FAILURE_CLASS`/`RETRY_CAP` and
routes three ways: permanent -> `failed`; retryable (`agent-error`) ->
`pending` with `attempts` until the cap, then `failed`; environment
(`health-gate-unavailable`) -> `blocked` with a `blocked-reason` naming the
saved patch. Step 7a item 0 and the worker's CRASHED GATE branch save the
patch before rolling back. Notifications follow plan 073: none on retry,
`blocked` on the environment branch, `failed` only when terminal.
Before the code existed, `failure-class-smoke.sh` failed with
`failure_class: command not found` and the new pick-next attempts-cap case
failed. The independent review found that in scoped runs a retry (status
stays `pending`) or an environment block (`blocked`) left `terminal_ids`
unchanged, so Step 7c2 raised a false `no_progress` anomaly and halted the
run. Fixed: Step 7c2 counts `blocked` as terminal, and a retry iteration
skips Step 7c2. A throwaway-manifest probe showed the blocked and
cap-failed iterations pass `manifest.sh check`, and the old rule reproduced
`no_progress`. Health gate PASS 7.0 (Git Bash); 11/11 verification checks.

**Commit:** b2b7a19 - feat(run): classify failures and cap retries
