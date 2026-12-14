---
id: 107
title: make the status dashboard read each plan file once
status: done
blocked-by: []
priority:
goal: make-the-status-dashboard-read-each-plan-file-once
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-13
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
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
      record per non-empty input file, with empty fields for keys that are
      absent and for files with no `---` line: the path, then each
      requested key's value, separated by `\037`. The fence is any line
      matching `^---[[:space:]]*$`, wherever it appears, exactly as in
      `fm_get` (lib.sh:390); a file whose first `---` is a rule in the body
      is read from that line, as today. Unlike `_plan_index`, a record is
      printed even when `id` is empty. Scalar values follow `fm_get`
      exactly: first `---` pair only, first occurrence of the key, leading
      and trailing whitespace stripped (CR included). List keys (`reviews`,
      `waivers`) follow `review_entries`/`waiver_payloads` exactly: inside
      the first fence pair, an entry is a line matching
      `^[[:space:]]+-[[:space:]]`, trimmed as those functions trim it; any
      other line ends the block; a later `reviews:`/`waivers:` line inside
      the same fence resumes collecting (every occurrence counts, not only
      the first). Entries are joined by `\036`. Files are read in the order
      given; an empty file list prints nothing, launches nothing and never
      reads stdin. A value containing `\036` or `\037` makes the call exit
      nonzero with a message on stderr naming the file and key, never a
      silently shifted column; awk's stderr is not discarded.
- [ ] Each caller captures the table with one command substitution
      (`recs="$(plan_records …)" || exit …`) and reads it from the
      variable, so a `plan_records` failure stops the command with that
      message instead of silently dropping plans (`done < <(…)` loses the
      exit status). Each of the four commands is tested for a nonzero exit
      and the message when a fixture value contains `\037`.
- [ ] `status.sh dashboard`, `pick-next.sh` (scoped and unscoped),
      `review-gate.sh audit` and `waiver.sh audit` each call `plan_records`
      once and no longer call `fm_get`, `review_entries`,
      `waiver_payloads`, `normalize_id` or `plan_label` inside a loop over
      all plan files. ID normalization inside those loops uses the inline
      leading-zero strip loop (no command substitution, no `$((10#…))`), so
      `007` maps to `7` and `000` to `0`. Code that runs once per plan,
      once per dependency or once per review entry contains no command
      substitution and starts no program: helpers it calls set a variable
      (`printf -v`, a named result variable) or return a status instead of
      printing into `$(…)`.
- [ ] Scaling gate, two counts per command. (a) Programs: `PATH` shims for
      every external command word in `lib.sh`, `pick-next.sh`, `status.sh`,
      `review-gate.sh` and `waiver.sh` (at least `awk`, `grep`, `sed`,
      `git`, `tr`, `head`, `tail`, `sort`, `find`, `basename`, `dirname`,
      `cat`, `xargs`, `date`, `wc`, `ls`, `stat`, `cut`, `jq`, `mktemp`,
      `rm`, `cp`), each appending its name to a counter file and exec'ing
      the real command. (b) Forks: the command runs with xtrace exported
      through `SHELLOPTS` and `PS4='+$BASHPID '` sent to a trace file; the
      count is the number of distinct PIDs, which includes every
      command-substitution and subshell fork. Both totals are identical for
      each of the four commands on a fixture backlog of 5 plans and of 60
      plans, and each is non-zero (a zero means the shim or trace was
      bypassed). Count (b) is skipped with a printed notice on bash below 4,
      which has no `$BASHPID`. The extra 55 plans exercise every per-plan
      path, not only the cheap one: done plans with `review-required: eng`
      and a passing `reviews:` entry, done plans with no review fields,
      pending plans with `needs-review: none` and a `blocked-by` naming done
      plans (in scope, so the cycle and selection passes visit them), and
      done plans moved into `archive/` by `git mv` commits (so
      `waiver.sh`'s rename history grows with them). Per-plan
      `review-gate.sh assert-completable`/`assert-committed` processes
      remain for open review-flagged plans only, and the fixture keeps that
      set the same size in both runs.
- [ ] A new `status-smoke.sh`, written and committed against the CURRENT
      code before any rewrite, pins `status.sh dashboard` stdout for a
      fixture repo: pending, blocked, in-progress, failed, skipped and done
      plans (active and archived), a plan blocked by an unmet dependency, an
      open review gate, an approved-but-uncommitted plan, a done plan
      missing a required review record (audit section), a done plan with a
      waiver, at least six done plans (the dashboard shows
      `echo "$recent_done" | tail -5`, status.sh:235), recent completions,
      and a priority that reorders the next pick. The output is made stable
      instead of masked wherever possible: a fixed fixture directory name
      (`Project:` prints its basename, status.sh:173), `git symbolic-ref
      HEAD refs/heads/main` (`Branch:`), fixed `GIT_AUTHOR_DATE` and
      `GIT_COMMITTER_DATE` for every commit (stable hashes), waiver dates
      chosen against those fixed commit dates, no `.mstack/` data, and
      plan filenames that sort the same in the C and en_US locales. Only
      text that still moves with the clock (today's date, `git log`
      relative ages) is masked, by one documented `sed`; the
      `last activity` date is pinned, not masked, because status.sh:182
      takes the first date in path order and the rewrite must keep that.
      The same suite passes unchanged after the rewrite.
- [ ] `status.sh plan <id|name>` output is unchanged. It is out of the
      rewrite (it scans plans with `fm_get` until one matches,
      status.sh:384-434), but it shares the label builder, so the suite
      pins one call.
- [ ] Every existing suite passes unchanged: `pick-next-smoke.sh`,
      `review-gate-smoke.sh`, `waiver-smoke.sh`, `plan-ref-smoke.sh`,
      `prune-smoke.sh`. In particular pick-next's exit codes and stderr
      (duplicate ID 14, scoped ID not found 11, cycle, invalid `id`/`goal`/
      `blocked-by` messages naming the file) and its tie-breaking are
      byte-identical, which requires processing files in the same order as
      today's `find … | sort` (including its `! -name 'README.md'`).
- [ ] Plan files without front matter, with an empty `id:`, with CRLF line
      endings, with front matter that never closes, with a second `---`
      block in the body containing `id:` or `status:` (as in
      `archive/007-web-search-testing-recommendations.md`), with no leading
      front matter but a `---` rule in the body followed by `status:`, and
      with list blocks that hit each boundary rule (an indented non-dash
      line, an unindented `- ` line, a second `reviews:` block carrying a
      failing verdict) are classified exactly as before by all four
      commands. These fixtures pass under Git Bash's awk and under mawk
      (WSL Ubuntu's default awk).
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
list block (`reviews`, `waivers`) collects entries with the rules in the
acceptance criterion, copied from `review_entries`/`waiver_payloads`
(lib.sh:698, waiver.sh:157): the entry regex is `^[[:space:]]+-[[:space:]]`,
any other line ends the block, and a repeated block header resumes it.
Getting this wrong fails open: a failing verdict in a second `reviews:`
block would be missed. `_plan_index` sends awk's stderr to `/dev/null`;
`plan_records` must not, so share the awk program text, not the call line.
Callers choose and order the file list, so pick-next and `status.sh` keep
their constant-cost `{ find; find; } | sort` (a fixed number of launches
regardless of plan count, one sort over the full paths of both
directories) and pass the sorted paths; only the two `cmd_audit`s use
globs (`"$pdir"/*.md "$pdir"/archive/*.md` with a `[ -f ]` filter) and
keep them.

Callers capture the table once (`recs="$(plan_records …)" || exit …`),
read records from the variable with `while IFS=$'\037' read -r path f1 f2
…; done <<< "$recs"`, split lists on `\036` with builtin parameter
expansion, and keep everything in plain strings or indexed arrays.

**Per caller:**

- `pick-next.sh`: read the table once into indexed arrays (path, id, status,
  goal, priority, blocked-by, needs-review), then run the done-set,
  duplicate-ID, scoped-ID, cycle and selection passes over the arrays in the
  same order with the same messages. `parse_blocked_qualified` keeps its
  validation and error text; its internal `$(normalize_id …)` and the `tr`
  launch (pick-next.sh:186) become builtins. The other per-plan or
  per-dependency forks go too: `in_scope`'s `$(normalize_id)`
  (pick-next.sh:128) and the `$(deps_for …)`/`$(cycle_dfs …)` calls in the
  cycle pass (around pick-next.sh:290-361) return through variables.
- `status.sh` `cmd_dashboard`: one table (path, status, id, title,
  needs-review, review-required, reviews, completed). `reviews` replaces
  the per-plan `review_entries` call (status.sh:97). The
  `assert-completable` and `assert-committed` subprocesses stay as they
  are: they run only for open review-flagged plans and reuse the gate's own
  logic. The picker stays a subprocess (one launch). `format_plan_label`
  (status.sh:28-41) is not launch-free today: it is called through `$(…)`
  for every done plan (status.sh:114) and forks for `normalize_id` and
  `printf` inside, plus `basename`/`echo | tr` when the title is empty.
  Replace it with a builder that sets a variable (`printf -v`, `${base%.md}`,
  `${slug//-/ }`) and prints the same text in every case today's handles: a
  numeric id padded to three digits, a non-numeric id printed as it is, an
  empty id printed as `000`, and the slug or `(untitled)` fallback for an
  empty title. `cmd_plan` and the next-plan label use it too.
- `review-gate.sh` `cmd_audit`: one table (path, status, id,
  review-required, needs-review, reviews). Split `cmd_required` and
  `_type_cleared` so their decision logic takes values and answers through
  a variable or exit status, not printed output caught by `$(…)`
  (`required="$(cmd_required "$f")"` at review-gate.sh:850 forks once per
  done plan today, and `_type_cleared` forks twice per entry for
  `kv_get`). The existing file-based forms call the value forms after
  their own `fm_get`/`review_entries`; the audit calls the value forms.
  One rule, two entry points, so a single-plan gate check and the backlog
  audit cannot drift. `plan_label` stays for offender lines only (rare,
  and its stderr is part of the pinned output).
- `waiver.sh` `cmd_audit`: one table (path, status, id, waivers). Replace
  the per-plan `grep -Fxq` against the touched-basename list with a builtin
  `case` match on the newline-padded list. Do the same in
  `_waiver_touched_basenames`' rename loop (waiver.sh:866-871), which
  starts one `grep -Fxq` per rename in history; this repo has 69, one per
  archived plan, so it grows with the backlog. The history work for plans
  that have or once had waivers is unchanged.

**Order.** Today pick-next uses `find … | sort` (locale collation), and the
others use bash globs. Keep each caller's current order; do not "fix" one to
match the other in this plan.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: `plan_records`, shared awk text with
  `_plan_index`.
- `skills/mstack-run/scripts/pick-next.sh`: four scans become one table read
  plus in-memory passes.
- `skills/mstack-run/scripts/status.sh`: dashboard loop reads the table;
  fork-free label builder.
- `skills/mstack-run/scripts/review-gate.sh`: audit reads the table;
  value-taking forms of `cmd_required`/`_type_cleared`.
- `skills/mstack-run/scripts/waiver.sh`: audit reads the table; rename loop
  matches with `case`.
- `skills/mstack-run/scripts/status-smoke.sh` (new, `100755`): dashboard
  characterization plus the launch and fork counts for all four commands.
- `skills/mstack-run/scripts/repo-smoke.sh`: add `status-smoke` to `suites`.
- `docs/rules/development-commands-detail.md`: Windows note gets the
  before/after figures.

**Out of scope:**

- Making `review-gate.sh assert-completable`/`assert-committed` cheaper or
  running them in-process (7 calls today, 2.5 s and 4.7 s each). They scale
  with open review-flagged plans, not the backlog.
- The history walk in `waiver.sh audit` for plans that carry waivers, and
  `_waiver_touched_basenames`' `git log` calls (constant per audit; its
  rename loop is in scope, see Design).
- `status.sh plan` (one call per invocation; it scans with `fm_get` until a
  match, and only its shared label builder changes here), and `plan_label`
  and `plan_file_for_id` (plan 105 already made them one `awk`).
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
5. Add the scaling gate to `status-smoke.sh`: `PATH` shims for every
   external command the five scripts run, the exported-xtrace fork count,
   and the 5- and 60-plan fixtures with the mix in the acceptance
   criterion; identical non-zero totals per command for both counts. Add
   the edge-case fixtures (no front matter, empty `id:`, CRLF, unclosed
   front matter, body `---` block with `id:`/`status:`, mid-body first
   fence, list-block boundaries, a `\037` value) and run them under mawk in
   WSL as well.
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

## Eng Review (2026-12-13)

### Decision ledger

| ID | Finding | Answer | Accepted scope |
|---|---|---|---|
| D1 | The scaling gate counted only program launches from a short list, so per-plan `$(…)` forks (about 140 ms each here; `format_plan_label` forks 3 times for each of 69 done plans) passed it, and the 60-plan fixture skipped the costly paths | A: count forks too, mixed fixture, rename loop in scope | Fork count by distinct `$BASHPID` under exported xtrace (bash 4+), shims for every external command word, fixture with reviewed done plans, pending plans with dependencies and `git mv` archives; `waiver.sh` rename loop uses `case` [measured: 17 of 69 done plans carry review fields] |

Corrections applied without a decision (native outside reviewer, no
`codex` on this machine): `status.sh` iterates with `{ find; find; } | sort`,
not globs; only the two audits glob (Medium); `format_plan_label` lives in
`status.sh` and is not launch-free, so it becomes a variable-setting builder
with today's fallbacks (High, via D1); `reviews` added to the status table,
replacing `review_entries` at status.sh:97 (Medium); list-block rules quoted
from the code, including the repeated-header case that would otherwise fail
open (Medium); "has a front-matter block" replaced by one record per
non-empty file, matching `fm_get`'s fence anywhere and not `_plan_index`'s
empty-id skip (Medium); callers capture `plan_records` so its failure stops
the command, and its stderr is kept (Medium); value forms of
`cmd_required`/`_type_cleared` answer without `$(…)` (Medium); the
characterization is made stable (fixed directory name, branch and commit
dates) instead of broadly masked, pins the last-activity date, and has at
least six done plans (Medium); `parse_blocked_qualified`'s `tr` removal is
required, not optional (Low); `status.sh plan` wording (Low).

Approval readiness: PASS (D1 answered by Matthew in this review).

### What already exists

- `_plan_index` (lib.sh:438, plan 105) already reads `id` and `title` for
  every plan in one `awk`; `plan_records` shares its program text.
- `fork-bench.sh` (plan 105) gives the per-launch and per-fork costs this
  plan is sized by.
- `pick-next-smoke.sh`, `review-gate-smoke.sh`, `waiver-smoke.sh`,
  `plan-ref-smoke.sh` and `prune-smoke.sh` pin the callers' behaviour; only
  the dashboard output had no pin, which Task 1 adds first.

## Implementation Notes

A shared `plan_records` reader in `lib.sh` reads every plan's frontmatter in
one `awk` run per command; `status.sh dashboard`, `pick-next.sh`,
`review-gate.sh audit` and `waiver.sh audit` build their tables from it
instead of launching readers per plan and per field. A reader failure stops
the caller rather than yielding an empty backlog, and a reserved separator
byte in a field is now an error naming the file and field. `status-smoke.sh`
(committed first in `9223bdb` against the old code) pins the dashboard output
and checks that launches and forks stay constant from 5 to 60 plans; a probe
showed the gate fails when one extra per-plan subshell is added. Git Bash,
from the mstack checkout (108 plan files), one run each: dashboard 281.7 s to
46.7 s, picker 123.7 s to 1.5 s, review audit 69.2 s to 6.3 s. Health gate
PASS 7.0; 10/10 verification checks passed. The independent reviewer found
no correctness issue in old-vs-new runs (identical exit codes and output
except the required separator error) and two minor findings, both fixed: the
timing note now reports full-backlog figures, and a stale `fm_get` comment
was corrected.

**Commit:** `02f3464` - `perf(status): read each plan's frontmatter once per command`
