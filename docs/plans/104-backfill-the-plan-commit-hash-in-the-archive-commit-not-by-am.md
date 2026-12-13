---
id: 104
title: backfill the plan commit hash in the archive commit, not by amending
status: blocked
blocked-by: []
priority:
goal: backfill-the-plan-commit-hash-in-the-archive-commit-not-by-am
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-12
---

## Plain-English Summary

When mstack-run finishes a plan, it writes the work commit's hash into the
plan's notes and then amends that same commit to include the note. Amending
gives the commit a new hash, so the recorded hash always points at the
discarded pre-amend commit. Plans 046 (`4e8fdca`, real `102f029`) and 058
(`4a170e7`, real `3ea7c57`) both shipped with a dead hash; 047 is correct only
because its hash was written in the later archive commit instead. The outcome:
the hash in every completed plan names a commit that is actually on the branch.

**What changes in the code:** Step 7a stops amending the work commit. The hash
of the finished work commit is written into the plan's Implementation Notes as
part of the archive commit that already follows it, and the guardrail that
sanctions the one amend goes away.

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

Checks:
- ...
