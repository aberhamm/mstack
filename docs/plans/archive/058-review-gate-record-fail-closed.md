---
id: 058
title: make record fail closed on unwritable frontmatter and validate review-required tokens
status: done
completed: 2026-12-10
reviewed: false
blocked-by: []
priority: 24
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
created: 2026-07-30
qa: automated
---

## Requirements

Two confirmed fail-open bugs in `skills/mstack-run/scripts/review-gate.sh`,
both reproduced by live probes in temp repos.

(a) `cmd_record`'s rewriting awk (lines 626-647) only inserts the built
`reviews:` block when it sees the SECOND `---` fence (`fm==2 && !printed`). A
plan whose frontmatter is unclosed or missing gets NOTHING inserted — yet the
awk exits 0, the `mv` lands, line 654 prints `recorded: <type>=<verdict> ...`,
and the command exits 0. The single most safety-critical write in the
enforcement layer silently loses a verdict while reporting success.

(b) **DEFERRED — not in this plan's scope. See the Backlog amendment below.**
Retained for the record: `cmd_record` validates its own `type` argument (line
573, `eng|design|ceo|code`), but nothing validates the tokens inside
`review-required:` frontmatter, so `review-required: security` — or a typo like
`enng` — creates a gate no sanctioned actor can clear, since `record` rejects
the type and hand-editing `reviews:` is forbidden by plan 035.

**Correction (2026-08-06):** the original framing of (b) — "permanently
non-completable with no legible diagnosis" / "silently forever-open" — is
FALSE, and was the premise the deferral rested on. Verified against source:
`cmd_required` emits the bogus token, `_completable_check` (`review-gate.sh:202-214`)
loops it, `_type_cleared` finds no passing record, and the function returns 1
after printing `not completable: review 'security' has no passing record`. That
is fail-CLOSED with a legible diagnostic. (b) is a stuck-plan UX papercut — a
confusing message rather than a wrong one — not a safety hole.

**Acceptance criteria** (part (a) only — (b) is deferred)

- [ ] `record` against a plan with unclosed/missing frontmatter exits nonzero
      via `die`, leaves the plan file byte-identical, and never prints
      `recorded:`.
- [ ] After any successful rewrite, `record` re-reads the file via
      `review_entries` and `die`s if the just-recorded entry is absent
      (belt-and-suspenders on the awk exit signal).
- [ ] `review-gate-smoke.sh` gains cases for part (a) and for the absorbed
      `assert-committed` / `assert-work-committed` regressions (see the Triage
      amendment), and all suites pass.
- [ ] `review-gate.sh required <plan>` exits nonzero and prints nothing on
      stdout when `<plan>` does not resolve (part (c), see the 2026-12-07
      amendment). `cleared` and `assert-completable` on an unresolvable plan
      also exit nonzero, as they do today.

**Deferred, do NOT implement here:** token validation in `cmd_required` /
`_raw_required`. It is preserved in the Design section below for whoever
reopens it.

## Design

For (a): give the awk an `END { if (!printed) exit 3 }` block so a run that
never emitted the block signals failure; the existing `else` branch (line
649-652) already `die`s on nonzero awk exit and removes the temp file. Then,
after `mv`, re-read with `review_entries "$abs"` and grep for the exact
`type=$type verdict=$verdict` pair; `die "record: verify-after-write failed"`
if absent. Two independent signals — the awk's own accounting and an
end-to-end read-back — so neither is a single point of silent failure
(AGENTS.md plan-045 doctrine).

For (c): in `main`, resolve the target into a local before calling the
command, `target="$(_read_target "$1")" || exit 1`, for the `required`,
`cleared` and `assert-completable` branches (`review-gate.sh:1169-1185`).
Today each branch passes `"$(_read_target "$1")"` straight into the call, so
`die` only exits the substitution subshell and the command runs with an
empty path. Declare the local on its own line (`local target`) so the
assignment's status is not masked by `local`.

For (b) — **DEFERRED, retained as the design for whoever reopens it; do not
implement it in this plan.** Note the propagation caveat below is the reason
(b) was judged expensive relative to its payoff, and it remains the hard part:
add a validation loop in `cmd_required` and `_raw_required` — after
`_types_of` expansion, any token not in `eng|design|ceo|code` is a `die`
naming the token, the file, and the valid set. CRITICAL propagation caveat
(verified live): `set -e` does NOT make this fail closed on its own. Every
consumer of `$(cmd_required ...)` that matters — `_completable_check` (called
as `if _completable_check` / `if ! _completable_check` from
`cmd_assert_completable`, `cmd_hook_pre_commit`, `cmd_hook_pre_push`) — runs
with `set -e` SUSPENDED for its whole body (bash condition-context rule), so
the die exits only the substitution subshell, the assignment failure is
ignored, `required` comes back empty, and `[ -n "$required" ] || return 0`
reads the garbled plan as COMPLETABLE — the exact fail-open this plan
abolishes. Therefore each assignment site must check the substitution status
explicitly: `required="$(cmd_required "$file")" || { echo "not completable:
invalid review-required declaration in $file" >&2; return 1; }` in
`_completable_check`, and the same pattern anywhere else `cmd_required` /
`_raw_required` output is captured inside a conditionally-invoked function.
`cmd_audit`'s capture runs under active `set -e` (direct dispatch), so a
garbled CURRENT plan hard-aborts the whole audit until plan 060 rewrites it
with lenient per-plan handling and exit-code-aware status.sh — acceptable
interim (the abort is nonzero, i.e. closed, not open).
`needs-review`-derived tokens flow through the same check (its legal tags are
a subset).

Testing approach: unit-only

**Files expected to change:**

- `skills/mstack-run/scripts/review-gate.sh`: awk END guard + read-back in
  `cmd_record`; target resolution checked in `main` (part (c)).
- `skills/mstack-run/scripts/review-gate-smoke.sh`: new cases.

**Out of scope:** the downgrade-detection laundering hole (plan 059), audit
history recovery (plan 060), any change to the hooks' shipped source, any
change to `record`'s replace-in-place semantics (plan 062 owns supersession).

## Tasks

1. Add the `END { if (!printed) exit 3 }` guard to the `cmd_record` awk and
   confirm the existing failure branch cleans up and `die`s.
2. Add the post-`mv` read-back via `review_entries` + `die` on absence.
3. ~~Token validation in `cmd_required` / `_raw_required`.~~ **DEFERRED — do
   not implement.** See the Backlog amendment and the Requirements correction.
4. Extend `review-gate-smoke.sh`: (i) a temp plan with no closing `---` fence —
   `record` exits nonzero, file unchanged (compare before/after checksums),
   no `recorded:` on stdout; (ii) positive control: a valid plan still records
   and clears exactly as before; (iii) the absorbed regressions from the Triage
   amendment — `assert-committed` (exempt with no reviews entry, exit 25 when a
   recorded verdict sits dirty) and `assert-work-committed` (exit 28 on
   plan-attributable dirt, fail-closed on a missing baseline).
5. Part (c): resolve the target into a checked local in `main` for
   `required`, `cleared` and `assert-completable`, and add smoke cases whose
   labels contain `unresolvable`: each of the three against a plan id that
   does not exist exits nonzero, and `required` prints nothing on stdout.
6. Run the full smoke set and shell lint.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/review-gate.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/hook-chain-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [assert] `grep -c "verify-after-write" skills/mstack-run/scripts/review-gate.sh` — the post-mv read-back die exists (note: a grep on `printed` would be vacuous — that flag already appears 3x pre-implementation)
- [assert] `bash skills/mstack-run/scripts/review-gate-smoke.sh 2>&1 | grep -i "unclosed\|assert-committed\|assert-work-committed\|unresolvable"` — the part-(a), part-(c) and absorbed-regression cases run. Deliberately does NOT grep for "invalid token" / "security": that is deferred part (b), and a check naming output this plan will never produce is a check that can only fail.
- [assert] `bash skills/mstack-run/scripts/review-gate.sh required 999999; echo "rc=$?"` prints `error: cannot resolve plan: 999999` on stderr and a nonzero `rc=`, with nothing on stdout.

## Backlog amendment (2026-07-31)

SCOPE NARROWED. Ship part (a) only: make `record` fail closed when
frontmatter has no closing fence. Verified failure — the awk emits the block
only at `fm==2`, so a plan with an unclosed fence returns rc=0, prints
"recorded: eng=approved", and leaves the file byte-identical. An awk END
guard plus a read-back is roughly 15 lines.

Part (b), validating `review-required` tokens, is DEFERRED and should not
block this plan. A typo already fails CLOSED — `review-required: security`
makes `assert-completable` exit 23 with a legible diagnostic and `record`
refuse the type. It is a stuck-plan UX papercut, not a safety hole, and it
introduces a new `die` whose propagation through `_completable_check` is the
subtle part of this plan. Land (a) alone; reopen (b) separately if it ever
bites.

**Reconciliation (2026-08-06).** This amendment narrowed the scope but the
Requirements, Acceptance criteria, Design, Tasks, and Verification above still
described part (b) as in-scope — 120 lines above the amendment that retired it.
A worker reads the acceptance criteria as its test oracle and would have
implemented the deferred half. Those sections are now reconciled with this
amendment, and (b)'s false "silently forever-open" premise is corrected in
place (it fails closed and says why). Found by the plan-090 premise-attack
brief on its first live run; nothing about the narrowing decision itself
changed.

## Triage amendment (2026-07-31)

ABSORBS the `assert-committed` / `assert-work-committed` regression
cases from plan 063, which is dropped. Those two assertions run on every plan
and have zero coverage today; the residual belongs in the existing
`review-gate-smoke.sh` rather than in an eighth suite requiring registration in
the shipped hook source, the `.githooks/` copy, and AGENTS.md.

Add to this plan acceptance criteria: `review-gate-smoke.sh` gains cases for
`assert-committed` (exempt when no reviews entry, exit 25 when a recorded
verdict sits dirty) and `assert-work-committed` (exit 28 on plan-attributable
dirt, fail-closed on a missing baseline file). The pre-push rejection paths from
063 are NOT carried — this workflow does no automatic push, so they are the
least-exercised code in the enforcement layer.

## Scope amendment (2026-12-07)

ABSORBS part (c), found during the plan-doctor run on plan 101.
`review-gate.sh required <plan>` fails open when the plan does not resolve:
reproduced 2026-12-07 on HEAD `903a1a5`, `review-gate.sh required 999`
prints `error: cannot resolve plan: 999` on stderr, nothing on stdout, and
exits 0, which a caller reads as "no reviews required". Cause:
`main` calls `cmd_required "$(_read_target "$1")"`; `_read_target`'s `die`
exits only the command-substitution subshell, and `cmd_required` then runs
with an empty path, where `fm_get ... || true` yields an empty set.

`cleared` and `assert-completable` share the call pattern but already fail
closed (an empty path never clears and fails the `[ -f ]` check). They get
the same fix so the pattern cannot fail open again through a future edit.
The `assert-completable` gate itself was never affected. On Windows the same
symptom appears for every plan through the doubled-path bug in `repo_root`;
plan 101 fixes that cause, this part fixes the fail-open response to it.

## Implementation Notes

`cmd_record`'s awk now exits 3 when it never emits the `reviews:` block (`END { if (!printed) exit 3 }`), and also when non-comment text appears before the first fence, so a plan with no frontmatter cannot have its block written between two body horizontal rules; a leading HTML comment, as in the plan template, is still accepted. After the `mv`, `record` re-reads the file with `review_entries` and dies with `record: verify-after-write failed` unless the exact new entry is present. In `main`, `required`, `cleared` and `assert-completable` resolve the target into a checked `local target` and exit 1 when it does not resolve. Part (b) stays deferred. The new smoke cases (`unclosed`/`missing` frontmatter, three `unresolvable` cases) all fail against the pre-fix `review-gate.sh` and pass after the fix; the `assert-committed` and `assert-work-committed` regression cases cover existing behaviour.

**Files changed:**

- `skills/mstack-run/scripts/review-gate.sh` (modified)
- `skills/mstack-run/scripts/review-gate-smoke.sh` (modified)
- `CHANGELOG.md` (modified)
- `docs/plans/058-review-gate-record-fail-closed.md` (modified)

**Commit:** `4a170e7` — `fix(mstack-run): review-gate record and plan lookup fail closed`
