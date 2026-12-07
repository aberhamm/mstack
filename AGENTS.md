# mstack Agent Guide

This repository is the source for MStack, a plan-driven autonomous workflow
framework distributed as agent skills.

## Canonical Instructions

- Keep shared project instructions in `AGENTS.md`.
- Keep `CLAUDE.md` as a thin compatibility shim that imports this file with
  `@AGENTS.md`.
- Do not duplicate long-lived workflow rules across both files.
- When adding agent-specific notes, keep the shared rule here and put only the
  agent-specific exception in that agent's file.

## Repository Shape

- `skills/mstack-*` contains the skill source directories.
- `skills/mstack-run/scripts/` contains deterministic shell helpers used by
  multiple skills.
- `skills/mstack-run/references/` contains long-form references loaded on
  demand by `mstack-run`.
- `.codex/agents/` contains Codex custom agent adapters for MStack worker and
  reviewer subagents.
- `docs/plans/` contains this repo's implementation plans; archived completed
  plans live under `docs/plans/archive/`.
- `setup` links MStack skills into a recognised agent skill directory, or the
  configured Skillshare source for a development checkout.

## Skill Routing

When a user request matches an MStack workflow, use the matching skill:

- "create a plan for...", "plan out...", "break this down" ->
  `mstack-plan-multi`
- "validate plans", "check the backlog", "are plans ready" ->
  `mstack-plan-doctor`
- "review the backlog", "reprioritize", "reorder plans", "groom",
  "triage" -> `mstack-backlog`
- "run the plans", "execute the backlog", "start the loop" -> `mstack-run`
- "where are we", "what's next", "backlog status" -> `mstack-status`
- "configure mstack", "change health weights" -> `mstack-config`
- "show learnings", "what patterns" -> `mstack-learned-patterns`
- "stash this", "save for later", "come back to this", "not ready to plan" ->
  `mstack-stash`
- "handoff", "save session state" -> `mstack-handoff`
- "resume from handoff", "load handoff", "pick up where I left off" ->
  `mstack-handoff` in resume mode
- "wrap up the session", "end-of-session review", "harvest this session
  before we close" -> `mstack-wrap-up`. The axis is TERMINAL vs
  CONTINUATION: route here only when the session is *ending* and its context
  should be mined for the repository. Non-examples, because neighbors own
  adjacent phrasing: "wrap this up for now", "come back to this", "save this
  thread for later" -> `mstack-stash` (an unresolved thread, parked);
  "handoff", "save session state", "I'm stepping away" -> `mstack-handoff`
  (continuation, packaged for the next session). "Wrap up" on its own never
  steals a continuation request — check which side of the axis the user is on.

## Not Every Change Needs a Plan

The routing table above says which skill handles a request that *is* MStack
work. It does not say every change is MStack work. **Being in a plan-driven
repo is not a reason to plan every edit.** A plan file plus a doctor pass plus
an execution iteration is real overhead; spending it on a typo fix costs more
than the fix and buries the actual backlog in noise.

**If the change is small enough to just make, make it.** Typos, a one-line
fix, a doc or comment correction, a config value, a rename, a missing test,
tightening prose in a skill — do the work and say what you did. Do not offer
to write a plan first, and do not scaffold one "for the record."

Reach for a plan only when at least one of these is true:

- The work splits into steps that must land in a specific order.
- It touches a seam other work depends on, or carries real rollback risk.
- It genuinely needs an eng/design/CEO review before implementation.
- The user wants it *queued* for autonomous execution rather than done now.

None of those true? It is an errand, not a plan. Just do it.

**This matters most right after a plan or a goal completes.** That moment —
`[mstack] Done.`, or a plan just tagged — is when the pull toward "I'll add a
plan for that" is strongest and least justified. Follow-ups surfacing there
(polish the wording, rename the helper, fix the small thing review turned up,
delete the scaffolding) are follow-ups. Make them directly, commit them
normally, and mention them in the wrap. Queue a plan only if the follow-up is
itself plan-sized by the test above.

When you are genuinely unsure, prefer doing the small thing and saying "this
seemed too small for a plan — say the word and I'll queue one instead." That
is cheaper to reverse than an unwanted plan file is to retire.

## Review Records and the Completion Gate

A plan flagged for review must not be done/cleared until the review is performed and RECORDED. Fail-closed: any ambiguity resolves to "required" / "not completable".

- Chain: `review-required` (immutable, never shrunk) -> only named review skills record verdicts (`review-gate.sh record`) -> `assert-completable` -> `assert-no-downgrade`. `reviews:` frontmatter is the single source of truth the gate trusts; `.mstack/reviews/*.json` is a non-authoritative cache. `needs-review` (mutable), `review-required` (immutable) and `reviews:` are three distinct fields; do not conflate them.
- Absent `review-required` != empty set (legacy plans are non-completable until `review-gate.sh backfill`). "Weaker" means easier to complete: a stricter verdict is accepted, a vanished record is refused.
- `mstack-run` Step 7a runs `assert-completable` first, before `status: done`, archive and tag. This is anti-forgetfulness, not anti-adversary; the plan-038 hook is the enforcement layer.
- `review-gate.sh` exit codes: 23 not completable, 24 downgrade, 25 approved-but-uncommitted, 26 hook missing/stale, 27 audit offender (defined in `lib.sh`; do not collide with pick-next 10-19, seam-check 20, resolve_plan_ref 21-22).

Full text: [`docs/rules/review-records-completion-gate.md`](docs/rules/review-records-completion-gate.md). Read when touching `review-gate.sh`, review records or the completion gate.

## Layered Enforcement Model (plan 038)

Completion enforcement is four independent layers; never treat one as the whole story: (1) picker = convenience, (2) Step 7a gate = honest-path check, (3) tracked `.githooks/` pre-commit/pre-push = write-time barrier (fails open on ordinary commits, closed on a plan done-transition; `ensure-hook-installed` repairs once), (4) `review-gate.sh audit` = retroactive backstop for `--no-verify` and out-of-band edits.

- Honest residual: hooks are local and bypassable, so the model is deterrent + detectable, NOT unbypassable. State it plainly; claim no more.

Full text: [`docs/rules/layered-enforcement-model.md`](docs/rules/layered-enforcement-model.md). Read when changing hooks, audit or any completion enforcement.

## Approved Plans Are Always Committed (plan 037)

A plan with >=1 recorded `reviews:` entry (any verdict) must be committed; its plan file may not stay dirty. Check: `review-gate.sh assert-committed <plan>` (exit 25 if dirty). Plans with no recorded verdict are exempt. Only the plan file is checked (`.mstack/reviews/*.json` is gitignored).

- `mstack-plan-doctor` Step 5 commits right after recording; `mstack-run` runs `assert-committed` before delegating (auto-heals once, else blocks); `mstack-status`/`mstack-backlog`/`mstack-plan-doctor` audit for approved-but-uncommitted plans.

Full text: [`docs/rules/approved-plans-committed.md`](docs/rules/approved-plans-committed.md). Read when touching `assert-committed` or plan-doctor/run commit sites.

## Completion Requires the Work Committed (plan 039)

Done implies the declared work product is committed. `review-gate.sh assert-work-committed <plan>` (exit 28) fails when (porcelain set minus the persisted `PRE_DIRTY` baseline) is non-empty, and fails closed on a missing baseline or unreadable git status. It never auto-`git add`s; Step 7a commits, the worker never does. The honest-path Step 7a check is the only real enforcement: pre-commit hooks and the audit cannot detect uncommitted work, so do not claim they do.

- **Only the named review skills write review records or clear gates** (plan 035): plan-eng/design/ceo-review via `mstack-plan-doctor` Step 5, and `mstack-code-review`. No worker, nor `mstack-run`, may run `review-gate.sh record`, edit `review-required`/`reviews` to weaken a gate, mark a needs-review plan done, or run one outside the picker. Never offer to self-clear `needs-review`; run the named review skill. Raising a gate is allowed for any actor.

Full text: [`docs/rules/completion-requires-work-committed.md`](docs/rules/completion-requires-work-committed.md). Read when touching Step 7a, `assert-work-committed` or the result contract.

## The Health Gate Never Silently No-Ops (plan 043)

A health gate that did not run is not a gate that passed.

1. Legal verdicts are a closed set: `PASS`, `FAIL`, `REGRESSED`, `NO-TOOLS`, `NONE-DECLARED`, `PASS-WAIVED`. `SKIP` is not a value; a crashed gate (nonzero exit, no parseable `VERDICT`) is a hard failure `health-gate-unavailable`.
2. Detection covers the whole repo surface, tracked AND untracked (`ls-files` plus `ls-files --others --exclude-standard`); no depth cap, no count cap.
3. The orchestrator parses the result and does not trust it: `result-gate.sh assert-health-result` (exit 30) at Step 7a rejects a missing/unparseable `HEALTH_VERDICT` or non-numeric `HEALTH_COMPOSITE`.

Full text: [`docs/rules/health-gate-never-silently-no-ops.md`](docs/rules/health-gate-never-silently-no-ops.md). Read when changing health-gate detection, verdicts or `result-gate.sh`.

**Zero-tools policy: BLOCK UNLESS DECLARED.** Zero tools across ALL categories
(not "one empty category" — a JS repo with typecheck+lint+test and no `.sh`
files is fine) makes a plan **not completable**: `health-check.sh run` emits
`VERDICT:NO-TOOLS` and exits `EXIT_HEALTH_NO_TOOLS` (31). The single escape
hatch is an explicit declaration — a `- none:` entry in the `## Health Stack`
section of a **tracked** guidance file (`AGENTS.md`/`CLAUDE.md`):

```markdown
## Health Stack

- none: no automated health tools in this repo
```

which yields `VERDICT:NONE-DECLARED`, exit 0, completable.

The declaration MUST live in tracked project guidance and is deliberately NOT
readable from `.mstack/config.json` — `.mstack/` is gitignored, so a declaration
there would be invisible to review, per-checkout, and gone on a fresh clone,
making "explicit declaration" mean "whatever happened on this machine". That is
the same invisible-state class this rule abolishes.

**This mirrors the review-gate doctrine already in force** — "ABSENT
`review-required` ≠ empty required set... non-completable until backfilled".
Config absence means UNDECLARED, not empty, and undeclared fails closed. One
rule, not two.

## Health-Gate Waivers Are Committed Before The Claim (plan 099)

A waiver (`waivers:` frontmatter, written by `skills/mstack-run/scripts/waiver.sh waive`) is the only sanctioned exit for a plan whose repo fails the health gate for reasons it did not cause. Never hand-write `status: done`.

- Trust model: the tracked approvers file `docs/plans/waivers/APPROVERS`; a waiver counts only if it sits in an earlier commit than the claim it waives, is at most 30 days old, and the approver is listed at `W^` and at the tip. `waiver.sh check` exits 40 on an invalid waiver. Live checks read `HEAD`, not the working tree.
- Prefer `baseline-delta` (a committed baseline; extractors exist only for `typecheck` and `shell`) over blanket. WAIVED categories are excluded from the composite; verdict is `PASS-WAIVED`, never `PASS`.
- Enforced by `health-check.sh`, `result-gate.sh assert-health-result --plan`, the pre-commit hook, and `review-gate.sh audit` (which marks re-claimed waivers). Honest residual: an agent with a shell can self-approve in three commits; the audit makes it visible, not impossible.

Full text: [`docs/rules/health-gate-waivers.md`](docs/rules/health-gate-waivers.md). Read when touching waivers, `waiver.sh` or the APPROVERS file.

## Permission Not To Block Is Not Instruction Not To Ask (plan 045)

- A non-blocking rule never implies silence: when one layer may not gate on a state, no other layer may hide it. Gating and reporting are separate decisions.
- Discriminate look-alike states deterministically: `review-gate.sh plan-authored <plan>` exits `0` for AUTHORED (surface it) and `EXIT_PLAN_SCAFFOLD` (32) for a pristine scaffold. The polarity is inverted on purpose; do not "fix" it. Only that exact code buys silence; anything else means ask.
- A fail-safe default is where dead code hides: a component with one must say which mode it is in (wrap-up prints `REVIEW_GATE=<path|none>`), and a helper run as `bash "$HELPER"` is resolved with `-r`, not `-x`.

Full text: [`docs/rules/permission-not-to-block.md`](docs/rules/permission-not-to-block.md). Read when adding a fail-safe default or touching `plan-authored`.

## An Uncited Factual Premise Is a Finding (Rule 1, plan 088)

`skills/mstack-run/scripts/premise-lint.sh lint <plan>` (run by `mstack-plan-doctor` Step 3.9) classifies each acceptance criterion: CITED-UNRESOLVED (blocks, exit 37), UNCITED (reported; plan-doctor Step 4b blocks it only after its own auto-fix round fails), CITED-OK, NO-PREMISE.

- Symbol content search EXCLUDES `docs/plans/` (else every citation self-resolves); the surface is tracked plus untracked files. Shell syntax, shell keywords and implausible multi-segment paths are not citations.
- Resolve an UNCITED by adding the real citation or rewriting the AC; deleting the signal word is not a resolution. The detector is a word list that over- and under-matches: tune it in place, add no second mechanism.
- `rules.*` toggles (`config.sh set rules.<key> false`; keys `citation_or_finding`, `tui_fixture`, `premise_brief`, `amendment_repass`): two levels only, fails OPEN (only an exact `false` disables), and every consumer prints its mode via `rule_mode_line`.

Full text: [`docs/rules/uncited-factual-premise.md`](docs/rules/uncited-factual-premise.md). Read when touching `premise-lint.sh`, its calibration or the `rules.*` toggles.

## A Pane-Dependent Plan Must Attach a Real Capture (Rule 3, plan 089)

A plan whose logic keys on terminal screen content must attach a real capture under a `fixtures/` path. `skills/mstack-run/scripts/fixture-lint.sh lint <plan>` (plan-doctor Step 3.10) prints exactly one verdict line whose first token is `FIXTURE-MISSING` (blocks, exit 38), `FIXTURE-UNDATED` (reported), `FIXTURE-OK` or `NOT-APPLICABLE`; later text is free-form, and the line is printed unconditionally.

- Unlike `verify-lint.sh`/`health-reach.sh`, this blocks on a declared-but-absent capture on purpose: a capture is an input, not an output. Do not "simplify" that back.

Full text: [`docs/rules/pane-dependent-plan-capture.md`](docs/rules/pane-dependent-plan-capture.md). Read when touching `fixture-lint.sh` or pane-dependent plans.

## Independence of Style Is Not Independence of Attention (Rule 4, plan 090)

A unanimous cross-model clearance is evidence about the BRIEF, not the plan: the differentiator is the mandate. Shipped briefs carry Rule 4's adversarial directives; `brief-content-smoke.sh` pins them because Rule 4 is prose. Disabling Rule 1 degrades Rule 4's targeting but breaks nothing. Toggle: `rules.premise_brief`.

Full text: [`docs/rules/independence-of-attention.md`](docs/rules/independence-of-attention.md). Read when editing cross-model review briefs.

## Nobody Reviews The Reviewer (Rule 2, plan 091)

Amendments folded in during review must be re-checked: plan-doctor calls `capture`, a re-pass runs, and `assert-rechecked` gates `ready` (Step 6). A plan with no capture records exits 0, which is absence of evidence, not clearance. There is no write-time hook and no audit for amendments; claim none. Toggle: `rules.amendment_repass` (`amendment-repass-smoke.sh` covers it).

Full text: [`docs/rules/nobody-reviews-the-reviewer.md`](docs/rules/nobody-reviews-the-reviewer.md). Read when touching amendment re-pass or `assert-rechecked`.

## Plan Citation Convention

No agent-facing output emits a bare plan ID. Every citation of a plan —
in a printed progress line, a status dashboard, a blocked/crash message,
a learnings header, or a table row — renders `NNN: Title` (the plan's
zero-padded id, a colon, its frontmatter title). Use the `plan_label`
helper in `skills/mstack-run/scripts/lib.sh` (or an equivalent
already-known id/title pair) to build the string; never print a plan id
on its own and make the reader open the repo to learn what it is. When a
message lists several dependency ids (e.g. "blocked by 026"), render each
one as `026: Title`.

Machine identifiers are exempt and MUST stay bare — do not "helpfully"
rewrite them: git commit message subjects and bodies, the
`mstack/plan-${PLAN_ID}-done` git tag, machine-readable JSON fields
(e.g. `plan_id` in checkpoint or `.mstack/reviews/plan-*.json`), and
evidence path names (e.g. `.mstack/evidence/plan-032/`). These are parsed
by scripts or `git`, not read as prose; adding a title would break the
parser or the identifier's shape.

## Compatibility Rules

- Treat `AGENTS.md` as the primary project guidance file for Codex.
- Treat `CLAUDE.md` as a compatibility import file for Claude Code.
- When skills need to read project guidance, support both `AGENTS.md` and
  `CLAUDE.md`.
- Resolve installed assets with `skills/mstack-run/scripts/install-paths.sh`,
  bootstrapped relative to the loaded skill. An explicit `MSTACK_SKILL_DIR`
  takes precedence, then sibling skills, then personal compatibility paths.
  Do not derive shared resources from checkout ancestry: copies have no such
  layout. Hooks use `mstack.skillDir`, recorded by setup/init, with repository
  and personal paths as relocation fallbacks.
- Prefer agent-neutral wording in shared MStack instructions. Call out
  Claude-only or Codex-only behavior explicitly when the behavior differs.

## Development Commands

Run focused checks after changing shell helpers:

```bash
bash -n skills/mstack-run/scripts/*.sh bin/mstack-update-check setup
shellcheck skills/mstack-run/scripts/*.sh bin/mstack-update-check setup
bash bin/mstack-update-check-smoke.sh
```

The smoke suites. Run **all** of them after touching anything under `scripts/`;
each is self-contained, deterministic, and takes seconds:

```bash
bash skills/mstack-run/scripts/script-mode-smoke.sh    # shipped scripts are 100755
bash skills/mstack-run/scripts/review-gate-smoke.sh
bash skills/mstack-run/scripts/verify-lint-smoke.sh    # incl. the injection cases
bash skills/mstack-run/scripts/health-reach-smoke.sh   # gate-covers-declared-tests invariant
bash skills/mstack-run/scripts/health-score-smoke.sh   # every detected category reaches the composite
bash skills/mstack-run/scripts/wrapup-scan-smoke.sh
bash skills/mstack-run/scripts/plan-ref-smoke.sh
bash skills/mstack-run/scripts/hook-chain-smoke.sh
bash skills/mstack-run/scripts/pick-next-smoke.sh     # picker exit-code contract, dep parsing, ordering
bash skills/mstack-run/scripts/premise-lint-smoke.sh  # the four citation classes + the plans-dir exclusion
bash skills/mstack-run/scripts/rule-toggle-smoke.sh   # rules.<key> fails OPEN; only an exact false disables
bash skills/mstack-run/scripts/fixture-lint-smoke.sh  # pane-dependent plans block without a real capture
bash skills/mstack-run/scripts/brief-content-smoke.sh # the shipped briefs still carry Rule 4's directives
bash skills/mstack-run/scripts/amendment-repass-smoke.sh # a P2 amendment cannot reach ready un-re-checked
bash skills/mstack-run/scripts/wrapup-ending-smoke.sh # wrap-up executes findings + the unconditional close-or-handoff ending
bash skills/mstack-run/scripts/handoff-spawn-smoke.sh # spawn carries the orchestrator role; cctrl failures surface; restore
bash skills/mstack-run/scripts/install-paths-smoke.sh # installed assets, adapters, and hooks
bash skills/mstack-run/scripts/result-gate-smoke.sh   # Step 7a health-result parse, incl. PASS-WAIVED
bash skills/mstack-run/scripts/waiver-smoke.sh        # waiver history rule (a)-(g), delta, hook, audit
```

Other useful checks:

```bash
bash skills/mstack-run/scripts/config.sh show
bash skills/mstack-run/scripts/status.sh
bash skills/mstack-run/scripts/pick-next.sh
bin/mstack-codex-smoke
bash bin/mstack-setup-smoke
ruby bin/mstack-metadata-check
ruby bin/mstack-metadata-smoke
bash bin/mstack-hook-isolation-smoke
```

- **A new script must be committed executable** (`100755`): `chmod +x <path> && git update-index --chmod=+x <path>`. `script-mode-smoke.sh` guards it.
- The `pre-commit` hook runs the registered suites when the staged set touches an executable surface (dev guard in this repo only). Edit it at its SHIPPED SOURCE `skills/mstack-run/hooks/pre-commit`, then `cp` it to `.githooks/pre-commit`; an edit made only in `.githooks/` is clobbered.
- Run fixture suites from hooks only in a child environment with Git's `git rev-parse --local-env-vars` unset.
- Do NOT run `./setup` merely to sync the hook; use `cp`. `pick-next.sh` exit `10` (all plans done) is expected for an empty backlog.

Full text: [`docs/rules/development-commands-detail.md`](docs/rules/development-commands-detail.md). Read when adding a script, editing hooks, or running `./setup`.

## MStack Modifying MStack Runs Manually First

This repository is the one place where the tool under change is also the tool
running the change. A plan that edits the picker, the completion sequence, or
the health gate is executed BY the picker, the completion sequence, and the
health gate. A bug introduced mid-plan does not fail the next run — it can
corrupt the run that introduced it, and the corruption is reported by the same
machinery that is broken.

So: **a plan that modifies `pick-next.sh`, the Step 7a completion sequence (or
a future `complete.sh`), `health-check.sh`, `result-gate.sh`, or
`review-gate.sh` is executed in a SCOPED, manual `mstack-run` invocation — one
plan, watched — and its smoke suites are run by hand afterward, before the
autonomous loop is trusted again.** Never let an unattended `/goal` run sweep
through a batch of them.

Two consequences that are easy to get wrong:

- **Characterization tests land BEFORE the change, not after.** A smoke suite
  sequenced after the rewrite it protects pins the new behavior and can no
  longer tell you the rewrite altered something it should not have. If a plan
  rewrites load-bearing internals, the suite covering current behavior is a
  prerequisite, not a follow-up.
- **A green health gate proves less than usual here.** When the plan under
  execution is the one changing the gate, the gate's verdict about its own
  change is not independent evidence. Run the suites in a separate invocation
  after the commit lands.

This is process doctrine, not an enforced mechanism — there is no script that
can detect "you are modifying the thing executing you" and refuse. It is
written down because the failure is silent and the batch is large.

## Editing Expectations

- Keep changes scoped to the relevant skill, script, or reference.
- Do not rewrite archived plans unless the task is explicitly archival cleanup.
- Do not revert unrelated local changes. This repo is often dirty during
  active MStack work.
- Use deterministic shell scripts for behavior that should survive across
  agents; use skill prose for workflow judgment.
