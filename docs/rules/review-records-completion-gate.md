<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

# Review Records and the Completion Gate

A plan flagged for review must not be markable done/cleared until that review
has actually been performed and RECORDED. The deterministic mechanism lives in
`skills/mstack-run/scripts/review-gate.sh` (plan 034). It is fail-closed: any
ambiguity resolves to "required" / "not completable", never open.

**End-to-end invariant:** authoring declares required reviews
(`review-required`, stamped once and never shrunk) → only the named review
skills record verdicts (`review-gate.sh record`, plan 035) → completion
refuses to proceed until every required verdict is recorded passing
(`assert-completable`, plan 036) → a recorded `reviewed`/`reviews`/
`review-required` state can never be silently downgraded
(`assert-no-downgrade`, plans 034/036). Each link is enforced by a distinct
mechanism; breaking any one link breaks the invariant.

`mstack-run` Step 7a runs `assert-completable "$NEXT"` as the very first
action of its success path — before the `status: done` write, the archive,
and the `mstack/plan-${PLAN_ID}-done` tag — and aborts the whole sequence on
a nonzero exit: it sets `status: blocked` and `needs-review:` to the
still-open type(s) (re-using `pick-next.sh`'s existing skip-on-non-`none`
mechanism, not a new one, so the picker doesn't loop on the same plan) and
commits only the plan file. `needs-review` can carry `code` here — an
unresolved code-review finding has no automated remediation path the way
eng/design/ceo do via `mstack-plan-doctor` Step 5, so it needs a human to
re-run `mstack-code-review` or fix and re-record. It also runs
`assert-no-downgrade "$NEXT"` before writing `reviewed`/`review-required`/
`reviews`; at Step 7a this is normally inert (`reviewed: false` is a fresh
add on a plan's first completion, not a downgrade) but the same call is what
refuses a later out-of-band `reviewed: true → false` edit. Fixture/smoke
plans (e.g. `bin/mstack-codex-smoke`'s `001-create-hello`) are authored with
`needs-review: none` and no `review-required`, so they have an empty
required set and the gate is naturally a no-op for them — no path-based
exemption exists or is needed. `mstack-status` and `mstack-plan-doctor`
independently re-check `review-gate.sh` per pending/blocked plan with a
declared requirement and surface an open gate as a blocked/gate-open state,
so it's visible before a completion attempt, not just at completion time.

**This is anti-forgetfulness, not anti-adversary.** Step 7a only stops an
agent that runs the honest completion path. An agent that skips Step 7a and
hand-writes `status: done` plus `git tag` bypasses this check
entirely — wiring the assertion into Step 7a does not, by itself, make
completion unbypassable. That hole is closed at the write layer by the
plan-038 git hook (`.githooks/pre-commit` + `pre-push`, installed via
`core.hooksPath`), which rejects such a commit/tag regardless of how it was
produced, with `review-gate.sh audit` as the retroactive backstop. Treat
034/035/036 as the honest-path layer and 038 as the enforcement layer; see
**Layered Enforcement Model (plan 038)** below for the full four-layer model
and its honest residual.

Three distinct frontmatter fields, do not conflate them:

- `needs-review:` — MUTABLE remaining-work tracker (`none | eng | design | ceo`
  and comma combinations). The picker skips plans whose value is non-`none`;
  reviewers flip it as work completes.
- `review-required:` — IMMUTABLE declared gate list (subset of
  `eng,design,ceo,code`), stamped once at authoring and NEVER cleared or shrunk.
  It lists the review types that must be recorded passing before completion.
- `reviews:` — the SINGLE SOURCE OF TRUTH the gate trusts, a block of compact
  one-line records (values never contain spaces):

  ```
  reviews:
    - type=eng verdict=approved date=2026-07-04 by=agent
    - type=code verdict=pass date=2026-07-04 by=mstack-code-review
  ```

  `type ∈ eng|design|ceo|code`; `verdict ∈ approved|changes-requested|pass|fail`.
  eng/design/ceo clear the gate with `approved`; `code` clears with `pass`. A
  `code` review records `fail` when any critical/high finding remains unfixed
  after review (mapped from the `findings_*` counts by
  `code_verdict_from_findings` in `lib.sh`), else `pass`. An absent `code`
  record is an OPEN gate. The `.mstack/reviews/plan-<id>.json` file is a derived,
  NON-authoritative cache; the gate never trusts it.

Fail-closed rules that must not be softened:

- ABSENT `review-required` ≠ empty required set. When the field is absent the
  gate derives the required set from `needs-review` (any non-`none` tag). Legacy
  plans without the field are non-completable until backfilled
  (`review-gate.sh backfill <plan> | --all`).
- `assert-completable <plan>` exits 0 only if every required review has a passing
  record; missing/garbled records are non-completable.
- `assert-no-downgrade <plan>` diffs the working tree against committed `HEAD`
  and fails on `reviewed: true→false`, a removed `reviews:` record, or a
  shrunk/emptied `review-required`. A plan not yet in `HEAD` has no baseline, so
  it passes (nothing to downgrade from).
- **"Weaker" means easier to complete, not less approving.** A STRICTER verdict
  on a recorded type (`approved → changes-requested`, `pass → fail`, or any
  other non-passing token) is accepted: it only re-opens the gate, and plan 037
  requires that verdict committed. What stays refused is the record vanishing
  (withdraw an approval by recording a non-passing verdict, never by deleting
  the entry) and an open gate reading cleared again with no new passing record
  (a non-passing entry deleted so an older approval stands). Both directions
  are judged by the same `_type_cleared` the completion gate uses; there is no
  second "verdict strength" table to drift from it. Residual, stated plainly:
  "new passing record" is a verbatim line comparison against `HEAD`, so a
  hand-edit that rewrites a verdict to a passing one — or deletes the
  non-passing entry and alters the old approval line by so much as a space —
  is indistinguishable from a recorded re-review at this layer. Only the last
  entry of a type vanishing counts as a removed record. Who may write a
  passing verdict stays plan-035 prose plus the audit.

`review-gate.sh` exit codes: `23` = not completable, `24` = downgrade detected,
`25` = approved but uncommitted, `26` = enforcement hook missing/stale
(`assert-hook-installed`), `27` = retroactive audit found an offender
(`audit`) — all defined in `lib.sh`; do not collide with pick-next 10-19,
seam-check 20, resolve_plan_ref 21-22.
