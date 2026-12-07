<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

# Health-Gate Waivers Are Committed Before The Claim (plan 099)

A plan whose repo fails the health gate for reasons the plan did not cause used
to have no sanctioned way to finish; the only exit was hand-writing
`status: done`, which plans 036/038 exist to stop. A **waiver** is that
sanctioned exit: per plan, per health category, a `waivers:` frontmatter entry
(`key=value`, no spaces, written by `skills/mstack-run/scripts/waiver.sh
waive`). It is never a `reviews:` record and never touches `review-required`
or `needs-review`.

**Trust model (chosen by Matthew, implemented exactly): a committed approvers
file, and a waiver counts only if it sits in an earlier commit than the change
it waives. No signatures.** The approver list is the tracked
`<plans dir>/waivers/APPROVERS` (here `docs/plans/waivers/APPROVERS`), never
the gitignored `.mstack/` config, for the plan-043 reason. `waiver.sh check`
(exit `EXIT_WAIVER_INVALID`, 40) requires: unshallow, readable history; the
entry unchanged since its introducing commit W; W neither merge nor root (a
`--no-ff` merge that only one side's commits changed the plan through is looked
through to those commits; any other plan-changing merge is refused); the
approver listed at `W^` and still listed at the tip (removal revokes); W a
strict ancestor of the plan's LATEST claim commit; not expired (at most 30 days
from `date`, and `date` not after W's commit date); and for `baseline-delta` a
committed baseline unchanged since W, from the same extractor version, whose
`base-commit` is a full sha. Live checks read the waiver from `HEAD`,
never the working tree.

**Baseline-delta is the preferred mode and is a measurement; blanket is not.**
A baseline is captured once on a clean checkout (`waiver.sh capture-baseline`,
which runs `health-check.sh raw <cat>`, untruncated) and committed; at gate time
the untruncated head output is compared as a multiset of failure identities, so
one more instance of a known error is a regression. Extractors exist only for
`typecheck` (`tsc-v1`) and `shell` (`shellcheck-v1`); every other category is
blanket-only and must say why (`fallback=`). A `WAIVED` category is excluded
from the composite like `SKIPPED`, never scored 10; the verdict is
`PASS-WAIVED`, never `PASS`; all-blanket is `FAIL all-categories-waived`; all
waived with at least one delta is `PASS-WAIVED COMPOSITE:n/a`. A delta that
finds a new failure (or cannot parse the output) only un-waives the category:
it is scored normally and named in `FAILURES`, and does not force `FAIL` by
itself.

Where it is enforced: `health-check.sh` (WAIVED) and `result-gate.sh
assert-health-result --plan` at Step 7a (re-checks every listed waiver; does
not trust the block) on the honest path; the pre-commit hook on a staged
done-transition (an entry not in `HEAD` fails by definition; the Step 7a archive
rename of an already-done plan with an identical `waivers:` block passes); and
`review-gate.sh audit`, which flags waivers that fail the rule at EVERY done
commit of any plan whose history ever carried a waiver (so deleting the block
after a `--no-verify` completion does not hide it) and lists every plan `completed under waiver:` with approver and `ref`,
suffixed `re-claimed` when the waiver landed between two claims.

**Honest residual.** An agent with a shell can add itself to APPROVERS, commit
a waiver, and claim — three commits. Re-claiming (claim, fail, waive, claim
again) is both the legitimate path for a blocked plan and the laundering path,
which is why the audit always marks it. `result-gate.sh` re-checks waiver
provenance, not the delta itself: the `.mstack/waivers/*.delta` evidence is
written by the same run and is gitignored. What the rule buys is that a waiver
is deliberate, visible in history, and checkable afterwards; unlike
uncommitted work (plan 039), waiver provenance IS recoverable from history, so
the audit claim is real. `--no-verify` skips the hook as always; the audit is
the backstop. Lint/test/e2e/deadcode extractors are deferred to a follow-up.
