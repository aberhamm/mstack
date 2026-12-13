---
id: 107
title: make the status dashboard read each plan file once
status: pending
blocked-by: []
priority:
goal: make-the-status-dashboard-read-each-plan-file-once
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
---

## Plain-English Summary

On the Windows laptop, `/mstack-status` takes well over ten minutes to draw
its dashboard. Almost none of that is real work: the dashboard and the three
helpers it calls each re-open every plan file several times, one small
program launch per question ("what is this plan's status?", "what is its
id?"), and on this machine each launch costs about half a second. With 106
plan files that adds up to well over two thousand launches.

**What changes in the code:** A single shared reader in the helper library
reads the front matter of every plan file in one pass and hands back one
line per plan with all the fields the caller asked for. The dashboard, the
next-plan picker, the review audit and the waiver audit each call it once
and then work from that table in memory, instead of launching a program per
plan per field. What the dashboard prints does not change; a new smoke test
pins its output before the rewrite so that is checked, not assumed.

## Requirements

Matthew runs `/mstack-status` (`status.sh dashboard`) on the Windows laptop
to see where the backlog stands, and it does not finish in usable time.
Measured on 2026-12-13 in Git Bash from the mstack checkout (37 active and
69 archived plan files), with `fork-bench.sh 10` (plan 105) showing 140 ms
per command substitution, 464 ms per `/usr/bin/true`, 409 ms per `awk` and
847 ms per `git rev-parse HEAD`:

| Dashboard component | Wall time | Launches |
|---|---|---|
| `pick-next.sh` (unscoped) | did not finish in 300 s | about 1,080 command substitutions, about 700 of them `fm_get` (`awk`) [counted from the code: four full scans at pick-next.sh:194, 209, 277 and 338] |
| `review-gate.sh audit` | 211 s (147 s under shims) | 589 measured by `PATH` shims: 432 `awk`, 138 `grep`, 12 `git`, 7 others |
| of which `waiver.sh audit` | 66 s | per done plan: `fm_get status`, `waiver_payloads` (`awk`) and a `grep -Fxq` (waiver.sh `cmd_audit`) |
| dashboard loop, `fm_get` `status`/`id`/`title` per plan | 23 s per field pass (70 s for three) | 318 `fm_get` calls (status.sh:54-56), plus `needs-review`/`review-required` per open plan and `completed` per done plan |
| `review-gate.sh assert-completable <plan>` | 2.5 s each, 7 calls today | one `review-gate.sh` process per open review-flagged plan (status.sh:76) |
| `review-gate.sh assert-committed <plan>` | 4.7 s each | one per open plan with an approved record (status.sh:100) |

The total was not measured in one run [INFERENCE: the components sum to more
than ten minutes]. Plan 105 found the cause: process creation on this
machine costs tens to hundreds of times the usual Git Bash figure, and it
cut `plan_file_for_id`/`resolve_plan_ref` to one `awk` per call. The
backlog-wide loops in the dashboard path still launch processes per plan per
field, so their cost grows with every plan added or archived.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] `lib.sh` provides one front-matter table reader, `plan_records`, that
      reads any number of plan files in a single `awk` run and prints one
      record per file that has a front-matter block: the path, then each
      requested key's value, separated by `\037`. Scalar values follow
      `fm_get` exactly: first `---` pair only, first occurrence of the key,
      leading and trailing whitespace stripped (CR included), empty when
      absent. List keys (`reviews`, `waivers`) yield their `- ` entries,
      trimmed exactly as `review_entries` and `waiver_payloads` trim them,
      joined by `\036`. Files are read in the order given; an empty file
      list prints nothing, launches nothing and never reads stdin. A value
      containing `\036` or `\037` makes the call fail with a message naming
      the file and key, never a silently shifted column.
- [ ] `status.sh dashboard`, `pick-next.sh` (scoped and unscoped),
      `review-gate.sh audit` and `waiver.sh audit` each call `plan_records`
      once and no longer call `fm_get`, `review_entries`,
      `waiver_payloads`, `normalize_id` or `plan_label` inside a loop over
      all plan files. ID normalization inside those loops uses the inline
      leading-zero strip loop (no command substitution, no `$((10#…))`), so
      `007` maps to `7` and `000` to `0`.
- [ ] Counted by `PATH` shims (`awk`, `grep`, `sed`, `git`, `tr`, `head`,
      `sort`, `find`, `basename`, `dirname`, `cat`), the total launches of
      each of the four commands above are identical on a fixture backlog of
      5 plans and of 60 plans, where the extra 55 are done plans with no
      `review-required`, no `reviews:` and no `waivers:`. Each count is
      non-zero (a zero means the shim was bypassed). Per-plan
      `review-gate.sh assert-completable`/`assert-committed` processes
      remain for open review-flagged plans only, and the fixture keeps that
      set the same size in both runs.
- [ ] A new `status-smoke.sh`, written and committed against the CURRENT
      code before any rewrite, pins `status.sh dashboard` stdout for a
      fixture repo: pending, blocked, in-progress, failed, skipped and done
      plans (active and archived), a plan blocked by an unmet dependency, an
      open review gate, an approved-but-uncommitted plan, a done plan
      missing a required review record (audit section), a done plan with a
      waiver, recent completions, and a priority that reorders the next
      pick. Date-dependent text (today's date, `last activity`, `git log`
      relative ages, commit hashes) is masked by one documented `sed`
      before comparison. The same suite passes unchanged after the rewrite.
- [ ] `status.sh plan <id|name>` output is unchanged (it reads one plan and
      is out of the rewrite, but the suite pins one call so a shared-helper
      change cannot break it).
- [ ] Every existing suite passes unchanged: `pick-next-smoke.sh`,
      `review-gate-smoke.sh`, `waiver-smoke.sh`, `plan-ref-smoke.sh`,
      `prune-smoke.sh`. In particular pick-next's exit codes and stderr
      (duplicate ID 14, scoped ID not found 11, cycle, invalid `id`/`goal`/
      `blocked-by` messages naming the file) and its tie-breaking are
      byte-identical, which requires processing files in the same order as
      today's `find … | sort`.
- [ ] Plan files without front matter, with an empty `id:`, with CRLF line
      endings, with front matter that never closes, and with a second `---`
      block in the body containing `id:` or `status:` (as in
      `archive/007-web-search-testing-recommendations.md`) are classified
      exactly as before by all four commands. These fixtures pass under Git
      Bash's awk and under mawk (WSL Ubuntu's default awk).
- [ ] `plan_records` and the rewritten loops run on bash 3.2: no associative
      arrays, no `mapfile`/`readarray`, no `${var,,}`.
- [ ] Before and after wall times of `status.sh dashboard`, `pick-next.sh`
      and `review-gate.sh audit` on this laptop are recorded in
      Implementation Notes and in the Windows note in
      `docs/rules/development-commands-detail.md`.

## Design

**One reader, one awk program.** `lib.sh` already has a single-pass
front-matter reader: `_plan_index` (plan 105), which matches `fm_get`'s
first-fence, first-occurrence rules for `id` and `title`. Do not add a
second, independently written copy of those rules. Factor the shared part of
`_plan_index`'s awk program (fence counting, first-occurrence capture,
whitespace trim, emit at file boundaries so unterminated front matter still
counts) into one awk text that both `_plan_index` and `plan_records` use,
and keep `_plan_index`'s output and its one-`awk`-per-call guarantee
unchanged (`plan-ref-smoke.sh` enforces both).

`plan_records` takes the keys first, then the files:
`plan_records "id status goal blocked-by" "$f1" "$f2" …`. A key that names a
list block (`reviews`, `waivers`) collects entries with the same rules as
`review_entries`/`waiver_payloads` (lib.sh:698, waiver.sh:157): stop the
block at the first line that is neither a `- ` entry nor indented. Callers
choose and order the file list, so pick-next keeps its constant-cost
`find … | sort` (two launches regardless of plan count) and passes the
sorted paths; status, audit and waiver audit keep their current globs
(`"$pdir"/*.md "$pdir"/archive/*.md` with a `[ -f ]` filter).

Callers read records with `while IFS=$'\037' read -r path f1 f2 …`, split
lists on `\036` with builtin parameter expansion, and keep everything in
plain strings or indexed arrays.

**Per caller:**

- `pick-next.sh`: read the table once into indexed arrays (path, id, status,
  goal, priority, blocked-by, needs-review), then run the done-set,
  duplicate-ID, scoped-ID, cycle and selection passes over the arrays in the
  same order with the same messages. `parse_blocked_qualified` keeps its
  validation; replace its internal `$(normalize_id …)` and `tr` launches
  with builtins only if that keeps its error text identical.
- `status.sh` `cmd_dashboard`: one table (path, status, id, title,
  needs-review, review-required, completed). The `assert-completable` and
  `assert-committed` subprocesses stay as they are: they run only for open
  review-flagged plans and reuse the gate's own logic. The picker stays a
  subprocess (one launch). Labels come from `format_plan_label`, which is
  already launch-free.
- `review-gate.sh` `cmd_audit`: one table (path, status, id,
  review-required, needs-review, reviews). Split `cmd_required` and
  `_type_cleared` so their decision logic takes values, and have the
  existing file-based forms call it after their own `fm_get`/
  `review_entries`; the audit calls the value forms. One rule, two entry
  points, so a single-plan gate check and the backlog audit cannot drift.
  `plan_label` stays for offender lines only (rare, and its stderr is part
  of the pinned output).
- `waiver.sh` `cmd_audit`: one table (path, status, id, waivers). Replace
  the per-plan `grep -Fxq` against the touched-basename list with a builtin
  `case` match on the newline-padded list. The history work for plans that
  have or once had waivers is unchanged.

**Order.** Today pick-next uses `find … | sort` (locale collation), and the
others use bash globs. Keep each caller's current order; do not "fix" one to
match the other in this plan.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: `plan_records`, shared awk text with
  `_plan_index`.
- `skills/mstack-run/scripts/pick-next.sh`: four scans become one table read
  plus in-memory passes.
- `skills/mstack-run/scripts/status.sh`: dashboard loop reads the table.
- `skills/mstack-run/scripts/review-gate.sh`: audit reads the table;
  value-taking forms of `cmd_required`/`_type_cleared`.
- `skills/mstack-run/scripts/waiver.sh`: audit reads the table.
- `skills/mstack-run/scripts/status-smoke.sh` (new, `100755`): dashboard
  characterization plus the launch-count checks for all four commands.
- `skills/mstack-run/scripts/repo-smoke.sh`: add `status-smoke` to `suites`.
- `docs/rules/development-commands-detail.md`: Windows note gets the
  before/after figures.

**Out of scope:**

- Making `review-gate.sh assert-completable`/`assert-committed` cheaper or
  running them in-process (7 calls today, 2.5 s and 4.7 s each). They scale
  with open review-flagged plans, not the backlog.
- The history walk in `waiver.sh audit` for plans that carry waivers, and
  `_waiver_touched_basenames`' `git log` calls (constant per audit).
- `status.sh plan`, `plan_label` and `plan_file_for_id` (one plan per call;
  plan 105 already made them one `awk`).
- The machine-level process creation cost (plan 105: outside this repo).
- Other backlog-wide loops outside the dashboard path (for example in
  `mstack-plan-doctor` or `wrapup-scan.sh`). Name any found in
  Implementation Notes; do not rewrite them here.

## Tasks

1. Write `status-smoke.sh` against the current code: fixture repo builder,
   the masked dashboard expected output, and one `status.sh plan` call.
   Commit it on its own before touching any script, so the expected output
   provably comes from the old code.
2. Time the "before" figures in Git Bash: `status.sh dashboard`,
   `pick-next.sh`, `review-gate.sh audit` (`time`, one run each, no
   deadline) from the mstack checkout.
3. Factor the shared awk text out of `_plan_index` and add `plan_records`;
   run `plan-ref-smoke.sh`.
4. Rewrite the four callers as described in Design.
5. Add the launch-count checks to `status-smoke.sh`: `PATH` shims that
   append their name to a counter file and exec the real command, fixture
   backlogs of 5 and 60 plans, identical non-zero totals per command. Add
   the edge-case fixtures (no front matter, empty `id:`, CRLF, unclosed
   front matter, body `---` block with `id:`/`status:`) and run them under
   mawk in WSL as well.
6. Run the suites in Verification, then time the "after" figures exactly as
   in Task 2 and update the Windows note.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/pick-next.sh skills/mstack-run/scripts/status.sh skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/waiver.sh skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/pick-next.sh skills/mstack-run/scripts/status.sh skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/waiver.sh skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/status-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/pick-next-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/plan-ref-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/prune-smoke.sh`
- [assert] `git ls-files -s skills/mstack-run/scripts/status-smoke.sh` contains `100755`
- [assert] `grep -c 'status-smoke' skills/mstack-run/scripts/repo-smoke.sh` contains `1`
- [manual] Before/after wall times of `status.sh dashboard`, `pick-next.sh`
  and `review-gate.sh audit` on the Windows laptop, recorded in
  Implementation Notes and the Windows note. Not a gate: timings depend on
  the machine and its load.

## Implementation Notes
