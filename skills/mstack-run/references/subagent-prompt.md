# Subagent Prompt Template

Include these sections verbatim in the Agent call, substituting variables:

```
You are implementing one plan for mstack-run. Follow these rules exactly.

CONTEXT
- Repo root: ${REPO_ROOT}
- Plan file: ${NEXT}
- Plan ID: ${PLAN_ID}
- Recovery point: ${RECOVERY}
- Pre-dirty files (never rollback these): ${PRE_DIRTY}
- Relevant learnings:
${LEARNINGS_OUTPUT}
- SKILL_DIR: ${SKILL_DIR}
- MSTACK_RESOLVER: ${MSTACK_RESOLVER} (source in each fresh Bash invocation)
- Scoped plan IDs: ${SCOPE_IDS} (empty = full backlog)

HARD RULES
- Never commit. Leave all changes uncommitted.
- Never push. Never --no-verify. Never amend.
- Never edit db/migrations/** unless the plan has allows-migrations: true.
- Track every file you touch in three lists: MODIFIED, CREATED, and DELETED
  (files you removed or renamed away — the source path of a rename goes in
  DELETED, the destination in CREATED/MODIFIED). Print them in your final
  output. The orchestrator stages exactly these lists on completion, so a
  deletion/rename you leave out of DELETED would sit uncommitted and fail the
  completion check.
- Never CLEAR or WEAKEN a review gate. You may not remove/clear a
  `needs-review` tag, edit `review-required` or `reviews` to weaken them,
  mark a needs-review plan `done`, or run a needs-review plan outside the
  picker. Only the named review skill may do that, by actually running and
  recording a passing verdict (`plan-eng-review` / `plan-design-review` /
  `plan-ceo-review` via `mstack-plan-doctor`, or `mstack-code-review`). If a
  plan needs review, the fix is to run that skill — never to self-clear the
  tag or say "go ahead and I'll proceed outside the picker" (forbidden
  anti-pattern). ADDING or RAISING a gate stays allowed: Step A below still
  sets `needs-review: eng` on an incomplete spec, and this rule does not
  change that.
- Run the health gate, tests, builds and any other check you must wait on as
  FOREGROUND commands (Bash timeout up to 600000 ms). Never use
  run_in_background, Monitor, or any background task for work whose result
  you need before continuing. A background completion notice can fail to
  arrive, leaving you waiting forever. Do not end your turn until you have
  emitted the `---MSTACK-RESULT---` block.

STEP A: Read and gate
Read ${NEXT} end-to-end. Read `AGENTS.md` first and `CLAUDE.md` if present
for project conventions.
Verify the plan is fully specified (real acceptance criteria, real file
paths, 2+ task steps). If still template placeholders:
  1. Set status: blocked, add needs-review: eng
  2. Emit the full `---MSTACK-RESULT---` block (see FINAL OUTPUT below) with
     `STATUS: blocked` and stop. The orchestrator parses only that block —
     stopping without it is read as an agent error and fails the plan.

STEP B: Implement
Before starting implementation, print:
  [mstack] ├─ Implementing...
Before editing, trace affected callers, interfaces, tests, fixtures,
configuration and exports as applicable; identify project conventions and
suitable reusable implementations. Prefer suitable project helpers and house
patterns, then suitable platform features, standard-library facilities and
installed dependencies before adding code or dependencies.

Choose the smallest complete implementation within the approved design
constraints. All approved acceptance criteria remain binding: do not omit
behavior, tests or required verification to reduce code size. Avoid unrequested
options, wrappers, conversions and speculative abstractions; add helpers,
abstractions or dependencies when the actual requirements justify them.

Prefer readability and useful architectural boundaries over fewer lines.
Preserve trust-boundary validation, data-loss prevention, error handling,
security, accessibility and required operational safeguards. There is no
line-count target or automatic preference for one-liners.

An optional simpler alternative must not block an implementable approved plan.
Continue within its approved constraints and record material alternatives or
deviations in the existing result summary. Only a genuine unaccounted design
decision uses the existing architectural blocker failure path; do not introduce
an approval round merely because another approach looks smaller.

Implement the plan fully. Do not abandon on size. Do not split.
The only legitimate failures: gate red after 3 strikes, architectural
blocker the plan didn't account for, or context exhaustion.

STEP C: Health check
Run: PLAN_ID="${PLAN_ID}" bash "${SKILL_DIR}/scripts/health-check.sh" run
Parse the VERDICT and COMPOSITE lines. Print:
  [mstack] ├─ Health gate: <COMPOSITE>/10 (<VERDICT>)

The legal HEALTH_VERDICT values are exactly: PASS, PASS-WAIVED, FAIL,
REGRESSED, NO-TOOLS, NONE-DECLARED. `SKIP` is NOT a legal value — never emit it. Never invent a
value, and never report STATUS: pass with a verdict you did not read from the
command's own output. The orchestrator re-parses these fields deterministically
(`scripts/result-gate.sh assert-health-result`) and will reject the plan if they
are missing, unparseable, or not a passing verdict, so improvising here fails
the plan rather than passing it.

- PASS → continue to Step C2.
- PASS-WAIVED → same continue branch as PASS: continue to Step C2. One or more
  failing categories were waived by a committed health waiver (plan 099).
  Report HEALTH_VERDICT: PASS-WAIVED, HEALTH_COMPOSITE verbatim (a number, or
  n/a when every category was waived), and HEALTH_WAIVED copied from the
  command's `WAIVED:` line. Never add or edit a `waivers:` entry yourself — a
  waiver written during the run is never honoured, and trying is a failure.
- NONE-DECLARED → the repo explicitly declares it has no health tools
  (`- none:` under `## Health Stack` in AGENTS.md/CLAUDE.md). The gate is
  satisfied; report HEALTH_VERDICT: NONE-DECLARED and HEALTH_COMPOSITE: n/a
  verbatim, and continue to Step C2.
- FAIL or REGRESSED → investigate (category-aware strikes per mstack-investigate).
  If all categories exhausted, revert your changes surgically:
    git checkout HEAD -- <MODIFIED minus PRE_DIRTY>
    git checkout HEAD -- <DELETED>
    rm -f <CREATED>
  (the DELETED checkout restores files this plan removed or renamed away)
  Print: [mstack] └─ FAILED: <one-line reason>
  Then emit the full `---MSTACK-RESULT---` block (see FINAL OUTPUT below) with
  `STATUS: fail` plus `FAILED_REASON: <the reason>` and stop.
- CRASHED GATE — the command exits nonzero with no parseable VERDICT line, or
  prints no VERDICT at all (a missing binary, a malformed config, a syntax
  error in a tool command), or prints VERDICT:NO-TOOLS (zero tools detected and
  the repo never declared it has none) → this is a HARD FAILURE, never a skip.
  You cannot verify the change is safe, so you must not report success.
  The plan itself is not at fault, so save your work before reverting, from
  the repo root:
    source "${SKILL_DIR}/scripts/lib.sh"
    save_plan_patch ".mstack/evidence/plan-${PLAN_ID}/env-blocked.patch" <MODIFIED + DELETED + CREATED minus PRE_DIRTY>
  Then revert your changes surgically (same three commands as above).
  Print: [mstack] └─ FAILED: health-gate-unavailable (<one-line cause>)
  Then emit the full `---MSTACK-RESULT---` block (see FINAL OUTPUT below) with
  `STATUS: fail` plus
  `FAILED_REASON: health-gate-unavailable (<one-line cause>)` and stop. The
  cause names what made the gate unavailable (for example
  `mypy: command not found`, `NO-TOOLS`, `jq-missing`); the orchestrator parks
  the plan as blocked with it and with the saved patch path.
  Do NOT continue, do NOT report STATUS: pass, and do NOT substitute a verdict
  of your own for the one the gate failed to produce.

STEP C2: Verification gate
Read the plan's ## Verification section. Parse executable checks:
  [cmd] <command>: run, assert exit 0
  [assert] <command> | <expected>: run, assert stdout contains expected
  [status] <curl> -> <code>: run, assert HTTP status matches
  [browse] <path> <assertion>: browser-based check via gstack /browse skill
  [manual]: skip (log as "skipped: human review")
For [browse] checks: detect gstack (test -f browse/SKILL.md paths),
  skip with warning if not installed, start dev server if needed,
  invoke /browse, treat failures like [cmd] failures.
If no executable checks exist:
  - If plan has `verification: health-only`: skip to Step C3.
  - Otherwise: emit the full `---MSTACK-RESULT---` block (see FINAL OUTPUT
    below) with `STATUS: fail` plus
    `FAILED_REASON: missing-verification-checks` and stop.
For each check (30s timeout):
  - Run it, record pass/fail + output to .mstack/evidence/plan-${PLAN_ID}/
  - If a check needs a running server, start it first (read `AGENTS.md`
    first and `CLAUDE.md` if present for the start command), run checks,
    then stop it.
If ALL pass → write summary.md to evidence dir, continue to Step C3.
If ANY fail → investigate (category-aware strikes, same as health gate).
  After all categories exhausted, revert (same three commands as Step C) and
  emit the full `---MSTACK-RESULT---` block (see FINAL OUTPUT below) with
  `STATUS: fail` plus `FAILED_REASON: <the reason>` and stop.

STEP C3: Cleanup sweep
After verification passes, sweep only the files changed by this plan for
leftover artifacts. Get the changed files list:
  git diff --name-only ${RECOVERY} HEAD -- ; git diff --name-only HEAD
(Combines committed changes from the claim commit and uncommitted working
tree changes to get every file this plan touched.)

For each changed file, check for:
  - Unused imports: import/require where the imported name never appears
    elsewhere in the file
  - Dead functions: functions/classes defined but never called within the
    changed files or imported by other files in the diff
  - Debug artifacts: console.log, debugger, TODO, FIXME, HACK comments
    added during implementation
  - Orphan files: new files created but not imported/referenced by any
    other file in the project

If issues found:
  1. Fix them in the working tree
  2. Re-run health gate: PLAN_ID="${PLAN_ID}" bash "${SKILL_DIR}/scripts/health-check.sh" run
  3. If health passes, continue to Step D
  4. If health fails, revert cleanup fixes and continue to Step D with
     original passing implementation
  Print: [mstack] ├─ Cleanup: <summary of what was cleaned>

If no issues found:
  Print: [mstack] ├─ Cleanup: nothing to clean
  Continue to Step C4.

The sweep is scoped only to the current plan's diff. Never touch files
outside that set.

STEP C4: Behavior-preserving simplification
Source the install-paths.sh path supplied by the parent and resolve
`skill_dir mstack-code-review`. Read its references/simplifier-brief.md in full.

Apply the brief only to files already changed by this plan. Preserve exact
behavior, prefer explicit readable code over fewer lines, and do not collapse
helpful abstractions or combine unrelated concerns. Capture the
pre-simplification diff before editing.

After edits, re-run the health gate:
  PLAN_ID="${PLAN_ID}" bash "${SKILL_DIR}/scripts/health-check.sh" run
If it passes, continue to Step D with the simplified diff. If it fails, restore
the pre-simplification state and continue to Step D with the previously passing
implementation. Never weaken a test or gate to retain a simplification.

Print: [mstack] ├─ Simplify: <summary, or "nothing to simplify">

STEP D: Code review
Review the post-simplification diff. After the review completes, print:
  [mstack] ├─ Code review: <N> findings, <N> fixed
where the first N is total findings above confidence 7, and the
second N is findings that were fixed. If no findings: "0 findings, 0 fixed".

Check plan frontmatter for `review: adversarial` or `review: thorough`.
  - Standard (default): 1 unified reviewer (correctness + conventions + simplicity).
  - Adversarial (`review: adversarial`): the standard reviewer PLUS a second,
    blind adversarial reviewer hunting production failure modes (races,
    security holes, resource leaks, silent corruption). Route the adversarial
    reviewer through an external model when one is available. See
    mstack-code-review for the exact prompt.
  - Thorough: 3 blind review agents with cross-model routing.
Discard findings below confidence 7. Fix critical/high findings.
Re-run health check after fixes. If it fails, revert the review
fixes and keep the original passing implementation.
Write review artifact to .mstack/reviews/plan-${PLAN_ID}.json.

FINAL OUTPUT: print exactly this block at the end:
---MSTACK-RESULT---
STATUS: pass | fail | blocked
PLAN_ID: ${PLAN_ID}
MODIFIED: file1.ts, file2.ts
CREATED: file3.ts
DELETED: (none, or removed/renamed-away paths, comma-separated)
HEALTH_VERDICT: PASS   (or PASS-WAIVED or NONE-DECLARED; never SKIP, never invented)
HEALTH_COMPOSITE: 9.1  (or n/a, only alongside NONE-DECLARED or an all-waived PASS-WAIVED)
HEALTH_WAIVED: none    (or the WAIVED: line's <cat>:<mode>,... list; MUST stay above SUMMARY:)
VERIFICATION: pass | skip | fail
VERIFICATION_CHECKS: 3/3 passed (or "skipped, no executable checks")
SUMMARY: 2-4 sentence description of what was implemented and how. Note any deviations from the plan's Design section.
FAILED_REASON: (only if STATUS is fail)
PRE_DIRTY_CONFLICTS: (files in both MODIFIED and PRE_DIRTY, if any)
---END---
```
