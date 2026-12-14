---
id: 064
title: Health verdict hardening — a failing tool can no longer yield PASS
status: done
blocked-by: []
priority: 23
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

The health gate runs each configured tool (typecheck, lint, tests, e2e, dead
code, shell lint), gives each a score from 0 to 10, and passes the plan when
the weighted average is at least 7.0 and no category scored 0. A tool that
exits with an error but prints output the scorer does not recognise still
scores 7. So a mypy run that found a type error, next to a passing test
suite, gives `VERDICT:PASS COMPOSITE:8.6`, and a test suite with one failing
test out of a hundred gives `VERDICT:PASS` as well. The failure is named on
the `FAILURES:` line, which no step reads. The outcome: a failing typecheck,
test or e2e run that no waiver covers always fails the gate, and a tool that
fails with output the scorer cannot parse scores 4, not 7.

Two smaller defects ride along. Without jq, the gate cannot read any
`health.*` setting (every one is three levels deep), so it ignores the
configured commands and reports `NO-TOOLS` or `config-unreadable`, which
point the operator at the wrong fix; it will say `jq-missing` instead. And
`json_get`'s jq-less two-level reader uses a gawk-only `match()` form that
does not parse under macOS awk, mawk, or the awk in omp's shell on this
laptop, so `rules.<key>` toggles cannot be read there.

**What changes in the code:** `health-check.sh`'s `score_category` scores an
unparsed failure 4, `cmd_run` forces `FAIL` for an unwaived failing
typecheck, test or e2e category and names a missing jq, and `lib.sh`'s
`json_get` two-level awk reader uses portable awk.

**Out of scope:** making lint, dead-code or shell failures hard failures
(they stay score-based); changing `result-gate.sh` or the legal verdict set;
three-level jq-less reads in `json_get`; e2e scoring and weight
unification (already landed, see Requirements).

## Requirements

Who hits it: every `/mstack-run` health gate (Step 5) in a repo whose
typecheck is not TypeScript, whose test runner reports partial pass counts,
or whose lint output does not contain the words error or warning. Measured
2026-12-13 in a throwaway clone of this repository, Git Bash, jq present,
weights at the defaults (typecheck 20, lint 15, test 25, e2e 20, dead code
10, shell 10), each fixture a fresh git repo with only the commands below
configured in `.mstack/config.json`:

| Fixture | Today | After this plan |
|---|---|---|
| A. typecheck prints `app.py:3: error: Incompatible return value type` and exits 1; test `true` | `VERDICT:PASS COMPOSITE:8.6 TYPECHECK:7 FAILURES:typecheck`, rc 0 | `VERDICT:FAIL`, `TYPECHECK:4`, rc 0 |
| B. test prints `99 passed, 1 failed` and exits 1; lint `true` | `VERDICT:PASS COMPOSITE:8.0 TEST:7 FAILURES:test`, rc 0 | `VERDICT:FAIL`, `TEST:7`, rc 0 |
| C. lint prints `a.py:1:8: F401 os imported but unused` and exits 1; test `true` | `VERDICT:PASS COMPOSITE:8.8 LINT:7 FAILURES:lint`, rc 0 | `VERDICT:PASS`, `LINT:4`, composite about 7.7, rc 0 |
| D. jq hidden from `PATH`; test command configured | `VERDICT:NO-TOOLS FAILURES:no-tools-detected`, rc 31 (the configured command was never read) | `VERDICT:FAIL COMPOSITE:n/a FAILURES:jq-missing`, rc 36 |
| E. jq hidden; `go.mod` present, nothing configured | `VERDICT:FAIL FAILURES:config-unreadable`, rc 36, message says run `config.sh reset` | `FAILURES:jq-missing`, rc 36 |

Why the gate passes A and B: `score_category` counts only TypeScript's
literal `error TS` for typecheck and scores any count under 10 as 7, even
zero with a nonzero exit; test and e2e score 7 for a pass rate above 95%;
lint, dead code and shell score 7 for a nonzero exit with no matched
diagnostic. The verdict rule in `cmd_run` fails only on a composite under
7.0 or a category at exactly 0.

Why D and E: `config.sh health-snapshot` without jq falls back to `cmd_get`,
and `json_get`'s awk fallback returns 1 for any path deeper than two levels.
Every `health.commands.*` and `health.weights.*` key is three levels deep, so
the commands read as empty and the weights as unreadable. A jq-less run
therefore never reaches scoring, and the `if has_jq` guard around the
REGRESSED check in `cmd_run` can never take its false branch. The earlier
version of this plan asked for a `REGRESSION_CHECK:skipped-no-jq` line in
that branch; it could never print, so the jq-less defect is fixed where it
actually shows (D, E) and the dead guard is removed.

Why `json_get`: its two-level awk reader calls `match($0, /re/, a)`, a gawk
extension. Measured 2026-12-13: omp's built-in awk on this laptop stops with
`expected ) instead of ,` (rc 2) and `gawk --posix` with `match: third
argument is a gawk extension` (rc 1); Git Bash's gawk reads the value. The
reader is not dead code: `rule_enabled` reads `rules.<key>`, two levels by
design (see the comment above `rule_enabled` in `lib.sh`), through it. A
portable `sub()` extraction gives the same value under every awk [measured:
`rules.premise` → `false`, `rules.x` → `on`, under omp's awk and `gawk
--posix`].

Already landed, removed from scope: e2e scoring and the single weight source
(the 2026-07-31 backlog amendment, from plan 065). Commit `6ebf7ed`
added `test|e2e)` to `score_category`, the e2e score slot, and `weight_for`
reading every weight through `config.sh` with no literals;
`health-score-smoke.sh` cases 1-6 pin it, and README's redistribution claim
is now true (`health-gate-spec.md`, "A category with no detected tool reports
`SKIPPED`").

Acceptance criteria:

1. An unwaived typecheck category whose command exits nonzero gives
   `VERDICT:FAIL`, whatever the composite (fixture A).
2. An unwaived test category whose command exits nonzero gives
   `VERDICT:FAIL`, even when its parsed pass rate is above 95% (fixture B).
3. An unwaived e2e category whose command exits nonzero gives
   `VERDICT:FAIL`, even when its parsed pass rate is above 95%.
4. "Unwaived" means `cmd_run` did not mark the category `WAIVED`. A failing
   typecheck under a valid blanket waiver, next to passing lint and shell,
   gives `VERDICT:PASS-WAIVED` with a numeric composite and
   `TYPECHECK:WAIVED`; the existing "039 shape" case in `waiver-smoke.sh`
   still gives `PASS-WAIVED`.
5. For typecheck, lint, dead code and shell, a nonzero exit with zero parsed
   diagnostics scores 4, not 7 (fixtures A and C). A nonzero exit with
   parsed diagnostics keeps today's count-based score.
6. A failing lint, dead-code or shell category alone does not force `FAIL`:
   the verdict follows the composite and any-zero rules (fixture C stays
   `PASS` at `LINT:4`).
7. The composite is computed by the same formula over the same scores:
   `health-score-smoke.sh` case 5 (composites 7.0 and 9.4 with a failing
   e2e) still passes, and a forced `FAIL` still prints its numeric
   `COMPOSITE:`.
8. The `run` output keeps its keys, order and `FAILURES:` format; no new
   output line is added.
9. Exit codes are unchanged: a scored verdict (including a forced `FAIL`)
   exits 0, `NO-TOOLS` 31, `config-unreadable` and
   `internal-no-active-weight` 36.
10. Without jq on `PATH`, a repo that declares `- none:` under
    `## Health Stack` still gives `VERDICT:NONE-DECLARED`, exit 0.
11. Without jq on `PATH`, every other `run` prints `VERDICT:FAIL`,
    `COMPOSITE:n/a`, `FAILURES:jq-missing`, exits 36
    (`EXIT_HEALTH_INTERNAL`), and runs no tool command (fixtures D and E).
12. The REGRESSED check in `cmd_run` has no `has_jq` guard, and its
    drop-of-1.0 rule is unchanged.
13. Without jq, `json_get` reads a two-level key under a POSIX awk: for a
    config whose `rules` object holds `"premise": false`, `json_get <file>
    rules.premise` prints `false`. Today it prints nothing and awk reports a
    syntax error.
14. `health-gate-spec.md` states the new FAIL rule, that a waiver note
    (`waiver-delta-regressed`, `-noncomparable`, `-invalid`) on typecheck,
    test or e2e now fails the gate, and `jq-missing` under the exit-36
    bullet; `lib.sh`'s `EXIT_HEALTH_INTERNAL` comment names `jq-missing`.
15. The fixture A case in `health-score-smoke.sh` fails against today's
    `health-check.sh` and passes after; the worker records the failing run
    in Implementation Notes.
16. `CHANGELOG.md` records the change under Unreleased, Fixed.

## Design

**Scoring.** In `score_category`, the typecheck, lint, deadcode and shell
branches each return 4 when `exit_code` is nonzero and the parsed count is
0, before the count thresholds. The thresholds only grade a failure the
scorer could parse. `test|e2e` already scores an unparsed failure 4 and is
not changed. The score stays the dashboard number; it does not decide hard
failures.

**Hard failures.** `cmd_run` already appends a category to `failures` when
`exit_code` is nonzero and `is_waived` is false. At that point, also set a
`hard_fail=true` flag when the category is `typecheck`, `test` or `e2e`. In
the verdict block (the branch with a numeric composite), FAIL when the
composite is under 70, any active category scored 0, or `hard_fail` is
true; otherwise PASS, or PASS-WAIVED when something was waived. The
all-waived branch is unchanged (no unwaived category exists there). A
category whose waiver did not apply (`waiver-delta-regressed`,
`-noncomparable`, `-invalid`, `-error`) has `is_waived=false`, so for these
three categories it now fails the gate; for lint, dead code and shell it
still follows the composite. REGRESSED only replaces PASS or PASS-WAIVED,
so a forced FAIL is never overwritten.

**Missing jq.** In `cmd_run`, reorder the empty-tool-list handling so the
`- none:` early return comes first, then this check runs for every
remaining run (tool list empty or not), then the NO-TOOLS exit; all of it
before `weight_for` and the run loop, so no tool runs and
`config-unreadable` cannot fire first:

```bash
has_jq || emit_failure "jq-missing" \
  "jq is not on PATH. Every health.* setting is three levels deep and cannot
   be read without it, so configured commands and weights are invisible.
   Install jq and re-run."
```

`emit_failure` already prints `VERDICT:FAIL`, `COMPOSITE:n/a`, the
`FAILURES:` line and exits `EXIT_HEALTH_INTERNAL`, which Step 7 handles as
`health-gate-unavailable`. With jq guaranteed past that point, drop the
`if has_jq; then … fi` wrapper around the REGRESSED computation and keep
its body.

**`json_get`.** Replace the two `match(…, a)` calls and the `a[1]` use in
the two-level reader with a copy of the line and one `sub()`:

```awk
in_block && $0 ~ "\""k2"\"" {
  v = $0; sub(/^[^:]*: */, "", v); gsub(/[," \t]/, "", v); print v; exit
}
in_block && /}/ && !/[{]/ { in_block = 0 }
```

`/: *(.+)/` matched from the first colon, so stripping through the first
colon gives the same value. `!/[{]/` replaces `!/\{/`, which `gawk
--posix` warns about. One-level and three-level behaviour is unchanged.

**Tests.**

- `health-score-smoke.sh`, using its existing fixture helpers: fixture A
  (`VERDICT:FAIL`, `TYPECHECK:4`), fixture B (`VERDICT:FAIL`, `TEST:7`), an
  e2e of `sh -c "echo 99 pass 1 fail; exit 1"` with a passing lint
  (`VERDICT:FAIL`, `E2E:7`), and fixture C (`VERDICT:PASS`, `LINT:4`). Write
  fixture A first and run it against the unchanged script; it must fail.
  Fixture C is the control that keeps lint score-based: without it, AC 1
  can be met by failing every nonzero exit.
- `health-score-smoke.sh`, jq hidden: a wrapper directory of the tools
  `health-check.sh` needs, built the way `waiver-smoke.sh` case L3 builds
  its `NOJQ` directory (it must add at least `git`, `tee`, `tail`, `tr`,
  `cut`, `find`, `mkdir`, `sort`), asserting first that `PATH="$NOJQ"
  command -v jq` fails. Cases: fixture D gives `FAILURES:jq-missing` and
  rc 36, and a marker file the configured command would create does not
  exist; a fixture with `- none:` in an `AGENTS.md` `## Health Stack`
  section gives `VERDICT:NONE-DECLARED`.
- `waiver-smoke.sh`, with its fixture helpers: a new repo whose typecheck
  output is `$WF_TSC_BASE` (failing) and whose lint and shell outputs are
  empty, a committed blanket typecheck waiver and a claim; `run` gives
  `PASS-WAIVED`, a numeric `COMPOSITE:` and `TYPECHECK:WAIVED`. This is the
  control for AC 4: without it, a hard-fail flag set before the waiver
  check passes every other case.
- `rule-toggle-smoke.sh`: in a subshell that sources `lib.sh`, redefines
  `has_jq` to return 1, and puts first on `PATH` an `awk` wrapper that runs
  `gawk --posix` when the system awk is gawk and the system awk otherwise
  (macOS awk and mawk already reject the gawk form), `json_get` on a
  multi-line config with `"rules": { "premise": false }` prints `false`.

**Files expected to change:**

- `skills/mstack-run/scripts/health-check.sh`: `score_category` unparsed
  failure score; `cmd_run` hard-fail flag, verdict rule, `jq-missing`, the
  REGRESSED guard.
- `skills/mstack-run/scripts/lib.sh`: `json_get` two-level reader; the
  `EXIT_HEALTH_INTERNAL` comment.
- `skills/mstack-run/scripts/health-score-smoke.sh`: the cases above.
- `skills/mstack-run/scripts/rule-toggle-smoke.sh`: the POSIX-awk case.
- `skills/mstack-run/scripts/waiver-smoke.sh`: the waived-typecheck case.
- `skills/mstack-run/references/health-gate-spec.md`: PASS and FAIL
  bullets, the waiver-notes sentence, the exit-36 bullet.
- `CHANGELOG.md`: Unreleased, Fixed.

**Out of scope:**

- Hard failures for lint, dead code or shell.
- `result-gate.sh`, and the legal verdict set (`PASS`, `PASS-WAIVED`,
  `FAIL`, `REGRESSED`, `NO-TOOLS`, `NONE-DECLARED`).
- `waiver.sh` and the waiver rules.
- Three-level jq-less reads in `json_get` (plan 066, skipped: jq ships on
  both machines).
- Reading the `FAILURES:` line anywhere new.
- A `result-gate.sh` smoke suite (plan 067, dropped; its two live cases are
  ACs 1 and 11 here).

Testing approach: unit-only

## Tasks

1. Add the fixture A case to `health-score-smoke.sh`; run it against the
   unchanged `health-check.sh` and record the failure.
2. `score_category`: unparsed-failure score of 4 in the four branches.
3. `cmd_run`: `hard_fail` flag, verdict rule, `jq-missing` check, remove the
   REGRESSED `has_jq` guard.
4. Add fixtures B, C, the e2e case and the jq-hidden cases to
   `health-score-smoke.sh`, and the waived-typecheck case to
   `waiver-smoke.sh`.
5. `lib.sh`: portable two-level `json_get`; update the
   `EXIT_HEALTH_INTERNAL` comment. Add the POSIX-awk case to
   `rule-toggle-smoke.sh`.
6. Update `health-gate-spec.md` and `CHANGELOG.md`.
7. Run Verification from Git Bash.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/health-score-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/rule-toggle-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/result-gate-smoke.sh`
- [cmd] `bash -n skills/mstack-run/scripts/health-check.sh && bash -n skills/mstack-run/scripts/lib.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/health-check.sh skills/mstack-run/scripts/lib.sh skills/mstack-run/scripts/health-score-smoke.sh skills/mstack-run/scripts/rule-toggle-smoke.sh skills/mstack-run/scripts/waiver-smoke.sh`
- [cmd] `! grep -nF '/, a)' skills/mstack-run/scripts/lib.sh`
- [cmd] `! grep -nF 'if has_jq; then' skills/mstack-run/scripts/health-check.sh`
- [cmd] `grep -q 'jq-missing' skills/mstack-run/references/health-gate-spec.md && grep -q 'jq-missing' skills/mstack-run/scripts/lib.sh`

## Eng Review (2026-12-13)

### Decision ledger

No decisions needed: every finding had one clear fix.

Corrections applied (native outside review, no `codex` on this machine;
probes ran in a throwaway clone under Git Bash):

- The plan had no `**What changes in the code:**` or `**Out of scope:**`
  summary lines and cited `health-check.sh` and `lib.sh` by line numbers
  that have drifted; rewritten to the readiness format, functions named
  instead (High).
- The failing-today proof was a `[manual]` step; fixtures A-E were
  measured, and fixture A is now a smoke case that must fail first (High).
- `REGRESSION_CHECK:skipped-no-jq` could never print: without jq the run
  stops at `NO-TOOLS` or `config-unreadable` before scoring (fixtures D,
  E). The real jq-less defect, configured commands silently ignored and the
  wrong fix suggested, becomes `FAILURES:jq-missing`; the dead guard is
  removed, and the new output line is dropped (High).
- The `json_get` change carried from plan 066 said "delete the dead
  branch". The branch is live under gawk and is how `rule_enabled` reads
  `rules.<key>` without jq; deleting it would turn off rule toggles on a
  jq-less gawk machine. The gawk-only `match()` is removed either way; a
  portable `sub()` keeps the reader working everywhere (Medium).
- The 2026-07-31 backlog amendment (absorb plan 065) is already done in
  `6ebf7ed`; removed from scope with the evidence in Requirements (Medium).
- The verdict set now includes `PASS-WAIVED` (plan 099); the hard-fail rule
  is defined against `is_waived`, a waived-typecheck smoke case controls
  it, and the spec sentence that waiver notes "do not force FAIL" is
  updated for typecheck, test and e2e (Medium).
- Test-category failures above a 95% pass rate also passed the gate
  (fixture B), and e2e shares that rubric; both are in the hard set (Medium).
- The two amendment sections are folded into the body above (Low).

Overlap with plan 068: its triage amendment (2026-07-31) narrows it to five
items in `status.sh`, `checkpoint.sh`, `health-reach.sh` and
`review-gate.sh`, and drops the `kv_get` glob item; none of the five edits
`lib.sh` or `health-check.sh`. 068's older Tasks and Verification still
name a `kv_get` guard and an `EXIT_STALE_SEAM=20` constant in `lib.sh`;
neither touches `json_get` or the `EXIT_HEALTH_INTERNAL` comment. The
`json_get` change and the `EXIT_HEALTH_INTERNAL` comment belong to this plan
alone.

Checked with no finding: no existing smoke assertion flips (the failing-e2e
cases in `health-score-smoke.sh` already expect `FAIL` or assert only the
composite; `waiver-smoke.sh`'s regressed and noncomparable cases are shell
and assert no verdict); `result-gate.sh` accepts the same verdicts; Step 7
already routes exit 36 to `health-gate-unavailable`.

Approval readiness: PASS.

### What already exists

- `emit_failure` in `health-check.sh` prints the structured FAIL block and
  exits 36; `jq-missing` reuses it.
- `cmd_run` already computes `is_waived` and the `failures` list per
  category; the hard-fail flag is set in the same place.
- `waiver-smoke.sh` case L3 already builds a jq-free tool directory.
- `health-score-smoke.sh` already has the fixture repo, `write_config`,
  `field` and `scaled` helpers.

## Implementation Notes

`score_category` scores 4 for a nonzero typecheck, lint, deadcode or shell
exit with no parsed diagnostic, and `cmd_run` forces `VERDICT:FAIL` for an
unwaived nonzero typecheck, test or e2e run while still printing a numeric
composite. The jq check now sits after the `- none:` return and before
NO-TOOLS: a missing jq gives `FAIL`, `COMPOSITE:n/a`, `FAILURES:jq-missing`,
exit 36, and no tool runs; the `has_jq` guard around REGRESSED is gone.
`json_get` reads two-level keys with POSIX `sub()` instead of gawk's
three-argument `match()` (old and new readers match on every key callers
use, under gawk, mawk and `gawk --posix`). Before the fix, fixture A against
the old `health-check.sh` printed `TYPECHECK:7`, `FAILURES:typecheck` and
`VERDICT:REGRESSED` instead of FAIL. Health gate PASS 7.0; 9/9 verification
checks passed (`waiver-smoke.sh` 70/70 under WSL; under Git Bash it stops at
its existing line-141 `file://` shallow clone, before the new case, at HEAD
too). Worker review found one low issue (SC2337 pipe race in the new
`rule-toggle-smoke.sh` case), fixed; the independent reviewer approved with
no findings at confidence 7 or above.

**Commit:** `485c29b` - `fix(health): a failing tool can no longer pass the health gate`
