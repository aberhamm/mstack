---
id: 103
title: Run prune at plan completion and report it from wrap-up
status: done
blocked-by: [102]
priority:
goal: prune-mstack-run-state
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-10
completed: 2026-12-13
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-12 by=plan-eng-review
---

## Plain-English Summary

102: Report and optionally remove finished mstack run state and integrated
worktrees (prune.sh) gives a command that says what mstack left behind and
what is safe to remove. Nobody will remember to run it. This plan runs it at
the two moments where it matters: when a plan finishes, and when a session
is wrapped up. Matthew sees a short footer ("prune: 3 run-state entries,
4.1 GB, and 1 worktree can go") and, when he is there, one question offering
to remove them, instead of discovering a full disk
weeks later. Nothing is ever removed without his yes; unattended runs only
report (Open Questions, decided).

It also fixes the reason the improvised folders exist: the worktree-cleanup
step tells agents to save evidence "outside" a worktree before removing it
but never says where, so every run invented its own folder name
(`completed-worktree-state/`, `retained-worktree-evidence/`, `recovery-*`;
see the Summary of plan 102). This plan names one location keyed by plan id,
inside the plan's evidence directory, so prune ties it to its plan and
judges it with that plan's evidence (its text kept forever, its media
removable once the plan is done, integrated and past retention or the size
budget, per 102's amended rules) instead of as an unknown `no-plan-id`
folder that is never cleaned.

**What changes in the code:** mstack-run's completion step gains a
report-only prune call after the completion tag (a new step 9c, so the
existing steps 10 and 11 keep their numbers), scoped to the repo, and prints
its footer. When Matthew invoked the run himself, the end of the
worktree-cleanup step (after this run's own worktrees are dealt with) offers
the removal once. The worktree-cleanup step also names
`.mstack/evidence/plan-<id>/worktree-<name>/` as the place to preserve ignored
files. Wrap-up's ending prints the repo-wide prune footer. No change to the
gates, the picker or the order of the completion steps.

**This plan changes the Step 7a completion sequence.** Per `AGENTS.md`
"MStack Modifying MStack Runs Manually First", it runs in a scoped, manual
`mstack-run` invocation (one plan, watched), and its smoke suites are run by
hand afterwards. It must not be swept up by an unattended `/goal` batch.
086: complete-smoke characterizes Step 7a is `skipped`.
`skills/mstack-run/scripts/test_paperclip_lifecycle_characterization.py`
(`test_watched_success_archive_and_tag_order`) exercises the gate CLIs,
archive commit and annotated tag in fixture order, but it hardcodes that
order and never reads `SKILL.md`, so it cannot detect a reorder of the prose;
this plan runs it before and after the edit as a regression check of the
scripts only, and the textual `git diff` check in the first criterion is the
guard for the prose. The addition is placed after the tag and after step 9b
(the Paperclip `done` report, `skills/mstack-run/SKILL.md:1182`) so nothing
before it moves.

## Open Questions For Matthew

**Decided by Matthew (picker, 2026-12-10): "can it prompt the user".** Never
apply silently. At completion, when a user is present (the user invoked
`/mstack-run` directly; see Requirements), print the footer and ask once whether to move the eligible entries to the
Trash; apply only on a yes. In an unattended run (`/goal`, loop), report only
and leave the offer for wrap-up. Wrap-up asks the same question (the Q2
default). Retention 14 days and Trash are inherited from 102.

1. **Automatic `--apply` at completion?** Decided: never automatic; offered
   once when a user is present (see Requirements for how presence is
   determined, which is still open for Matthew's confirmation).
2. **Wrap-up offer.** Decided: wrap-up prints the footer and, when anything
   is eligible, adds one option to its findings question.
3. Inherited from 102: retention days, Trash vs delete vs archive, size
   budget: decided there (14 days, Trash, no NAS archive; text kept forever,
   media removable; `.mstack/` budget 5 GB, oldest done plans first, last 3
   done plans kept whole; amended 2026-12-12). This plan passes no
   `--days`, `--budget-gb` or `--keep-plans`, so 102's defaults apply.

## Requirements

After a plan completes, and when a session wraps up, Matthew sees how much
finished-plan state is waiting to be removed, without running anything. New
runs put preserved worktree files where prune can recognise them.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] In `skills/mstack-run/SKILL.md` Step 7a, a new step `9c` follows
      step 9b (`skills/mstack-run/SKILL.md:1182`, itself after the annotated
      tag at `skills/mstack-run/SKILL.md:1170`) and precedes the existing
      step 10 (manifest cleanup, `skills/mstack-run/SKILL.md:1194`); steps
      10 and 11 keep their numbers, because step 9 refers to "step 11" by
      number. The linear order line (`skills/mstack-run/SKILL.md:911-918`)
      gains `→ 9c. prune report`. Step 9c runs
      `bash "$SKILL_DIR/scripts/prune.sh" --repo "$REPO_ROOT"` with no
      `--apply` and prints only the four `total` footer lines and the
      `budget` line (`grep -E '^(total|budget)'`, the footer format 102
      defines); a nonzero exit or missing script prints one
      `[mstack] prune report unavailable: <reason>` line and does not change
      the plan's outcome. Steps 0-9b and 10-11 are textually unchanged
      (checked by a `git diff` of those ranges in review).
- [ ] The removal offer is NOT in Step 7a: it is the last action of Step 7e
      (`skills/mstack-run/SKILL.md:1330-1356`) on the success path, after
      every iteration-owned worktree is accounted for, so prune never races
      Step 7e's own preview/dependency checks on this run's worktree. It
      re-runs the report with `--write-approval <mktemp file>`, then deletes
      from that file every line whose path is a worktree Step 7e deliberately
      retained in this run (preview, configured dependency, live session or
      any other reason it gave; Step 7e checks things prune cannot see,
      `skills/mstack-run/SKILL.md:1337-1342`), so the offer can never name a
      worktree this run kept on purpose. The counts and sizes in the
      question are recomputed from the filtered file (N and M are its
      run-state and worktree lines; X and Y sum the `<bytes>` of the report's
      `prune` lines only, for exactly those paths; `large` lines repeat a
      path with whole-entry bytes and are never summed), never taken from the unfiltered footer; when the
      filtered file is empty there is no question. Otherwise it asks once,
      and on a yes runs `prune.sh --repo "$REPO_ROOT" --apply --paths-from
      <that file>` (102's approval file carries a fingerprint per path, so
      nothing that became eligible, or was replaced at the same path, after
      the question is touched). It asks only when a user is
      present: the run was invoked directly by the user (`/mstack-run`) in this
      interactive session, NOT under `/goal` (scoped or not; the failed-plan
      recovery flow starts a scoped `/goal`,
      `skills/mstack-run/SKILL.md:1449-1451`), a loop, a worker or a headless
      run. Presence is the orchestrating agent's judgment from its own
      invocation context, not a script check: no helper can tell, because
      mstack-run's argument parsing strips `/goal` (`skills/mstack-run/SKILL.md:283`)
      and Paperclip's `--interactive` is supplied by its caller
      (`skills/mstack-run/scripts/paperclip_onboarding.py:134`). When in
      doubt it does not ask (same rule as the Paperclip offer,
      `skills/mstack-run/SKILL.md:394-398`: "Workers, auto-init and headless
      runs never prompt"). The question states both effects of `--apply`
      from the per-class footer: the media files of N run-state entries
      (X GB; their text stays) moved to the Trash and M worktrees (Y GB)
      removed with `git worktree remove`.
      `--apply` runs only on a yes. Unattended runs print nothing beyond the
      9c footer.
- [ ] Step 7e (`skills/mstack-run/SKILL.md:1330-1356`) replaces "preserved
      outside it" (`skills/mstack-run/SKILL.md:1340-1341`) with the exact
      path `.mstack/evidence/plan-${PLAN_ID}/worktree-<worktree-name>/`, the
      shape `prune.sh` parses as plan id `${PLAN_ID}`. The same edit states
      the consequence in Step 7e's prose: files preserved there are judged
      by 102's rules, so anything that is not small text (including ignored
      config such as an env file) becomes removable once the plan is done,
      integrated, no longer among the `--keep-plans` newest completed plans,
      and past retention or selected by the budget. Config that must outlive
      the plan is not worktree leftover: it belongs in the primary checkout
      or its owner's location, never in evidence.
- [ ] `skills/mstack-wrap-up/SKILL.md`, terminal mode only: the prune
      report for the wrap-up's repo runs in "Merge and classify"
      (`skills/mstack-wrap-up/SKILL.md:282`), i.e. BEFORE the findings
      question (`skills/mstack-wrap-up/SKILL.md:560`), so that question can
      carry the offer; the footer is printed again in "Ending"
      (`skills/mstack-wrap-up/SKILL.md:763`). The helper is resolved in
      "Resolve helpers" (`skills/mstack-wrap-up/SKILL.md:94`) with a
      resolver that cannot exit and has no checkout fallback:
      `PRUNE_HELPER=""; d="$(skill_dir mstack-run)" && PRUNE_HELPER="$d/scripts/prune.sh"`,
      then `[ -r "$PRUNE_HELPER" ] || PRUNE_HELPER=none`. There is NO
      fallback to the target checkout: wrap-up runs in arbitrary repos, and
      a fallback to `$(git rev-parse --show-toplevel)/skills/...` would let
      the repo being wrapped up supply the code that moves files (the
      AGENTS.md rule "Do not derive shared resources from checkout
      ancestry"). An installed copy that predates `prune.sh` yields
      `PRUNE=none` and no report, even when wrapping up the mstack source
      checkout itself (accepted: the report is informational, and updating
      the install restores it). The resolution must not `exit` on a
      failed `skill_dir` (wrap-up's own bootstrap already exits on that,
      `skills/mstack-wrap-up/SKILL.md:38`; do not copy the `REVIEW_GATE` form at
      `skills/mstack-wrap-up/SKILL.md:119-121`, whose fallback is unreachable
      because a failed `skill_dir` still yields the nonempty
      `/scripts/review-gate.sh`). `PRUNE=<path|none>` is printed with the
      other helper lines (`skills/mstack-wrap-up/SKILL.md:124`), per the
      plan-045 rule that a component with a fail-safe default says which mode
      it is in. When the footer shows eligible entries, the removal is
      offered as one finding (wording as in the Step 7e criterion, with the
      same `--write-approval` / `--paths-from` pair) of the DELETION class:
      it is acted on only when the user picks it by name, it is excluded
      from `Apply all` exactly like a litter-deletion finding
      (`skills/mstack-wrap-up/SKILL.md:579-592`), and with more than 4
      findings it goes in the deletions-only multiSelect or `Pick` slot.
      The wrap-up rule "Never delete anything the user did not
      individually, explicitly approve ... always an exact `rm -- <path>`"
      (`skills/mstack-wrap-up/SKILL.md:898-902`) gains one named exception
      in the same edit: the prune finding, when picked by name, runs
      `prune.sh --apply --paths-from` (Trash moves and `git worktree
      remove`, which refuses dirty worktrees), and nothing else. When there
      are no other findings, the offer is itself the single findings
      question, so the 0-2 findings budget
      (`skills/mstack-wrap-up/SKILL.md:562`) is never exceeded. In mid-session mode wrap-up does not run the prune report or make the
      offer; only the `PRUNE=<path|none>` mode line (printed at the start of
      every invocation, `skills/mstack-wrap-up/SKILL.md:96`) appears.
- [ ] `skills/mstack-run/scripts/wrapup-ending-smoke.sh` gains a case that
      greps `skills/mstack-wrap-up/SKILL.md` for the `PRUNE=` mode line,
      the `prune.sh` call and `--paths-from`, and `prune-smoke.sh` (from 102) gains a case
      proving that a fixture `<fixture>/.mstack/evidence/plan-007/` holding
      `worktree-x/` (the shape the Step 7e criterion above defines, created
      inside the smoke suite's `mktemp -d` fixture repo, never in this repo)
      is reported as ONE entry and `worktree-x` never appears as its own
      entry; with plan 7 done, tagged, integrated, outside `--keep-plans`
      and older than `--days`, that one line is `prune eligible`, its bytes
      count a 2 MB media file inside `worktree-x/`, and `--apply` (fixture
      `MSTACK_TRASH_DIR`) moves that file while `plan-007/summary.md` and a
      small `worktree-x/notes.txt` stay in place.

## Design

**Files expected to change:**

- `skills/mstack-run/SKILL.md`: Step 7a step 9c and the order line; Step 7e
  evidence location and the attended removal offer.
- `skills/mstack-wrap-up/SKILL.md`: `PRUNE_HELPER` resolution, the report
  before the findings question, the offer as a deletion-class finding, the
  named exception in the deletion rule, and the footer in the ending.
- `skills/mstack-run/scripts/wrapup-ending-smoke.sh`: one case.
- `skills/mstack-run/scripts/prune-smoke.sh`: one case.

**Why after the tag.** Everything up to the tag decides whether the plan is
done. A report that runs after it cannot block or alter completion, and the
just-finished plan's own evidence is younger than the retention age, so it
is never eligible: the report at completion shows older plans' leftovers.

**Why the offer waits for Step 7e.** Step 9c runs before Step 7e (worktree
cleanup), so this iteration's own worktree can already be listed as `prune`
there. Step 7e checks things prune cannot see (previews, configured
dependencies, harness ownership), so the offer that can act sits at the end
of Step 7e and 9c only reports.

**Out of scope:** changing `prune.sh` rules; a multi-repo sweep; the weekly
report-only LaunchAgent across `~/dev`, which belongs in the homelab repo
(follow-up only); migrating existing improvised folders.

## Tasks

1. Add the `prune-smoke.sh` and `wrapup-ending-smoke.sh` cases; confirm they
   fail.
2. Run `python3 -m unittest discover -s skills/mstack-run/scripts -p 'test_paperclip_lifecycle_characterization.py'`
   before editing and record the result. Edit Step 7a (step 9c and the
   order line) and Step 7e (evidence path and the closing offer) in
   `skills/mstack-run/SKILL.md`.
3. Edit `skills/mstack-wrap-up/SKILL.md`.
4. Run `bash skills/mstack-run/scripts/repo-smoke.sh` (the single canonical
   suite registry `AGENTS.md` names since 101: One registry for repo smoke
   suites; `AGENTS.md` no longer lists suites one by one), then, in a
   separate invocation after the commit lands, run it again by hand.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/wrapup-ending-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/repo-smoke.sh`
- [cmd] `python3 -m unittest discover -s skills/mstack-run/scripts -p 'test_paperclip_lifecycle_characterization.py'`
- [assert] `grep -n 'prune.sh' skills/mstack-run/SKILL.md` contains `prune.sh" --repo`
- [assert] `grep -n 'prune report' skills/mstack-run/SKILL.md` contains `9c. prune report`
- [assert] `grep -n 'worktree-<worktree-name>' skills/mstack-run/SKILL.md` contains `.mstack/evidence/plan-`
- [assert] `grep -n 'PRUNE=' skills/mstack-wrap-up/SKILL.md` contains `PRUNE=<path`
- [manual] Scoped manual `mstack-run 103` per AGENTS.md; suites re-run by hand after the commit.

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|--------|---------|-----|------|--------|----------|
| Eng Review | `/plan-eng-review` | Architecture & tests (required) | 1 (2026-12-12, post-amendment) | CLEAR (PLAN) | 1 issue (stale suite instruction, folded), 0 critical gaps |
| Codex Review | `codex exec` premise audit | Independent 2nd opinion | 1 | folded | 5 findings, 5 folded (amendment round 6) |

- **CODEX:** the Step 7e offer drops worktrees Step 7e retained on purpose; presence of a user is stated as the orchestrator's judgment (no script can tell); the wrap-up resolver never exits and, after the re-pass, has no checkout fallback (a target repo must not supply the code that moves files); the offer's counts come from the filtered approval file; Step 7e prose states that preserved non-text files (env files included) become removable; repaired the citation for the `/goal` strip.
- **CROSS-MODEL:** no overlap; Claude's finding (Task 4 still said "all smoke suites in `AGENTS.md`", stale since 101 moved the list into `repo-smoke.sh`) is independent of Codex's five.
- **VERDICT:** ENG CLEARED — ready to implement (after 102).

NO UNRESOLVED DECISIONS

## Implementation Notes

Implemented 2026-12-13 by an mstack-run worker (Claude Opus 5.5), no
deviations from the Design section.

- `skills/mstack-run/SKILL.md`: report-only step 9c after the tag and step 9b
  runs `prune.sh` without `--apply` and prints the four total lines and the
  budget line; a missing or failing `prune.sh` prints one "prune report
  unavailable" line and leaves the plan's result unchanged. The order line
  ends "-> 9c. prune report". Step 7e names
  `.mstack/evidence/plan-${PLAN_ID}/worktree-<worktree-name>/` as the evidence
  path, states that anything there except small text becomes removable under
  102's rules, and ends with the removal offer made only when the agent judges
  a user present (filtered approval file, worktrees kept on purpose dropped,
  `--apply --paths-from` only on a yes).
- `skills/mstack-wrap-up/SKILL.md`: resolves `PRUNE_HELPER` from the installed
  copy only, prints `PRUNE=<path|none>`, runs the report while merging
  findings in terminal mode, and offers removal as one finding run only when
  picked by name, never under Apply all.
- Tests: `prune-smoke.sh` case 22; a plan-103 block in
  `wrapup-ending-smoke.sh` (failed with 6 missing phrases before the wrap-up
  edit, passes after). `prune-smoke.sh` and `repo-smoke.sh` were run under WSL
  because `prune-smoke.sh` case 2 already fails under Git Bash.
- Health gate PASS, composite 7.0; verification 8/8, one manual check left for
  human review.

**Commit:** 01e3f08 - feat(run): report prune at plan completion and from wrap-up
