<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

# The Health Gate Never Silently No-Ops (plan 043)

**A health gate that did not run is not a health gate that passed.** Through
plan 039 the gate in this very repo had never scored a single plan: the `shell`
detector globbed `-maxdepth 3` while mstack keeps its scripts at depth 4, found
zero tools, and `die`d — and the worker, given exactly two branches (`PASS` →
continue, `FAIL`/`REGRESSED` → investigate) and no branch at all for "the
command crashed", improvised `HEALTH_VERDICT: SKIP` (not even a legal value)
and the orchestrator accepted the plan as passing.

The generalizable defect was the missing branch, not the glob. Three rules
follow, and the third is the one that actually enforces anything:

1. **Legal verdicts are a closed set:** `PASS`, `FAIL`, `REGRESSED`,
   `NO-TOOLS`, `NONE-DECLARED`, and (plan 099) `PASS-WAIVED`. `SKIP` is not a
   value. A crashed gate (nonzero
   exit, no parseable `VERDICT`) is a HARD FAILURE with reason
   `health-gate-unavailable` — never a skip, never a pass.
2. **Detection covers the whole repo surface, tracked AND untracked.** Workers
   never commit before the gate runs, so a `.sh` file a plan just created is
   untracked; linting only tracked files would skip exactly the code under
   test. The surface is git's own view of the working tree (`ls-files` ∪
   `ls-files --others --exclude-standard`), which inherits `.gitignore`
   semantics for the prune policy for free. There is no depth cap and no count
   cap — a cap reports PASS over scripts that were never linted, which is the
   same bug class in miniature.
3. **The orchestrator parses the health result; it does not trust it.**
   `mstack-run` Step 7a's first action is
   `scripts/result-gate.sh assert-health-result`, which rejects (exit `30`) any
   `STATUS: pass` block whose `HEALTH_VERDICT` is missing, unparseable, or
   anything other than `PASS`/`NONE-DECLARED`, or whose `HEALTH_COMPOSITE` is
   not a number (`n/a` only alongside `NONE-DECLARED`). The bug was an LLM
   improvising around an unhandled state; fixing it with more prose aimed at
   the LLM is the same material that already failed. The prose branch in
   `references/subagent-prompt.md` is the honest-path layer; this parse is the
   enforcement.

Plan 047 extends the rule to selectors: a gate whose selector excludes the
code under test is not a gate that passed. Plan-doctor runs `health-reach.sh
reach` to enumerate the configured runner's selected tests without running the
suite. A proven exclusion (`UNREACHABLE`) names the file and selector and
blocks with exit `34`. An uncreated file (`PENDING`) or an unsupported or
failed enumeration (`UNKNOWN`) is reported without blocking and is not
evidence that the gate would run that test.
