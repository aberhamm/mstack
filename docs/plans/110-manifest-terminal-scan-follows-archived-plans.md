---
id: 110
title: manifest terminal scan follows archived plans
status: pending
blocked-by: []
priority:
goal: manifest-terminal-scan-follows-archived-plans
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
reviewed: false
qa: automated
---

## Plain-English Summary

A scoped run (`/goal complete mstack plans 068, 103 ...`) keeps an execution
manifest so it can stop itself when it stops making progress. After each plan,
Step 7c2 works out which scoped plans are finished and records them. It finds
each plan's file through the path stored in the manifest, but by then a
finished plan has just been moved to `docs/plans/archive/`. The stored path no
longer exists, the status read comes back empty, and the plan that just
finished is not counted. The progress check then sees no new finished plan and
stops the run with `ANOMALY: no_progress` after every successful plan. The
same miss keeps the goal-completion cleanup from deleting the manifest.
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
(`skills/mstack-run/SKILL.md:1452-1467`):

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

## Design

**Files expected to change:**

- `skills/mstack-run/scripts/manifest.sh`: `cmd_terminal`, dispatch entry,
  header usage comment.
- `skills/mstack-run/SKILL.md`: Step 7c2 snippet.
- `skills/mstack-run/scripts/manifest-smoke.sh` (new, `100755`).
- `skills/mstack-run/scripts/repo-smoke.sh`: register `manifest-smoke`.
- `README.md`: `terminal_ids` line.
- `CHANGELOG.md`: Unreleased entry.

`cmd_terminal` reads `scope_ids` with one `jq -r '.scope_ids[]'` call, then for
each id calls `resolve_plan_file` (already `plan_file_for_id`) and `fm_get
"$file" status` in-process; both are shell functions from `lib.sh`, so the
whole scan is one `jq` plus one `awk` per plan. It does not write the
manifest: path refresh and divergence tracking stay in `cmd_update`, which
Step 7c2 still calls next.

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
     `terminal`, `update`, `check`) gives `801` and an empty `check`.
   Confirm the archive case fails against today's snippet logic before step 2.
2. Add `cmd_terminal` and its dispatch line.
3. Replace the Step 7c2 loop with the one-line call.
4. Register `manifest-smoke` in `repo-smoke.sh`'s suite list; commit it
   `100755` (`script-mode-smoke.sh` already checks every tracked `*.sh`).
5. README and CHANGELOG.

## Verification

- [cmd] `bash skills/mstack-run/scripts/manifest-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/repo-smoke.sh`
- [assert] `! grep -n 'for _sid in' skills/mstack-run/SKILL.md`
- [assert] `grep -n 'manifest.sh" terminal)' skills/mstack-run/SKILL.md`
- [assert] `grep -n 'manifest-smoke' skills/mstack-run/scripts/repo-smoke.sh`
