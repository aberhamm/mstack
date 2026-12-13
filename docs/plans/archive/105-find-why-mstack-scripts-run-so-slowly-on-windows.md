---
id: 105
title: find why mstack scripts run so slowly on Windows
status: done
blocked-by: []
priority:
goal: find-why-mstack-scripts-run-so-slowly-on-windows
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-13
completed: 2026-12-13
reviewed: false
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

On a Windows laptop under Git Bash, mstack's helper scripts take minutes for
work that should take seconds, and most of that time is spent waiting rather
than computing. Measured on 2026-12-12/13 from the mstack checkout:
`review-gate.sh required 999` took 103 s (7 s user, 21 s sys) and
`review-gate.sh required 047` took 162 s (12 s user, 34 s sys). Separately,
the pre-commit smoke suite took 232 s inside `git commit` against 84 s run
directly, and one commit hit the 300 s deadline; that suite runs in a WSL
snapshot, not in Git Bash, so it is measured here but not fixed. The outcome:
a measured explanation of where the time goes on both paths, the plan-lookup
hot path rewritten so its process count no longer grows with the number of
plans, and before/after timings recorded.

**What changes in the code:** A small benchmark script measures what one
process launch costs on the machine. The plan lookup in `lib.sh`
(`plan_file_for_id`, `resolve_plan_ref`) stops launching two or three
processes per plan file and instead reads every plan's frontmatter in one
`awk` call. The Windows note in `docs/rules/development-commands-detail.md`
gets the measured cause and the per-launch cost.

## Requirements

Whoever runs mstack on this Windows laptop (Matthew, and every `/mstack-run`
worker and git hook on it) waits minutes for gate checks that take seconds on
Unix, and commits hit the 300 s hook deadline. A first measurement on
2026-12-13 points at process creation: in Git Bash, 100 `x=$(true)`
command substitutions took 54 s (about 0.54 s each) and 100 runs of
`/usr/bin/true` took 127 s (about 1.27 s each). Typical Git Bash figures are
tens of milliseconds, so something on this machine multiplies the cost of
every fork and exec, most likely endpoint security scanning each new process
[INFERENCE, to be confirmed by Task 2]. The plan lookup used by every gate
pays that cost per plan file: `plan_file_for_id` runs `$(fm_get …)` (a
subshell plus `awk`) and `$(normalize_id …)` (a subshell) for each of the 105
plan files (39 active, 66 archived) until it finds a match, so about 300
process launches for a plan near the end of the scan or an unknown ID
[INFERENCE: that count times the per-launch cost lands in the observed
range]. The machine-level cost cannot be fixed from this repo; the number
of launches per lookup can.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] `skills/mstack-run/scripts/fork-bench.sh` exists, is executable
      (`100755` in git), and prints, one per line, the average milliseconds
      per operation for: a bash command substitution of a builtin
      (`x=$(true)`), an external exec of `/usr/bin/true` (never
      `command -p true`, which runs the builtin), one `awk` run over a plan
      file, and one `git rev-parse HEAD`. It times with
      `TIMEFORMAT=%R; time { …; }` (no `EPOCHREALTIME`, no `date +%N`, so it
      runs on bash 3.2 and macOS). It takes an optional iteration count
      (default 20) and exits 0.
- [ ] With a non-empty plan list, `plan_file_for_id` and `resolve_plan_ref`
      each launch exactly one `awk` per call on the numeric, not-found and
      unique-match paths, and at most one `git`, counted by `PATH` shims in
      the smoke test. A count of 0 fails: it means the shim was bypassed.
      Shims also count `tr`, `basename`, `head` and `grep`, and the total
      launch count per call is identical with 5 and with 60 fixture plans.
      The ambiguous-match error path is exempt: it keeps calling
      `plan_label` once per candidate so its stderr stays byte-identical.
- [ ] The ID normalization at the call sites inside `plan_file_for_id` and
      `resolve_plan_ref` uses the existing leading-zero strip loop inlined
      (no command substitution, no `$((10#…))`), still mapping `007` to `7`,
      `000` to `0`, and non-numeric IDs to themselves.
- [ ] Observable behavior of `plan_file_for_id`, `plan_title`, `plan_label`
      and `resolve_plan_ref` is unchanged: same stdout, same exit codes
      (`EXIT_REF_NOT_FOUND`, `EXIT_REF_AMBIGUOUS`), same ambiguous-match
      stderr, same active-before-archive precedence when an ID exists in
      both, exact slug/title matches still beating whole-token matches.
      The existing cases in `plan-ref-smoke.sh` stay unchanged and pass.
- [ ] Plan files without frontmatter, with an empty `id:`, with an empty
      `title:`, with CRLF line endings, with frontmatter that never closes,
      or with a second `---` block in the body containing `id:` (as in
      `archive/007-web-search-testing-recommendations.md`) are handled
      exactly as before. The edge-case fixtures pass under both Git Bash's
      awk and mawk (WSL Ubuntu's default awk, which the pre-commit hook uses).
- [ ] A plans dir with no `archive/` subdirectory, and a plans dir with no
      `*.md` files, work as before: no awk warning on stderr, and awk never
      reads stdin (the pre-push hook calls `plan_file_for_id` inside its
      ref-reading loop, review-gate.sh:1146).
- [ ] `docs/rules/development-commands-detail.md`'s Windows note states the
      measured per-launch costs from `fork-bench.sh` on this laptop, the
      cause found in Task 2 (or "not determined" with what was ruled out),
      the before/after wall time of `review-gate.sh required 047`, and the
      measured pre-commit hook phases from Task 2. It attributes the
      in-hook slowdown only to what those phase timings show, not to Git
      Bash launch cost.

## Design

**Diagnosis first, then the one fix this repo controls.** Task 2 compares
the same `fork-bench.sh` run in Git Bash and in WSL on this laptop, and in
Git Bash from a directory the user confirms is excluded from antivirus
scanning, if such an exclusion exists. If WSL's per-launch cost is near
normal and Git Bash's is not, the cost is in Windows process creation as
seen by the MSYS runtime (antivirus/EDR inspection of each `CreateProcess`,
or MSYS fork emulation), and the scripts cannot remove it, only avoid
paying it. The worker must not change system security settings, add
antivirus exclusions, or ask IT for them; it records what it measured. If
the user has an exclusion already, it may be measured, not created.

**Fix: one awk pass over all plans.** Add a lib helper, for example
`_plan_index [ref]`. It first builds the file list in bash: loop over
`"$pdir"/*.md "$pdir"/archive/*.md` and keep each entry that passes
`[ -f "$f" ]` (a builtin, no launch), exactly as today's loops skip unmatched
globs. If the list is empty it prints nothing and runs no awk; awk with no
file operands would read stdin, which inside the pre-push hook's ref loop
(review-gate.sh:1146) is the ref list. Otherwise it runs a single `awk` over
the list and prints one record per plan whose frontmatter `id:` is non-empty
(plans without one are skipped, as today): path, id, lowercased slug and
lowercased title (awk `tolower`), separated by `\037` (`OFS="\037"`). Do not
use tab: tab is IFS whitespace, so `read` merges runs of tabs and an empty
title would shift the slug into the title field. No raw title field: only
matching reads the index, and `plan_title`/`plan_label` keep reading the
title through `fm_get`, so their output is unchanged. The path is the list
entry as given, so `${f#"$root"/}` strips it as today. The slug is the
filename without its directory and `.md` suffix, cut through the first `-`
(unchanged when there is no `-`), matching `${base#*-}`.

When `ref` is given, awk also lowercases it, passed in the environment and
read via `ENVIRON` (not `-v`, which processes backslash escapes), and prints
it as the first record with an empty path field. Plan fields and the ref
then go through the same `tolower`, and the `tr` launch in
`resolve_plan_ref` (lib.sh:562) goes away. With an empty file list there is
no candidate, so the ref needs no lowering.

The awk program is POSIX awk only; it must behave the same under Git Bash's
awk, mawk (WSL Ubuntu's default, which the pre-commit hook's smoke run uses)
and macOS's BWK awk. So no `BEGINFILE`/`ENDFILE`/`nextfile`. It keeps
per-file state reset at `FNR == 1`, prints the previous file's record at
`FNR == 1` (when `NR > 1`) and in `END`, and after the closing fence ignores
the rest of the file with a state flag. Do not copy `fm_get`'s `exit`: that
would stop the whole run after the first file. Because the record is printed
at the file boundary, not at the closing fence, a file whose frontmatter
never closes still gets its record, as `fm_get` reads such files today.

It applies the same frontmatter rules as `fm_get`: the first line matching
`^---[[:space:]]*$` opens the block, the second closes it, the key must start
the line, the first match wins, and trailing whitespace is trimmed.
`[[:space:]]` already covers `\r`, which is how `fm_get` handles CRLF files
today; match that, do not improve on it. A later `---` block in the body,
such as the one containing `id: 1` in
`archive/007-web-search-testing-recommendations.md`, is never read. Active
files come before archive files, matching the current glob order, because
`plan_file_for_id` returns the first match.

`plan_file_for_id` and `resolve_plan_ref` read that output with
`while IFS=$'\037' read -r …; do …; done < <(_plan_index …)`, never
`_plan_index | while`: bash 3.2 has no `lastpipe`, so a piped loop runs in a
subshell, where `return` and the `exact_list`/`token_list` accumulators
(lib.sh:578, :583) would be lost. Comparisons are pure bash. No bash 4
features: the scripts also run on macOS's bash 3.2, so no `${var,,}`; the
lowercase fields come from awk. `_ref_whole_token_match` uses
`${haystack//-/ }` instead of `$(echo | tr)`. `normalize_id` stays a
function for other callers; the two hot loops normalize inline with the same
leading-zero strip loop (parameter expansion only), so results match today
exactly, including non-numeric IDs.

**Prime the repo-root cache.** `repo_root` caches in `_MSTACK_REPO_ROOT`,
but `plan_file_for_id` calls it through `$(plans_dir)` and `$(repo_root)`
(lib.sh:442-444), so the cache is set inside a subshell and thrown away,
costing two `git` runs per lookup. Both hot functions call
`repo_root >/dev/null` in the current shell first, so the later
substitutions inherit the cached value and run no `git`.

The ambiguous-match path keeps calling `plan_label` once per candidate; it
is an error path, so its extra launches are accepted and its stderr stays
byte-identical.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: `_plan_index` (new), `plan_file_for_id`,
  `resolve_plan_ref`, `_ref_whole_token_match` rewritten to avoid per-plan
  process launches.
- `skills/mstack-run/scripts/fork-bench.sh` (new, `100755`): per-operation
  launch costs.
- `skills/mstack-run/scripts/plan-ref-smoke.sh`: new cases for the process
  bound and the edge-case files listed in the acceptance criteria.
- `docs/rules/development-commands-detail.md`: Windows note gets the cause,
  the per-launch costs and the before/after timing.

**Out of scope:**

- Other per-line forks (`kv_get` in `review-gate.sh` `_type_cleared`, and
  `$(repo_root)` callers outside the two hot functions). List them with
  rough launch counts in Implementation Notes as follow-up candidates; do not
  rewrite them here.
- The CRLF line endings that break sourcing the installed scripts (plan 101's
  area).
- Rewriting scripts in another language, or adding a cache file of plan
  metadata under `.mstack/`.
- Any change to antivirus, Defender, EDR or other security configuration.
- Raising the 300 s hook deadline, or changing how the pre-commit hook
  builds and runs its WSL snapshot. Task 2 measures that path; fixing it is
  a separate plan.

## Tasks

1. Write `fork-bench.sh` (sourcing nothing from `lib.sh`; plain bash) and
   `git add --chmod=+x` it.
2. Measure, recording every figure in Implementation Notes:
   - `bash skills/mstack-run/scripts/fork-bench.sh 20` in Git Bash, and in
     WSL from a copy of the checkout on the Linux filesystem (not `/mnt/c`,
     whose cross-filesystem access and `git` ownership checks would distort
     the awk and `git` figures).
   - `review-gate.sh required 047` in Git Bash (`time`) as the "before"
     figure.
   - The pre-commit hook phases on Windows: `wsl.exe -e true` start-up; the
     snapshot steps from `.githooks/pre-commit` (the `git clone` and the
     `tar` copy) run by hand into a scratch dir under WSL `/tmp`; and
     `repo-smoke.sh` started directly in that snapshot. Compare their sum
     with the hook's wall time inside the implementation commit
     (`time git commit …`; it runs the hook because `lib.sh` is staged).
     Delete the scratch dir afterwards.
3. Add `_plan_index` and rewrite `plan_file_for_id`, `resolve_plan_ref` and
   `_ref_whole_token_match` as described in Design.
4. Extend `plan-ref-smoke.sh`, leaving its existing cases unchanged. Add a
   fixture repo (a temp git repo with `docs/plans/` and `docs/plans/archive/`)
   and `PATH` shims for `awk`, `git`, `tr`, `basename`, `head` and `grep`
   that each append their name to a counter file before exec'ing the real
   command. With 60 plan files, assert exactly one `awk` and at most one
   `git` for `plan_file_for_id 59`, for an unknown ID, and for a unique
   name-fragment `resolve_plan_ref`; then rerun those calls with 5 plan files
   and assert the same total count per call. Add fixture cases for:
   - no frontmatter, empty `id:`, empty `title:`, CRLF frontmatter,
     frontmatter that never closes, and a file whose frontmatter has no
     `id:` but whose body has a second `---` block containing `id:`;
   - the same ID in active and archive (active wins; `resolve_plan_ref`
     reports `active`), and an archive-only ID (reports `archived`);
   - an exact slug or title match beating a whole-token match on another
     plan;
   - an ambiguous fragment: exit `EXIT_REF_AMBIGUOUS` and the exact stderr
     lines (header plus one `NNN: Title` per candidate);
   - a plans dir with no `archive/` and a plans dir with no `*.md`: lookup
     returns not-found, stderr is empty, no `awk` runs, and stdin is left
     unread (pipe a known line into the call and read it back afterwards).
   Run the edge-case fixtures under mawk too (in WSL, where `awk` is mawk).
5. Run `plan-ref-smoke.sh`, then time `review-gate.sh required 047` again as
   the "after" figure.
6. Update the Windows note in `docs/rules/development-commands-detail.md`
   with the measured cause, per-launch costs, before/after timings and the
   hook phase timings, replacing the unexplained "two to three times
   slower" sentence only with what those timings show.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/fork-bench.sh skills/mstack-run/scripts/plan-ref-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/fork-bench.sh skills/mstack-run/scripts/plan-ref-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/plan-ref-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/fork-bench.sh 2`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/pick-next-smoke.sh`
- [assert] `git ls-files -s skills/mstack-run/scripts/fork-bench.sh` contains `100755`
- [cmd] `grep -q "per-launch" docs/rules/development-commands-detail.md`
- [manual] Before/after wall time of `review-gate.sh required 047` and the
  pre-commit hook phase timings on the Windows laptop, recorded in
  Implementation Notes and the Windows note. Not a gate: timings depend on
  the machine and its load.

## Implementation Notes

`plan_file_for_id` and `resolve_plan_ref` now make one POSIX awk pass over
all plans per lookup (`_plan_index`, `\037`-separated records, active before
archive, process-substitution loops, `repo_root` cache primed in the current
shell, lowercasing in the same awk via `ENVIRON`). `plan-ref-smoke.sh` gained
launch-count fixtures (exactly one `awk`, at most one `git`, the same total at
5 and 60 plans) and the edge cases from Task 4; they also pass under WSL
`/usr/bin/mawk`. Standard code review: 2 medium findings, 1 fixed (fork-bench
runs from any directory and keeps command stderr out of timing output), 1
noted (the commit-time slot, filled below). Health gate PASS 7.0/10;
verification 8/8.

**Measurements (Windows laptop, 2026-12-13):**

- `fork-bench.sh 20`, Git Bash vs WSL-native (copy under Linux `/tmp`),
  ms per operation: `x=$(true)` 54.6 / 0.85; `/usr/bin/true` 126.5 / 1.55;
  `awk` over one plan 223.8 / 3.15; `git rev-parse HEAD` 170.9 / 3.65.
- `time bash skills/mstack-run/scripts/review-gate.sh required 047` in Git
  Bash: 47.0 s before, 2.95 s after (both print `eng`).
- Cause: per-process launch cost on the Windows/MSYS launch path (the gap
  persists with a builtin subshell and an external `true`, so it is not plan
  parsing or Git work). The measurements do not distinguish MSYS fork
  emulation from endpoint inspection; no antivirus exclusion was available to
  compare, and none was created.
- Pre-commit hook phases, measured separately before the lookup change:
  `wsl.exe -e true` 0.605 s; snapshot `git clone` 38.0 s; index copy 0.19 s;
  working-tree `tar` copy 5.06 s; `repo-smoke.sh` run directly in the
  snapshot 89.2 s (all suites passed). Sum 133.1 s, dominated by the suite and
  the clone.
- Hook wall time inside the implementation commit (`time git commit`, after
  the lookup change): 81.4 s real, all smoke suites passed.
- Follow-up candidates (out of scope): `_type_cleared` still runs command
  substitutions per review record; unprimed `$(repo_root)` calls outside the
  two hot functions can still launch `git`.

**Files changed:**

- `skills/mstack-run/scripts/lib.sh` (modified)
- `skills/mstack-run/scripts/plan-ref-smoke.sh` (modified)
- `docs/rules/development-commands-detail.md` (modified)
- `skills/mstack-run/scripts/fork-bench.sh` (created)

**Commit:** `58b5510` — `perf(mstack-run): one awk pass per plan lookup; measure Windows launch cost`
