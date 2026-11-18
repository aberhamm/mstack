<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

# Layered Enforcement Model (plan 038)

Completion enforcement is a **defense in depth of four distinct layers**, each
firing at a different moment and independent of the others. Do not conflate
them or treat any single one as the whole story:

1. **Picker = convenience.** `pick-next.sh` skips `needs-review != none`
   plans so the honest loop rarely reaches a completion it cannot finish. This
   is ergonomics, not enforcement — it is trivially bypassed by running a plan
   outside the picker.
2. **Step 7a gate = honest-path check.** `mstack-run` Step 7a runs
   `assert-completable` / `assert-no-downgrade` before writing `status: done`,
   archiving, and tagging. This stops an agent that runs the honest completion
   path but does **nothing** against an agent that skips Step 7a and
   hand-writes `status: done` + `git tag`. It is anti-forgetfulness, not
   anti-adversary.
3. **Git hook = write-time barrier.** A tracked `.githooks/` (installed by
   `mstack-init` / `setup` via `git config core.hooksPath .githooks`) provides
   `pre-commit` (rejects a commit whose STAGED plan content transitions to
   `done` while `assert-completable` fails, or weakens a recorded review state)
   and `pre-push` (rejects publishing a `mstack/plan-*-done` tag for a
   non-completable plan). The hook fires **regardless of how the commit was
   produced** — it does not depend on the agent choosing to run Step 7a. The
   thin hook shims delegate to `review-gate.sh hook-pre-commit` /
   `hook-pre-push`, resolving the installed skill dir so they work in any
   consumer repo. If the hook cannot locate `review-gate.sh` it fails **open**
   for ordinary commits (never bricks unrelated work) but fails **closed** on a
   detected plan done-transition (refuses it, pointing at the reinstall).
   `mstack-run` and `mstack-plan-doctor` run `ensure-hook-installed` at startup.
   It first asserts the hooks, then on exit 26 performs one reinstall from the
   shipped source, prints the old/new diff, and re-asserts once. They refuse to
   operate only when that repair or its strict recheck fails.
4. **Audit = retroactive backstop.** `review-gate.sh audit` (surfaced by
   `mstack-status` and `mstack-plan-doctor`) scans every `done`/archived plan
   and flags any whose `review-required` types lack a passing record. This is
   what catches the two ways layer 3 can be evaded: `git commit --no-verify`
   (which skips the hook) and out-of-band edits.

**Honest residual — state it plainly, do not claim more.** Git hooks are
local-only (not cloned with the repo) and `--no-verify`-bypassable, and any
actor with shell access can delete the hook or suppress the audit. So this
model makes completion enforcement **deterrent + detectable**, NOT
cryptographically unbypassable — that is impossible when every actor is the
same agent with shell access. The audit is precisely what converts "bypassable"
into "a bypass leaves an evidence trail the next audit/status/doctor run
surfaces." An actor who both `--no-verify`s a completion AND suppresses the
audit is explicitly out of achievable scope. The value here is that routing
around the gate is no longer silent or free.
