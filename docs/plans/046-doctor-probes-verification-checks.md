---
id: 046
title: plan-doctor probes verification checks instead of just counting them
status: done
completed: 2026-12-10
reviewed: false
blocked-by: []
priority: 20
goal:
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-29
qa: automated
reviews:
  - type=eng verdict=approved date=2026-11-11 by=mstack-review
---

## Plain-English Summary

Every plan lists the checks that prove it worked. The plan checker used to
confirm only that such checks were written down, not that they could actually
run, so a plan could carry a test that was dead from the start and nobody found
out until after the work was done. This plan makes the checker try each check
safely, ahead of time, and say plainly which ones are broken, which ones simply
have not passed yet, and which ones it could not safely try.

**What changes in the code:** A small read-only probe tool reads a plan's
checks, runs only the ones it can prove cannot change anything, and labels each
one. The plan checker runs that probe for every plan and treats a provably
broken check as something that must be fixed before the plan is ready. A test
suite exercises the probe, including attempts to sneak a harmful command past
it.

## Requirements

`mstack-plan-doctor` validated (when this plan was written) only that a plan's
`## Verification` section contains at least one `[cmd]`/`[assert]`/`[status]`
check. That test is **existence, not workability**, and it was performed by an
LLM subagent reading prose — nothing in mstack parsed these checks
deterministically at the time.

So a plan can pass validation while its test oracle is dead on arrival:

- `python manage.py scan --dry-run --sites all` — neither flag exists on the CLI;
- `pytest tests/ -m browser -q` — the selector collects **zero** tests and exits
  0, so the check goes green while testing nothing;
- `test -n "$(ls docs/ -R | grep -i gpu)"` — matches nothing, because the docs it
  asserts on were never written;
- `test -f <path>` — on a path no task creates.

Each was caught by a human reading five plans. Each was detectable by
**execution**, in seconds, with no model reasoning. This is the same failure
family the 043/045 work already addressed from other angles: *a check that
cannot run is not a check that passed.*

**Acceptance criteria**

- [ ] `verify-lint.sh probe <plan>` extracts the declared checks and reports each
      as OK / BROKEN / PENDING / SUSPECT / UNPROBED / SKIP. PENDING (runs, its
      targets exist, does not pass yet — a post-condition on unimplemented work)
      is reported and never contributes to the exit code; it must NOT be folded
      into BROKEN (see `skills/mstack-plan-doctor/SKILL.md` Step 3.7).
- [ ] Exit `EXIT_VERIFY_BROKEN` (33) when any check is provably broken; 0
      otherwise. UNPROBED never contributes to the exit code.
- [ ] **A check is executed only when proven read-only.** Every command head —
      the first word plus the first word after any `|`, `;`, `&&`, `||`, `$(`,
      `(` — must be on an allowlist, and no redirect or backtick may appear.
      Anything else is UNPROBED.
- [ ] A pytest check that collects zero tests is BROKEN, not OK.
- [ ] A CLI flag appearing nowhere in the repo is reported SUSPECT (heuristic,
      non-blocking) — the only safe handle on the "flag does not exist" class:
      confirming a flag by running the CLI would execute project code, which
      the read-only allowlist in the AC above forbids.
- [ ] The summary states plainly that UNPROBED is not a pass.
- [ ] `plan-doctor` runs the probe per plan; BROKEN is a blocking finding for the
      Step 4b gate, SUSPECT and UNPROBED are reported and do not block.
- [ ] `verify-lint-smoke.sh` covers detection, the injection cases, and the
      pytest paths, and is wired into the commit-time suite run.

## Design

### Implementation status at eng review (2026-11-11)

The work this plan specifies has already shipped, ahead of the plan's own
completion bookkeeping: `34c52c4` (probe, smoke suite, exit code 33, Step 3.7,
commit-gate wiring, AGENTS.md suite line), then `203a526` (PENDING state),
`7dde985` ([assert] output expectations) and `7fbedec` (pipefail). Every
original non-manual Verification check passes on `35e8765`, and
`verify-lint-smoke.sh` reports 19/19, but those checks do not cover the two
defects below (the last Verification check is added for them).

The eng review found that the shipped code does **not** meet two acceptance
criteria. Executing this plan means fixing exactly these, then confirming every
other criterion against the shipped code. Do NOT rewrite or "re-implement" the
rest of the shipped files, and do NOT remove the PENDING state.

1. **[P1, security] The pytest branch bypasses the read-only gate (AC3).** In
   `cmd_probe`, the `pytest*|*' -m pytest'*|python*pytest*` case runs BEFORE
   `_safe_to_probe`, and `_pytest_collects` then does
   `eval "$c --collect-only -q"` on the whole check string. Reproduced on
   `35e8765` with a stub `pytest` on `PATH`: a plan check
   `` [cmd] `pytest x; touch <canary>` `` reported `OK (collects 1)` and
   created the canary. Since plan-doctor Step 3.7 probes every plan, any plan
   file can run arbitrary commands at doctor time on any machine with pytest
   installed. Fix: a pytest-shaped check must pass the same chaining /
   substitution / redirect / backtick rejection as everything else (only its
   leading head may be `pytest`/`python -m pytest`), else UNPROBED. Add a
   pytest-prefixed injection canary case to `verify-lint-smoke.sh` that fails
   if the canary is touched. The case MUST run with the stub `pytest` on
   `PATH` (`PATH="$STUB:$PATH"`, the stub section 4 already builds): without
   a `pytest` binary `_pytest_collects` returns `unknown` before reaching
   `eval`, so a case without the stub passes on the vulnerable code and proves
   nothing. Confirm the new case FAILS on the unfixed script before fixing.
2. **[P2] SUSPECT cannot fire for a committed plan (AC5).** `_unknown_flags`
   uses `git grep` over all tracked files, and the plan carrying the flag is
   itself tracked, so the flag always "exists" (e.g. `git grep -F -- --sites`
   matches only this plan file). The smoke case passes only because its fixture
   plan is uncommitted. Fix: exclude the plans directory (`docs/plans/` and
   `docs/plans/archive/`, or the resolved plans dir) from the flag search, the
   same exclusion `premise-lint.sh` makes for symbol search, and add a smoke
   case (named "committed-plan SUSPECT") where the fixture plan is committed in
   the temp repo. Confirm it fails on the unfixed script first.

Known and accepted, not in scope here: SUSPECT is computed only for UNPROBED
checks and only for long `--flags`.

### Safety is the load-bearing part

Check strings come out of a markdown file any agent can write, so the classifier
is a **security boundary**, not a convenience. A prefix match is not enough:
`grep foo bar; rm -rf ~` starts with `grep`. The rule is fail-closed — allowlist
every command head, ban redirects and backticks, and treat everything else as
UNPROBED. `eval` is then used deliberately to honor quoting (`grep 'two words' f`)
on a string already proven to contain no substitution, chaining, or redirect.

Deliberately excluded from the allowlist despite looking harmless: `sed` (`w`
writes files), `awk` (`system()`), `find` (`-exec`/`-delete`), `xargs`, `env`,
`sh`/`bash`, and every language runtime. `pytest` is excluded too — it gets the
`--collect-only` path rather than being run as written.

### Three states, and the third is the point

OK / BROKEN are the easy half. **UNPROBED must be reported as not-verified and
never read as approval** — an unprobed check silently treated as fine is exactly
the defect this plan exists to remove, rebuilt one layer up. Hence the summary
line: `UNPROBED is NOT a pass.`

**Files expected to change:**

- `skills/mstack-run/scripts/verify-lint.sh`: new, the probe.
- `skills/mstack-run/scripts/verify-lint-smoke.sh`: new, the suite.
- `skills/mstack-run/scripts/lib.sh`: `EXIT_VERIFY_BROKEN=33`.
- `skills/mstack-plan-doctor/SKILL.md`: Step 3.7 wiring + finding semantics.
- `skills/mstack-run/hooks/pre-commit` + `.githooks/pre-commit`: add the suite.
- `AGENTS.md`: list the suite.

**Out of scope:** probing `[status]` (network) and `[browse]` (needs a running
app); executing project code to enumerate real CLI flags; the other five items
from the same review (codex de-duplication, parallel fan-out, repo-invariant
checks, `review.autonomy`, cross-phase findings carry-forward) — each is its own
plan.

## Tasks

1. Add `EXIT_VERIFY_BROKEN=33` to `lib.sh`.
2. Write `verify-lint.sh`: extract, classify, probe, report.
3. Write `verify-lint-smoke.sh`, including the injection canary cases.
4. Wire Step 3.7 into `plan-doctor`, and the suite into the commit gate.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/verify-lint-smoke.sh`
- [cmd] `test -f skills/mstack-run/scripts/verify-lint.sh`
- [cmd] `test -x skills/mstack-run/scripts/verify-lint.sh`
- [assert] `grep -c "UNPROBED is NOT a pass" skills/mstack-run/scripts/verify-lint.sh`
- [cmd] `grep -q "repo-smoke" skills/mstack-run/hooks/pre-commit`
- [cmd] `grep -q "verify-lint-smoke" skills/mstack-run/scripts/repo-smoke.sh`
- [cmd] `grep -q "Step 3.7" skills/mstack-plan-doctor/SKILL.md`
- [cmd] `grep -q "pytest-prefixed" skills/mstack-run/scripts/verify-lint-smoke.sh`
- [cmd] `grep -q "committed-plan SUSPECT" skills/mstack-run/scripts/verify-lint-smoke.sh`
- [manual] confirm BROKEN reads as blocking and UNPROBED as not-a-pass in the doctor report

## Implementation Notes

Checks that run pytest now go through the same `_safe_to_probe` screen as every other check before the zero-collection probe runs, so a body such as `pytest x; <command>` comes back UNPROBED and is never run. The flag lookup behind SUSPECT now excludes active and archived plan files, so a committed plan no longer counts as evidence that its own flag exists. PENDING behaviour is unchanged. The new smoke cases fail on the pre-fix `verify-lint.sh` (the `pytest-prefixed` rejection case fails, exit 1) and pass after the fix (21/21). Verification check #5 was retargeted to two wiring checks because plan 101 moved the suite registry from the hook into `repo-smoke.sh`.

**Files changed:**

- `skills/mstack-run/scripts/verify-lint.sh` (modified)
- `skills/mstack-run/scripts/verify-lint-smoke.sh` (modified)
- `docs/plans/046-doctor-probes-verification-checks.md` (modified)

**Commit:** `4e8fdca` — `fix(mstack-run): screen pytest checks and ignore plan files in flag lookup`
