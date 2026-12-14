---
id: 110
title: manifest terminal scan follows archived plans
status: pending
blocked-by: []
priority:
goal: manifest-terminal-scan-follows-archived-plans
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-13
reviewed: true
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

A scoped run (`/goal complete mstack plans 068, 103 ...`) keeps an execution
manifest so it can stop itself when it stops making progress. After each plan,
Step 7c2 works out which scoped plans are finished and records them. It finds
each plan's file through the path stored in the manifest, but by then a
finished plan has just been moved to `docs/plans/archive/`. The stored path no
longer exists, the status read comes back empty, and the plan that just
finished is not counted. The progress check then sees no new finished plan and
stops the run with `ANOMALY: no_progress` after every successful plan.
Separately, the goal-completion cleanup in Step 7a item 10 runs before this
update, so on the last plan it sees one terminal id too few and never deletes
the manifest. A delete placed after the update would not stick either: the
goal's final turn runs Step 1b, which recreates the missing manifest, before
the picker reports exit 10. This plan moves the cleanup into Step 2's exit-10
branch.
The outcome: the finished-plan scan reads each plan from where it is now, so a
plan that completes and is archived counts as finished in the same iteration.

**What changes in the code:** `manifest.sh` gains a `terminal` command that
resolves each scoped id to its current file (archive included) and prints the
finished ids. Step 7c2 calls it instead of its own per-id loop, and a new
`manifest-smoke.sh` covers it.

## Requirements

Reproduced 2026-12-13 in a scratch repo: manifest created for plans 801 and
802, plan 801 set to `done` and moved to `docs/plans/archive/` (what Step 7a's
archive commit does), then the Step 7c2 snippet run as written
(`skills/mstack-run/SKILL.md:1473-1488`):

| Plan | File the snippet read | Status read | Counted terminal |
|---|---|---|---|
| 801 (done, archived) | `docs/plans/801-p.md` (stored path, gone) | empty | no |
| 802 (pending) | `docs/plans/802-p.md` | `pending` | no |

`TERMINAL_IDS` came out empty; `manifest.sh update` then `manifest.sh check`
printed `no_progress: iteration completed but terminal_ids unchanged (was 0,
still 0)`, which Step 7c2 turns into `handoff.sh write-anomaly` and `exit 1`.
The same happened live in this run's manifest for plan 054
(`warn: manifest: path diverged for plan 054`), where the terminal list was
computed by hand with `plan_file_for_id` to get past it.

Cause: the snippet reads `.plans[id].file` from `manifest.sh read` *before*
`manifest.sh update`, and `cmd_update` is what refreshes stored paths
(`manifest.sh:158-166`). The just-archived plan is therefore always read at its
old path. The loop also launches `manifest.sh read` plus `jq` plus `awk` once
per scoped id.

Acceptance criteria:

- [ ] `manifest.sh terminal` prints, comma-separated with no spaces, the
      manifest's `scope_ids` whose current plan file (resolved with
      `plan_file_for_id`, so `plans/` and `archive/` both count) has frontmatter
      `status:` of `done`, `failed` or `blocked`, in `scope_ids` order. It
      prints an empty line when none are, and exits 0 in both cases.
- [ ] A scoped id with no plan file anywhere is skipped, not an error, as
      today.
- [ ] With no manifest, `manifest.sh terminal` exits nonzero with a message on
      stderr, like `read`.
- [ ] Status is read with `lib.sh`'s `fm_get` (frontmatter only, trailing
      whitespace stripped), so a `status:` line in the plan body never counts.
- [ ] Step 7c2 sets `TERMINAL_IDS="$(bash "$SKILL_DIR/scripts/manifest.sh"
      terminal)"` in place of the `for _sid` loop; the `update`, `check`,
      anomaly and notify lines after it are unchanged.
- [ ] Re-running the reproduction above with the new Step 7c2 gives
      `TERMINAL_IDS=801` and `manifest.sh check` prints nothing.
- [ ] One `manifest.sh terminal` process per iteration, no per-id
      `manifest.sh read`/`jq` launches.
- [ ] README's manifest field list says `terminal_ids` holds plans that are
      done, failed or blocked (Step 7c2 already counts `blocked`).
- [ ] `manifest.sh terminal` gives the same output when the native Windows
      `jq.exe` (CRLF line endings) is first on PATH, and when run from a
      subdirectory of the repo.
- [ ] `cmd_update` no longer adds `"<id>\r"` keys to `.plans` under CRLF jq.
- [ ] Goal-completion cleanup moves from Step 7a item 10 into Step 2's
      exit-10 branch: when `SCOPE_IDS` is set and the picker exits 10,
      `manifest.sh delete` runs. Step 7a item 10 is removed, item 11 becomes
      item 10, and the two "step 11" references in item 9
      (`SKILL.md:1256`, `SKILL.md:1263`) become "step 10". Item 10 ran before
      `update` and compared the stale `terminal_ids` count, so it never fired
      on the last plan, and never ran at all on the 7b path. Any delete inside
      the iteration is undone on the goal's final turn, because Step 1b
      recreates a missing manifest before the picker runs. Exit 10 also covers
      a scope that ends with a `skipped` plan, which `terminal` never counts.
      (Observed live 2026-12-13: after plan 068 closed scope `068,103`, the
      manifest was still present and was deleted by hand.)
- [ ] README's manifest section says the manifest is deleted when the scoped
      goal completes (the picker finds every scoped plan done, failed or
      skipped).

## Design

**Files expected to change:**

- `skills/mstack-run/scripts/manifest.sh`: `cmd_terminal`, dispatch entry,
  header usage comment.
- `skills/mstack-run/scripts/manifest.sh`: `cmd_update`'s `scope_ids` read
  (`manifest.sh:156`) switches to the `jq -j` form.
- `skills/mstack-run/SKILL.md`: Step 7c2 snippet; Step 2's exit-10 branch
  (goal-completion delete); Step 7a item 10 removed, item 11 renumbered to 10,
  and the "step 11" references at `SKILL.md:1256` and `SKILL.md:1263` updated.
- `skills/mstack-run/scripts/manifest-smoke.sh` (new, `100755`).
- `skills/mstack-run/scripts/repo-smoke.sh`: register `manifest-smoke`.
- `README.md`: `terminal_ids` line; manifest deletion sentence
  (`README.md:669`).
- `CHANGELOG.md`: Unreleased entry.

`cmd_terminal` reads `scope_ids` with one `jq -j '.scope_ids | join(" ")'
"$MANIFEST"` call. It does not use `jq -r '.scope_ids[]'`, because the native
Windows `jq.exe` under Git Bash writes CRLF, and command substitution strips
only the final line ending, which leaves `801\r` ids that `plan_file_for_id`
never matches. For each id it calls `resolve_plan_file` (already
`plan_file_for_id`) and `fm_get "$ROOT/$file" status` in-process. Both are
shell functions from `lib.sh`, so the whole scan is one `jq` plus one `awk`
per plan. It does not write the manifest: path refresh and divergence tracking
stay in `cmd_update`, which Step 7c2 still calls next. `cmd_update`'s own
`scope_ids` read (`manifest.sh:156`) switches to the same `jq -j` form, so it
stops adding `"801\r"` keys to `.plans`.

Step 2's `case $PICKER_EXIT` block, exit-10 branch (`SKILL.md:545`):

```
  10) # All plans (or all scoped plans) are done
      # Goal complete: the picker found every scoped plan done, failed or
      # skipped. Delete the manifest here, not in Step 7a or 7c2: this turn's
      # Step 1b has just recreated it, and only the picker counts skipped.
      [ -z "$SCOPE_IDS" ] || bash "$SKILL_DIR/scripts/manifest.sh" delete
      # Run the final validation pass, then the simplify pass and
      # completion notification (Step 8),
      # print "Backlog clear." and exit.
      ;;
```

Exit 12 (nothing pickable, scope not finished) keeps the manifest, the same
way an anomaly does.

Other readers of the stored paths are unaffected: `path_divergence`
(`manifest.sh:306-312`) excludes terminal ids, `handoff.sh` reads only
`scope_ids`, `terminal_ids` and `picked_history`, and `pick-next.sh` does not
read the manifest.

Plans 076 and 084 also edit the Step 7c2 region; both are `skipped`, so this
plan does not wait on them. If 076 is revived, its unscoped loop calls the same
`terminal` command.

## Tasks

1. Write `manifest-smoke.sh` in the style of `review-gate-smoke.sh` (temp git
   repo, `docs/plans/` and `docs/plans/archive/` fixtures, `assert` helper,
   exit nonzero on any failure). Cases:
   - plan done and moved to archive after `create`: listed;
   - `failed` and `blocked` in `plans/`: listed; `pending` and `in-progress`:
     not;
   - a body line `status: done` under a `pending` frontmatter: not listed;
   - scoped id with no file: skipped, exit 0;
   - order follows `scope_ids`, not file order;
   - no manifest: nonzero exit;
   - end to end: the reproduction above (create, archive 801 as done,
     `terminal`, `update`, `check`) gives `801` and an empty `check`;
   - jq output with CRLF line endings: a `jq` shim placed first on `PATH` that
     rewrites each LF as CRLF; `terminal` still lists every terminal id;
   - run from a subdirectory of the repo: same output as from the root.
   Confirm the archive case fails against today's snippet logic before step 2.
2. Add `cmd_terminal` and its dispatch line.
3. Replace the Step 7c2 loop with the one-line call; add the goal-completion
   delete to Step 2's exit-10 branch; remove Step 7a item 10, renumber item 11
   to 10, and update the two "step 11" references in item 9.
4. Register `manifest-smoke` in `repo-smoke.sh`'s suite list; commit it
   `100755` (`script-mode-smoke.sh` already checks every tracked `*.sh`).
5. README and CHANGELOG.

## Verification

- [cmd] `bash skills/mstack-run/scripts/manifest-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/repo-smoke.sh`
- [assert] `grep -c 'TERMINAL_IDS=' skills/mstack-run/SKILL.md` contains 1
- [assert] `grep -c 'manifest.sh" terminal)' skills/mstack-run/SKILL.md` contains 1
- [assert] `grep -c 'manifest-smoke' skills/mstack-run/scripts/repo-smoke.sh` contains 1
- [assert] `grep -n 'terminal_ids' README.md` contains blocked
- [assert] `grep -c 'found every scoped plan done' skills/mstack-run/SKILL.md` contains 1
- [assert] `grep -c 'step 11' skills/mstack-run/SKILL.md` contains 0

## Eng Review (2026-12-13)

Reviewer reproduced the bug in WSL and Git Bash and ran a prototype
`manifest-smoke` against a patched scratch copy (`repo-smoke.sh` passed there,
including `manifest-smoke ok`). Five findings, all applied in this revision:

1. (P1) `jq -r '.scope_ids[]'` under Git Bash with native `jq.exe` yields
   `801\r`, so the first scoped id is skipped and `no_progress` persists
   (reproduced). Now `jq -j '.scope_ids | join(" ")'`, in `cmd_terminal` and
   `cmd_update`; Task 1 gains a CRLF shim case. The pre-commit smoke runs in
   WSL, so only the shim catches this.
2. (P1) The goal-completion delete in Step 7a item 10 runs before Step 7c2's
   `update`, so it never fires on the last plan (reproduced; also seen live).
   Moved into Step 7c2 (superseded by the second pass: Step 2's exit-10
   branch).
3. (P2) `fm_get "$file"` failed from a subdirectory under `set -euo pipefail`;
   now `fm_get "$ROOT/$file"`, with a Task 1 case.
4. (P2) Verification asserts rewritten to the "contains" form so `verify-lint`
   checks output; README assert added.
5. (P3) Step 7c2 citation updated to `SKILL.md:1473-1488`.

### Second pass (2026-12-13)

Pass-1 findings F1 and F3-F5 confirmed fixed. Three new findings, applied:

1. (P1) The 7c2 delete did not stick: nothing stops the goal after the last
   plan, so `/goal` runs one more turn whose Step 1b recreates the missing
   manifest before the picker exits 10 and Step 8 prints "Backlog clear."
   (reproduced in a scratch clone: the manifest exists and is `VALID` after
   that turn). The delete moves to Step 2's exit-10 branch, which runs after
   Step 1b on the final turn and uses the picker's definition of finished
   (done, failed or skipped; `terminal` does not count skipped). The 7c2
   block and its Task 1 case are dropped.
2. (P2) Answered by 1: the 7c2 `>=` test would never delete when `scope_ids`
   has duplicates (`cmd_create` does not dedupe, `update` does). Moot with the
   block gone.
3. (P3) Removing item 10 renumbers "Do not push" to 10; item 9's two "step 11"
   references are updated, with an assert.

Verdict: approved (after the reviewer confirmed the applied text).
