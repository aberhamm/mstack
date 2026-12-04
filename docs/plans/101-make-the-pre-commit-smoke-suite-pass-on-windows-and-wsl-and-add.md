---
id: 101
title: make the pre-commit smoke suite pass on Windows and WSL, and add seam-check-smoke to it
status: pending
blocked-by: []
priority:
goal: make-the-pre-commit-smoke-suite-pass-on-windows-and-wsl-and-add
allows-migrations: false
needs-review: none
created: 2026-12-04
---

## Plain-English Summary

Committing to this repo from a Windows laptop currently requires bypassing the
smoke suite, because several suites fail for environment reasons that have
nothing to do with the change being committed. A newly added smoke test
(seam-check) is also never run by the hook. The outcome: the suite runs green
on Windows Git Bash and on WSL, and covers seam-check.

**Evidence from 2026-12-03 (commits 0c19c23, 872cccf):** the same 8 suites
failed in a fresh WSL Ubuntu clone with and without the change:
health-reach, hook-env, premise-lint, rule-toggle, fixture-lint,
amendment-repass, result-gate, waiver. Known causes: `jq` is not installed
(result-gate and waiver fail closed on it), and the "disabled rule" cases print
`enabled` (rule-toggle, fixture-lint, amendment-repass). Under Windows Git
Bash, review-gate-smoke builds a mangled path
(`C:/.../mstack//c/Users/.../fixtures/review-gate/legacy-no-required.md`).
`seam-check-smoke` is absent from the suite list in `.githooks/pre-commit`
(line ~113). In WSL, the hook also resolves `review-gate.sh` from
`~/.claude/skills` (CRLF Windows copies) unless `MSTACK_SKILL_DIR` is set.

**What changes in the code:** Explain in plain English which parts of the
application need to be added, changed, or removed and how those changes produce
the outcome above. This is an explanation of the implementation, not a list of
tasks or file paths.

## Requirements

What user-visible problem does this solve? One paragraph. Be concrete: which
endpoint, which screen, which user. If you can't name a user, the plan is too
abstract to run unattended. Break it down further.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] ...
- [ ] ...
- [ ] ...

## Design

How will it work? Files expected to change. Schemas, types, contracts. Edge
cases the agent must handle. Anything that requires judgment goes here, not
in Tasks. Tasks is for execution; Design is for decisions.

**Files expected to change:**

- `path/to/file.ts`: what changes
- `path/to/other.ts`: what changes

**Out of scope:** name anything a sloppy agent might be tempted to also fix
but shouldn't.

## Tasks

Concrete, ordered execution steps. Each should be small enough to verify.

1. ...
2. ...
3. ...

## Verification

**Mandatory.** Every plan must have at least one executable check (`[cmd]`,
`[assert]`, or `[status]`). If you can't describe how to verify this plan
programmatically, it's not ready for autonomous execution. For purely visual
plans with no testable endpoints or commands, add `verification: health-only`
to the frontmatter.

Use the format `[type] description` where type is one of:
- `[cmd]`: run a shell command, assert exit code 0
- `[assert]`: run a command, assert output contains a string
- `[status]`: hit a URL, assert HTTP status code
- `[browse]`: browser-based check via gstack's /browse skill (requires gstack).
- `[manual]`: note for human review (skipped in automation, does not count
  toward the mandatory executable check requirement)

Checks:
- ...

<!--
## Implementation Notes

Appended automatically by mstack-run on completion. Do not write this
section manually — it is generated from the subagent's result block.

Contains: summary of what was implemented, files changed (modified vs
created), and the implementation commit hash with message.
-->
