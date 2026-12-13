---
id: 105
title: find why mstack scripts run so slowly on Windows
status: blocked
blocked-by: []
priority:
goal: find-why-mstack-scripts-run-so-slowly-on-windows
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
---

## Plain-English Summary

On a Windows laptop under Git Bash, mstack's helper scripts take minutes for
work that should take seconds, and most of that time is spent waiting rather
than computing. Measured on 2026-12-12/13 from the mstack checkout:
`review-gate.sh required 999` took 103 s (7 s user, 21 s sys) and
`review-gate.sh required 047` took 162 s (12 s user, 34 s sys); the pre-commit
smoke suite took 232 s inside `git commit` against 84 s run directly, and one
commit hit the 300 s deadline. The outcome: a measured explanation of where the
time goes, the plan-lookup hot path rewritten so its process count no longer
grows with the number of plans, and before/after timings recorded.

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
      (`x=$(true)`), an external exec (`/usr/bin/true` or `command -p true`),
      one `awk` run over a plan file, and one `git rev-parse HEAD`. It takes
      an optional iteration count (default 20) and exits 0.
- [ ] `plan_file_for_id` and `resolve_plan_ref` launch a bounded number of
      `awk` processes per call regardless of how many plans exist: at most 2
      `awk` invocations per call with 60 fixture plan files, counted by a
      `PATH` shim in the smoke test.
- [ ] `normalize_id` returns its result without a command substitution at
      the call sites inside `plan_file_for_id` and `resolve_plan_ref` (bash
      arithmetic `$((10#$id))` or parameter expansion), still mapping `007`
      to `7` and `000` to `0`.
- [ ] Observable behavior of `plan_file_for_id`, `plan_title`, `plan_label`
      and `resolve_plan_ref` is unchanged: same stdout, same exit codes
      (`EXIT_REF_NOT_FOUND`, `EXIT_REF_AMBIGUOUS`), same ambiguous-match
      stderr, same active-before-archive precedence when an ID exists in
      both. `plan-ref-smoke.sh` passes unmodified.
- [ ] Plan files without frontmatter, with an empty `id:`, with CRLF line
      endings, or with `id:` appearing after the closing `---` are handled
      exactly as before (skipped, or matched only from the frontmatter).
- [ ] `docs/rules/development-commands-detail.md`'s Windows note states the
      measured per-launch costs from `fork-bench.sh` on this laptop, the
      cause found in Task 2 (or "not determined" with what was ruled out),
      and the before/after wall time of `review-gate.sh required 047`.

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
`_plan_index`, that runs a single `awk` over `"$pdir"/*.md "$pdir"/archive/*.md`
and prints one line per plan with frontmatter: path, id, title, and the
lowercased slug and title (awk `tolower`), tab-separated. It applies the same
frontmatter rules as `fm_get`, reset per file with `FNR == 1`: a line matching
`^---[[:space:]]*$` opens and then closes the block, the key must start the
line, and trailing whitespace is trimmed. `[[:space:]]` already covers `\r`,
which is how `fm_get` handles CRLF files today; match that, do not improve
on it. Active files come before archive files, matching the current glob
order, because `plan_file_for_id` returns the first match. `plan_file_for_id`
and `resolve_plan_ref` then loop over that output with
`while IFS=$'\t' read -r` and pure-bash comparisons. No bash 4 features:
the scripts also run on macOS's bash 3.2, so no `${var,,}`; the lowercase
fields come from awk. `_ref_whole_token_match` uses `${haystack//-/ }`
instead of `$(echo | tr)`. `normalize_id` stays a function for other
callers; the two hot loops normalize inline, using `$((10#$id))` only when
the id is all digits and the existing leading-zero strip loop otherwise
(today's `normalize_id` accepts any string).

A tab inside a title would shift the fields, so awk replaces tabs in both
title fields with spaces. Only matching uses those fields: `plan_title` and
`plan_label` keep reading the title through `fm_get`, so their output is
unchanged.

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

- Other per-line forks (`kv_get` in `review-gate.sh` `_type_cleared`,
  `repo_root` called via `$(...)`, which discards its cache). List them with
  rough launch counts in Implementation Notes as follow-up candidates; do not
  rewrite them here.
- The CRLF line endings that break sourcing the installed scripts (plan 101's
  area).
- Rewriting scripts in another language, or adding a cache file of plan
  metadata under `.mstack/`.
- Any change to antivirus, Defender, EDR or other security configuration.
- Raising the 300 s hook deadline.

## Tasks

1. Write `fork-bench.sh` (sourcing nothing from `lib.sh`; plain bash) and
   `git add --chmod=+x` it.
2. Run `bash skills/mstack-run/scripts/fork-bench.sh 20` in Git Bash and in
   WSL on this laptop; record both outputs in Implementation Notes. Time
   `review-gate.sh required 047` in Git Bash (`time`) as the "before" figure.
3. Add `_plan_index` and rewrite `plan_file_for_id`, `resolve_plan_ref` and
   `_ref_whole_token_match` as described in Design.
4. Extend `plan-ref-smoke.sh`: a fixture repo with 60 plan files and a
   `PATH` shim `awk` that appends to a counter file before exec'ing the real
   `awk`; assert at most 2 invocations for `plan_file_for_id 59`, for an
   unknown ID, and for a name-fragment `resolve_plan_ref`. Add fixtures for
   no frontmatter, empty `id:`, CRLF frontmatter, `id:` after the closing
   `---`, and the same ID in active and archive (active wins).
5. Run `plan-ref-smoke.sh`, then time `review-gate.sh required 047` again as
   the "after" figure.
6. Update the Windows note in `docs/rules/development-commands-detail.md`
   with the measured cause, per-launch costs and before/after timings.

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
- [manual] Before/after wall time of `review-gate.sh required 047` on the
  Windows laptop, recorded in Implementation Notes and the Windows note.
  Not a gate: timings depend on the machine and its load.
