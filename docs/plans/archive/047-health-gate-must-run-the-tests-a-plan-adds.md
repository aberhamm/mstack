---
id: 047
title: health gate must prove it runs the tests a plan adds
status: done
completed: 2026-12-11
reviewed: false
blocked-by: []
priority:
goal: pipeline-hardening
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-29
qa: automated
reviews:
  - type=eng verdict=approved date=2026-11-11 by=mstack-review
---

## Plain-English Summary

When a plan adds a new test, the automatic quality check that runs after the
work is supposed to run that test too. In one real case the configured test
command carried a filter that quietly skipped the new test file, so the check
came back green while never touching the new code. This plan adds a check that,
before any work starts, asks whether the configured test command would even
pick up the test files a plan says it will add, and flags the plan when it
would not.

**What changes in the code:** A small tool reads the plan's list of files,
picks out the test files, asks the configured test runner to list (not run) the
tests it would execute, and reports each declared test file as reachable,
unreachable, not created yet, or unknown. The plan checker runs it per plan and
treats an existing-but-skipped test file as a blocking problem. A test suite
reproduces the original filter escape.

## Requirements

A plan can add a test that the configured health-gate command never executes,
and nothing notices. Observed live: a repo's `.mstack/config.json` test command
carried a `-k` filter that would have **excluded
`test_curl_cffi_impersonation_guard.py` entirely**. The gate ran, reported
green, and covered none of the new code.

This is plan 043's doctrine one level up. 043 fixed *zero tools detected* —
undeclared absence reading as "nothing required". This is the subtler case:
tools ARE detected, the command DOES run, and its selector silently excludes the
code under test. A gate that runs over the wrong files is not a gate that
passed, exactly as a check that cannot run is not a check that passed (046).

**Acceptance criteria**

- [ ] A deterministic check answers: "would the configured test command execute
      the test files this plan declares it adds?"
- [ ] It runs WITHOUT executing the suite — collection/enumeration only, so it
      is cheap enough to run at doctor time, before implementation.
- [ ] A declared-but-unreachable test file is a **blocking** finding naming the
      file and the selector that excludes it.
- [ ] Fails closed: if reachability cannot be determined (unknown runner, no
      collection mode), report UNKNOWN and treat as not-verified — never as
      covered. Silence here rebuilds the defect.
- [ ] Wired into `mstack-plan-doctor` so it runs per plan, and covered by a
      smoke suite.

## Design

### Implementation status at eng review (2026-11-11)

Most of this plan has already shipped, ahead of its completion bookkeeping, in
`56020fe`: `health-reach.sh reach` (REACHABLE / UNREACHABLE / PENDING / UNKNOWN,
exit `EXIT_HEALTH_UNREACHABLE=34`), `health-reach-smoke.sh` (7/7 on `35e8765`,
including the `-k` exclusion fixture), and the plan-doctor Step 3.8 wiring.
PENDING (declared test file not created yet) is a shipped, deliberate state:
reported, never blocking. Keep it.

What is NOT shipped, and is the remaining work when this plan executes:

1. Runner coverage. The shipped script supports `pytest` and `jest` only
   (`health-reach.sh` prints `supported: pytest, jest`). Add best-effort
   `go test -list .` and `vitest` enumeration as designed below, each with a
   smoke case using a stub binary (the same stub pattern
   `health-reach-smoke.sh` already uses for pytest). Any runner still
   unrecognized stays UNKNOWN.
2. **[P1] A collection failure reads as UNREACHABLE, not UNKNOWN (AC4).** In
   `_collect`, the pytest branch runs collection with `2>/dev/null )" || true`
   and always `return 0`. When collection itself fails (pytest missing,
   ImportError in a conftest, exit 127) the collected set is empty, so every
   EXISTING declared test file reports UNREACHABLE and the plan is blocked
   with exit 34 for a fault in the environment, not in the selector. Same for
   the jest branch. Fix: capture the collection exit status. For pytest, exit
   0 (tests collected) and exit 5 (no tests collected, a legitimate empty
   result) are valid collections and keep the REACHABLE/UNREACHABLE answer;
   any other nonzero status, or a missing runner binary, yields UNKNOWN for
   every declared file. For jest, any nonzero status yields UNKNOWN. Add a smoke case with a stub runner that
   exits 2 (collection error) and assert UNKNOWN, exit 0.
3. Design correction: `verify-lint.sh`'s `_pytest_collects` returns only a
   COUNT of collected ids, not the collected set, so "reuse `_pytest_collects`"
   below was never possible; the shipped `health-reach.sh` has its own
   `_collect`. Keep it that way; do not refactor the two together in this plan.
4. The AGENTS.md doctrine note. AGENTS.md lists the smoke suite but has no
   note extending the plan-043 section ("The Health Gate Never Silently
   No-Ops"). Add a short paragraph there: a gate whose selector excludes the
   code under test is not a gate that passed; UNREACHABLE blocks, PENDING and
   UNKNOWN report.

Do not rewrite the shipped pytest/jest paths.

Reuse, do not reinvent: `verify-lint.sh` already shells `pytest --collect-only`
and parses the collected set (`_pytest_collects`). The same mechanism answers
reachability — collect with the CONFIGURED command (filters included) and ask
whether the plan's declared new test files appear in the collected set.

Test files a plan adds are read from its `**Files expected to change:**` list,
filtered to test-shaped paths (`test_*.py`, `*_test.go`, `*.test.ts`, `*_spec.rb`).

Runner support, fail-closed by tier: `pytest --collect-only -q` (full support);
`go test -list .`, `vitest --run --reporter=json --coverage=false`, `jest
--listTests` (best-effort); anything else → UNKNOWN.

**Files expected to change:**

- `skills/mstack-run/scripts/health-reach.sh`: new; `reach <plan>` reports
  REACHABLE / UNREACHABLE / UNKNOWN per declared test file.
- `skills/mstack-run/scripts/health-reach-smoke.sh`: new; must include a
  `-k`-filter fixture reproducing the observed escape.
- `skills/mstack-run/scripts/lib.sh`: new exit code (next free: 34).
- `skills/mstack-plan-doctor/SKILL.md`: wire it in; UNREACHABLE blocks, UNKNOWN
  reports.
- `AGENTS.md`: doctrine note extending the plan-043 section.

**Out of scope:** changing anyone's test command; running the suite; coverage
measurement (reachability is not coverage — a collected test can still assert
nothing); non-test files.

## Tasks

1. Add the exit code to `lib.sh`.
2. Write `health-reach.sh`: parse declared test files, collect with the
   configured command, diff, report per file.
3. Write the smoke suite, including the `-k`-exclusion fixture.
4. Wire into plan-doctor with blocking/reporting semantics.

## Verification

Checks:

- [cmd] `test -f skills/mstack-run/scripts/health-reach.sh`
- [cmd] `test -x skills/mstack-run/scripts/health-reach.sh`
- [cmd] `bash skills/mstack-run/scripts/health-reach-smoke.sh`
- [assert] `grep -c "UNKNOWN" skills/mstack-run/scripts/health-reach.sh`
- [cmd] `grep -q "health-reach" skills/mstack-plan-doctor/SKILL.md`
- [cmd] `grep -q "vitest" skills/mstack-run/scripts/health-reach.sh`
- [cmd] `grep -q "go test" skills/mstack-run/scripts/health-reach.sh`
- [cmd] `grep -q "selector excludes the code under test" AGENTS.md`
- [cmd] `grep -q "collection error" skills/mstack-run/scripts/health-reach-smoke.sh`
- [manual] confirm the `-k` fixture reproduces the original escape before the fix

## Implementation Notes

`health-reach.sh`'s collector now separates "runner answered" from "runner failed". pytest exit 0 or 5 (5 = nothing matched) is a real answer; any other exit, a missing runner, or a failed Jest listing reports UNKNOWN / NOT VERIFIED with exit 0 instead of reading the empty list as UNREACHABLE (exit 34). Go and vitest are added. Go reports a file reachable only when package enumeration pins it to one test file, and an un-inferable `-run` is UNKNOWN. Vitest enumerates with `vitest list` rather than the plan's `vitest --run --reporter=json`, which would execute the suite (deviation, consistent with the list-only rule), and a configured gate that is itself `vitest list` reports UNKNOWN because it never runs tests. The plan-doctor runner-list bullet now names all four runners; Step 3.8 wiring is unchanged.

Verification: the new smoke cases fail against the pre-fix `health-reach.sh` ("collection failure regressions") and all 22 pass after. Manual check, real pytest 7.4.4 in WSL against the `-k` fixture: `-k "not impersonation"` is UNREACHABLE exit 34 both before and after (original escape reproduced and still caught); a `conftest.py` import error (pytest exit 4) was UNREACHABLE exit 34 before and is UNKNOWN exit 0 after.

**Files changed:**

- `skills/mstack-run/scripts/health-reach.sh` (modified)
- `skills/mstack-run/scripts/health-reach-smoke.sh` (modified)
- `skills/mstack-plan-doctor/SKILL.md` (modified)
- `AGENTS.md` (modified)
- `docs/rules/health-gate-never-silently-no-ops.md` (modified)
- `CHANGELOG.md` (modified)
- `docs/plans/047-health-gate-must-run-the-tests-a-plan-adds.md` (modified)

**Commit:** `a648967` - `fix(mstack-run): health-reach reports UNKNOWN on failed collection, adds go and vitest`
