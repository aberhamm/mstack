---
name: mstack-wrap-up
description: |
  Harvest a session that is ending: find obsolete scaffolding, stale docs,
  unwritten learnings, and decisions worth retaining. Combine session recall
  with a delegated scan, apply approved findings, resolve uncommitted work,
  then offer close, handoff, or stay open. Use for terminal session review;
  use mstack-handoff for continuation and mstack-stash for parked ideas.
triggers:
  - wrap up the session
  - end-of-session review
  - harvest this session before we close
  - anything left over before I close this
  - session cleanup check
allowed-tools: Bash Read Glob Grep Agent AskUserQuestion Skill Write Edit
---

## User questions

Before asking a user-facing question, read
[question routing](../mstack-run/references/question-routing.md) and use the
available host UI question tool when it supports this interaction. This applies
to every question below; Claude's `AskUserQuestion` is only one host mapping.

## Runtime paths and update check

Set `MSTACK_SKILL_FILE` to the absolute path of **this loaded SKILL.md**,
supplied by the harness. Substitute that path below; do not use the project
directory or assume a personal installation. Install the full MStack skill
set so `mstack-run` is a sibling. In each fresh Bash invocation, repeat this
bootstrap before using `skill_dir` or the variables it defines. Pass the
resolved paths to delegated agents explicitly.

```bash
MSTACK_SKILL_FILE="/absolute/path/to/mstack-wrap-up/SKILL.md"
MSTACK_RESOLVER="$(cd "$(dirname "$MSTACK_SKILL_FILE")/../mstack-run/scripts" && pwd)/install-paths.sh"
source "$MSTACK_RESOLVER"
SKILL_DIR="$(skill_dir mstack-run)" || exit 1
SCRIPTS_DIR="$SKILL_DIR/scripts"
mstack_update_check
```
# Wrap Up

User input (optional):

```
$ARGUMENTS
```

## Three roles, one axis

Three skills sit at the end of a session. They are not interchangeable, and
the axis that separates them is **terminal vs continuation**:

- **`mstack-wrap-up` (this skill) — the harvest, and the front door.** It
  mines the session's context *for the repository*, while that context still
  exists. Terminal: it assumes the knowledge is about to be lost. It is also
  the conductor — it routes each finding to an existing sink, applies what the
  user approves, renders the verdict, and drives the session's own close-or-
  handoff ending. It is the single end-of-session entry point: a user who only
  wants to hand off, with no harvest, still invokes `mstack-handoff` directly.
- **`mstack-handoff` — the continuation.** It packages context *for the next
  session*. Reachable directly, or as wrap-up's own Hand off ending option; it
  is the opposite end of the axis from wrap-up, not a substitute for it.
- **`cctrl-session-end` — the close.** External skill, owned by cctrl. It ends
  the session. Wrap-up never closes on its own initiative; every close it
  performs — whether the user picked Close directly, or picked Hand off and
  then confirmed closing the now-superseded session — runs
  `handoff.sh close-self`, only after that explicit user "yes", and only when
  `can_close_self=true` (see **Ending**).

Wrap-up produces a **verdict, not a close**.

## Verdict, not close

The product of this skill is a verdict:

- `✅ cleared to close` — the harvest found nothing that must be dealt with
  first, or everything found is acknowledged and inert.
- `⚠️ not cleared` — followed by concrete reasons (never a vague "some issues").

The verdict is **honest but never blocking**. It has no gate semantics. It does
not interfere with the plan 034–039 completion-enforcement family, and it does
not act as a fleet-manager close gate. `⚠️ not cleared` is information for the
user, not a refusal. Nobody is stopped from closing anything.

Wrap-up **never closes a session on its own initiative**. The one close it can
perform is the Close option on the unconditional **Ending** question — a
`handoff.sh close-self` run only after the user picked it, and only when the
probe says the session is closable from within. Without cctrl, Close is simply
never one of the ending options; the verdict still renders first, and the
ending question still runs, offering Hand off and Stay open (see **Ending**).

## Resolve helpers

At the start of any invocation, resolve the four deterministic helpers through
the shared installation resolver:

Every helper here is invoked as `bash "$HELPER" ...`, so the precondition is
that the file is **readable**, not that it carries an execute bit. Test `-r`,
never `-x`: `review-gate.sh` shipped as mode `100644` once, an `[ -x ]` loop
failed to resolve it, and the discriminator below silently never ran — nothing
errored, because the fail-safe branch looks exactly like a working one. The
execute bit is asserted separately (`script-mode-smoke.sh`); resolution must not
also depend on it, since skill installs travel by symlink, copy, and archive,
and not all of those preserve the mode.

```bash
HANDOFF_HELPER="$(skill_dir mstack-run)/scripts/handoff.sh"
[ -n "${HANDOFF_HELPER:-}" ] || HANDOFF_HELPER="$(git rev-parse --show-toplevel 2>/dev/null)/skills/mstack-run/scripts/handoff.sh"
# A missing handoff.sh degrades to exactly the available=false path — never a
# raw shell error, never a probe the flow cannot interpret.
[ -r "$HANDOFF_HELPER" ] || HANDOFF_HELPER=""

SCAN_HELPER="$(skill_dir mstack-run)/scripts/wrapup-scan.sh"
[ -n "${SCAN_HELPER:-}" ] || SCAN_HELPER="$(git rev-parse --show-toplevel 2>/dev/null)/skills/mstack-run/scripts/wrapup-scan.sh"
[ -r "$SCAN_HELPER" ] || echo "mstack-wrap-up: wrapup-scan helper not found — mechanical check unavailable, recall list only"

REVIEW_GATE="$(skill_dir mstack-run)/scripts/review-gate.sh"
[ -n "${REVIEW_GATE:-}" ] || REVIEW_GATE="$(git rev-parse --show-toplevel 2>/dev/null)/skills/mstack-run/scripts/review-gate.sh"
[ -r "$REVIEW_GATE" ] || REVIEW_GATE=""

# prune.sh moves files, so it comes from the installed mstack-run only: no
# fallback to the checkout being wrapped up, and no exit when skill_dir fails.
PRUNE_HELPER=""; d="$(skill_dir mstack-run)" && PRUNE_HELPER="$d/scripts/prune.sh"
[ -r "$PRUNE_HELPER" ] || PRUNE_HELPER=none
```

**Report which helpers resolved.** Print `REVIEW_GATE=<path|none>` and
`PRUNE=<path|none>` (alongside the other two) once at the start, in every mode.
An empty `REVIEW_GATE` is a legitimate degraded mode, but it must be *visible* —
this whole class of bug is invisible precisely because the degraded path
produces plausible output.

`PRUNE_HELPER` deliberately differs from the three above. Wrap-up runs in
arbitrary repos, and a fallback to `$(git rev-parse --show-toplevel)/skills/...`
would let the repo being wrapped up supply the code that moves files (the
`AGENTS.md` rule against deriving shared resources from checkout ancestry). It
also must not copy their form: a failed `skill_dir` there still yields a
nonempty `/scripts/...` path, so their checkout fallback never fires. An
installed copy that predates `prune.sh` prints `PRUNE=none` and wrap-up skips
the prune report, even in the mstack source checkout; updating the install
restores it.

No helper is fatal when absent. A missing `wrapup-scan.sh` means Pass A still
runs and the output is labeled recall-only. A missing `handoff.sh` leaves
`HANDOFF_HELPER` empty, which is treated as exactly `available=false` below —
skip the probe entirely rather than invoking a path that does not exist. A
missing `review-gate.sh` leaves `REVIEW_GATE` empty, and every uncommitted plan
file is then treated as **authored** (surfaced) — the absent discriminator can
only make wrap-up ask more, never less (see **An uncommitted plan file: three
tiers**). `review-gate.sh` is used here in **exactly one read-only mode**,
`plan-authored`; wrap-up never calls `record`, `backfill`, or any `assert-*`
subcommand, and never writes review state. `PRUNE=none` means no prune report
and no prune finding.

## Mode detection

- **Terminal mode (default).** The session is ending. Both passes run, then the
  verdict.
- **Mid-session mode.** The invocation says "keep working", "mid-session",
  "harvest but don't stop", or similar. Both passes run identically, and the
  **findings question(s) are still asked** — routing is just as useful
  mid-session. But the **verdict ending is skipped**, **no ending question is
  asked**, and **no close is ever offered**. Close with
  `Continuing — harvest recorded.` and nothing else.

## cctrl probe (silent when absent)

Probe once, before anything is rendered (skip the probe when `$HANDOFF_HELPER`
is empty — that case is `available=false`):

```bash
[ -n "$HANDOFF_HELPER" ] && bash "$HANDOFF_HELPER" cctrl-status || echo "available=false"
```

This inherits `mstack-handoff`'s doctrine **verbatim**. If the first line is
`available=false`, ignore cctrl entirely — do not mention cctrl, spawning, or
session-closing anywhere in the flow. **The user is none the wiser.** If it is
`available=true`, capture `session=`, `target=`, and `can_close_self=` for
later.

### "close": state vs action

These are different things and the distinction is load-bearing:

- **State.** The verdict phrase `✅ cleared to close` is an *assessment of the
  session's state*. It is always allowed — with or without cctrl. It says
  nothing about who closes anything or how.
- **Action.** An *offer, question, or command to close the session* is an
  action. `available=false` forbids exactly this, and nothing else.

So a no-cctrl session still ends with `✅ cleared to close`. It just never sees
the word "close" used as something on offer.

The close *option* lives in **Ending** below, and it is offered only when the
probe reported `available=true` AND `can_close_self=true`. With
`available=true` but `can_close_self=false`, the session is not closable from
within (`handoff.sh` mirrors cctrl's `.can_close_self` field, defaulting
false; fleet-managed sessions are one example, not the definition). **Gate
purely on the field**: the Ending question still fires (it always does, in
terminal mode), it just never offers Close — only Hand off and Stay open.
Never infer closability from anything else.

## Pass A — session recall (first, inline, and the actual product)

**Recall is the product; the greps are the floor.** The mechanical scan can
only find what a regex can see. Everything valuable at the end of a session —
that this file was scaffolding, that this doc is now wrong, that the user ruled
something out an hour ago — lives *only* in the session's own memory and
evaporates when the session does. So Pass A runs **first**, inline, in the main
agent. Do not delegate it; a subagent has no session memory to recall.

Walk all five categories, in order. For each, state findings or state that
there are none — **say "nothing in this category" rather than silently skipping
it**, so a miss is visible as a miss (but see **Compact empty state** below,
which collapses the all-empty case).

1. **Scaffolding created that should now be deleted.** Test fixtures, probe
   scripts, sample data, a throwaway harness, a scratch file that made it into
   the repo. What did I create *to get somewhere* rather than *as the product*?
2. **Things obsoleted but not deleted.** The old implementation the new one
   replaced, a now-unused helper, a config entry for a path that no longer
   exists, a dead code branch. What did this session's work make redundant?
3. **Docs and comments the session's changes made wrong.** A README describing
   the old flow, a code comment describing the old contract, an AGENTS.md rule
   that the change invalidated. Not "docs that could be better" — docs that are
   now *false*.
4. **Durable knowledge worth documenting that was never written down.** A
   pitfall hit and worked around, a convention discovered the hard way, a
   non-obvious constraint. If a future session would waste an hour rediscovering
   it, it belongs in a **committed doc** (the Router's durable-knowledge row,
   via progressive disclosure), not an uncommitted store.
5. **Decisions made this session that a future session might re-litigate.** An
   approach the user rejected, a tradeoff explicitly chosen, a "no, do it this
   way" that lives nowhere but the transcript. A decision that **constrains the
   repo** belongs in a committed doc; only a genuinely personal, cross-project
   preference goes to host memory (see the Router).

For each finding, record: **what**, **where**, and a **destination** — the sink
it routes to, taken from the **Router** table below. The destination is not a
freeform suggestion; it is the row that finding matches.

## Pass B — mechanical scan (delegated)

Delegate to **one subagent** via the Agent tool. Its entire job is to run
`wrapup-scan.sh` for each in-scope repo and hand back what it printed.

The subagent prompt must say, in substance:

> Use the absolute `SCAN_HELPER` path supplied by the parent. If it is absent
> or unreadable, report that the mechanical scan is unavailable.
> Run `bash "$SCAN_HELPER" <repo> [<repo> ...]` with exactly the repos I name —
> do not add repos, do not guess at repos, do not scan `$PWD` if I did not name
> it.
>
> Return the **raw structured findings verbatim**. Per repo the script emits a
> `repo=<abs path>` header, then five `section=<name> count=<n>` lines in a
> fixed order (`uncommitted`, `artifacts`, `stashes`, `merged-branches`,
> `unpushed`) with each entry on its own two-space-indented raw line, then
> `findings=<N>`. `merged-branches` and `unpushed` carry a `local-refs-only`
> marker (the script never fetches). Preserve all of it.
>
> You may add **mechanical annotations only** — e.g. which artifact pattern a
> basename matched, an entry's file size or mtime. You must **not** classify
> anything as litter, deliberate, expected, or safe to delete. You do not have
> the session memory required to make that call.
>
> Exit codes: `0` = scan completed (findings are data, not an error); `29` =
> some target was not a git repository — report which one, and never present it
> as clean; `1` = a repo's git status was unreadable. A repo block that emits
> `error=git-status-unreadable` has no `findings=` line: report it as UNKNOWN.
> **A nonzero exit never means "clean."** Report the exit code back to me.

### Multi-repo scope: explicit only

- **Default scope = the repo containing `$PWD`.** Nothing else.
- Additional repos are scanned **only** when (a) they are named in the
  invocation, or (b) the main agent is **certain from its own session memory**
  that it edited them. There is no durable touched-path log, so the subagent
  must never infer scope — it scans exactly the list it was handed.
- A repo the recall pass merely *suspects* was touched is a **report-only
  mention** ("possibly also touched: `<path>` — not scanned"), never a silent
  scan.
- The findings header **states exactly which repos were scanned**.

### Non-git targets fail loud

If a target is not a git repository (exit 29, e.g. `~/inference`), say so
plainly:

```
mechanical check unavailable: <path> is not a git repository — recall list only
```

Never render a non-git or unreadable target as "clean". The absence of a
mechanical result is an unknown, not an all-clear.

## Merge and classify (main agent)

Merge Pass A and Pass B into **one findings list**. **Classification happens
here, in the main agent, never in the subagent** — only the main agent knows
whether `debug-probe.sh` is scaffolding it created forty minutes ago or a file
the user has been maintaining for a year.

Classify each merged finding:

- **litter** — created by this session as a means, not an end. Eligible for
  **delete** as its destination when, and only when, the path is untracked
  (see **Litter deletion** below); a litter finding on a tracked path still
  has no delete destination and routes as a report-only mention or, if it is
  substantial, `mstack-plan-new`.
- **deliberate** — the user's, or the product. Leave it alone; do not propose
  removing it.
- **unknown** — cannot tell. Say so explicitly and let the user decide. Never
  resolve an unknown by guessing.

Each finding renders as: **what** — **where** — **destination** (its router row,
or `delete` for an eligible litter finding).

### Litter deletion

A **litter** finding whose path is **untracked** — confirmed with
`git ls-files --error-unmatch <path>` returning nonzero, run from inside that
finding's own repo (`git -C <repo> ls-files ...` for a path in a secondary
scanned repo, never assumed from the primary repo's root) — may be deleted
by wrap-up itself, with `rm -- <exact path>` (never a glob, never
`git clean`, never a dirname-derived pattern). A **tracked** path is never deleted
directly by this skill, no matter how confidently it classifies as litter:
removing tracked content is a commit-worthy change in its own right, and
stays on its existing paths (report-only mention, or `mstack-plan-new` for
something substantial enough to need one).

Deletion is never bundled into a blanket **apply all** (the `>4 findings`
triage branch in **Interaction budget**). An eligible deletion is actioned
**only** when the user individually, explicitly selected that exact finding
— via the `1–4 findings` multiSelect (there is no "apply all" button in that
case, so no ambiguity arises there), or via `Pick`'s top-4 multiSelect in the
`>4` case.

If **Apply all** is chosen in the `>4` case while one or more deletions are
pending, apply every non-deletion finding via its route immediately, then
spend the budget's **second** findings-question slot — the same slot `Pick`
would have spent, not a third question and not free text — on a button-only
multiSelect of the pending deletions, **top 4 by value** if there are more
than 4, with any overflow beyond that listed report-only in the final report
(identical to `Pick`'s own overflow rule). This is the one hard exception to
"apply all" meaning all of them, and it is still a selectable-options
question, never a free-text "say which to delete" prompt.

Record a successful deletion in **Say what this run wrote** as a deletion,
not a write — e.g. `This run deleted: scratch/probe.sh (untracked
scaffolding, approved)`. An untracked path that no longer exists needs no
commit; it has simply left `git status`.

### Prune report and the prune finding (terminal mode only)

Run the prune report for the wrap-up's repo here, while merging, so the
findings question can carry the offer. Skip this whole subsection in
mid-session mode and when `PRUNE_HELPER=none`; only the `PRUNE=` mode line
appears then.

```bash
REPO_ROOT="$(git rev-parse --show-toplevel)"
PRUNE_APPROVAL=$(mktemp "${TMPDIR:-/tmp}/mstack-prune-approval-XXXXXX") || PRUNE_APPROVAL=""
if [ -n "$PRUNE_APPROVAL" ] \
  && PRUNE_REPORT=$(bash "$PRUNE_HELPER" --repo "$REPO_ROOT" --write-approval "$PRUNE_APPROVAL"); then
  PRUNE_FOOTER=$(printf '%s\n' "$PRUNE_REPORT" | grep -E '^(total|budget)')
  # N/X: run-state entries and their media bytes; M/Y: worktrees and their bytes.
  # Only `prune` lines are summed; `large` lines repeat a path and never count.
  if [ -s "$PRUNE_APPROVAL" ]; then
    read -r PRUNE_N PRUNE_X PRUNE_M PRUNE_Y < <(awk -F'\t' '
      NR == FNR { ok[$1] = 1; next }
      $1 == "prune" && ($4 in ok) { if ($2 == "worktree") { m++; y += $3 } else { n++; x += $3 } }
      END { printf "%d %.0f %d %.0f\n", n, x, m, y }' "$PRUNE_APPROVAL" <(printf '%s\n' "$PRUNE_REPORT"))
  fi
else
  PRUNE_FOOTER="prune report unavailable"
fi
```

`PRUNE_FOOTER` is the four `total` lines and the `budget` line; the **Ending**
always prints it. When the approval file is non-empty, also print it here with
the scan results, as the context for exactly one added finding:
"prune: move the media files of `PRUNE_N` finished run-state entries
(`PRUNE_X`, in GB; their text stays) to the Trash, and remove `PRUNE_M`
integrated worktrees (`PRUNE_Y`) with `git worktree remove` → `prune.sh
--apply`". It belongs to the **deletion class**: it is acted on only when the
user picks it by name, it is excluded from Apply all exactly like a
litter-deletion finding, and with more than 4 findings it goes in the
deletions-only multiSelect or the `Pick` slot. When there are no other
findings, the offer is itself the single findings question (a multiSelect of
one), so the 0–2 findings budget is never exceeded. When picked, during
**Route execution order**:

```bash
bash "$PRUNE_HELPER" --repo "$REPO_ROOT" --apply --paths-from "$PRUNE_APPROVAL"
```

The approval file carries a fingerprint per path, so nothing that became
eligible, or was replaced at the same path, after the question is touched.
Report its `trashed`/`removed` lines in **Say what this run wrote** as
deletions (`This run trashed: <entry> media` / `This run removed worktree:
<path>`), and any `skip` or `failed` line as is. Remove the approval file once
the flow is past routing, picked or not.

### An uncommitted plan file: three tiers, not two

An untracked or modified `docs/plans/NNN-*.md` is **never litter** — no route
ever proposes deleting one. But "not litter" does not mean "not worth
mentioning", and collapsing those two into one rule is how a whole session's
output gets dropped on the floor. Classify in **three** tiers:

| Tier | Test | Treatment |
|---|---|---|
| **scaffold** | no `reviews:` entry **and** `plan-authored` says scaffold | `deliberate`, **silent** — nothing is at risk |
| **authored, unreviewed** | no `reviews:` entry **and** `plan-authored` says authored | `deliberate` **but SURFACED** in the git-hygiene question |
| **approved, dirty** | ≥1 recorded `reviews:` entry | a real finding (plan 037), routed as one |

**The category error this replaces.** The old rule exempted *every*
`reviews:`-less plan from mention, reasoning from plan 037
(`review-gate.sh assert-committed`), whose docstring says an unapproved plan is
"exempt, may sit dirty". But that is **permission granted to the completion gate
not to block**. It was read as **instruction not to mention** — a non-blocking
rule turned into silence. Permission-not-to-block and
instruction-not-to-ask are different things. Plan 037 is unchanged and still
correct; it simply never said "say nothing".

**Why it matters:** a fresh `mstack-plan-new` scaffold and a 419-line
fully-authored plan look **identical** under the `reviews:` test — both have no
entry. One is an empty form; the other is an entire session of research living in
a single untracked file. That is the real incident this rule exists for: such a
plan sat untracked at close, wrap-up said nothing, and the human caught it.

**Discriminate deterministically, never by eyeballing it.** Run the plan-045
helper once **per uncommitted `docs/plans/NNN-*.md` path** in the scan's
`uncommitted` section — every one of them, including paths you are confident
about. Use `$REVIEW_GATE` from **Resolve helpers**; do **not** re-resolve it
here (a second loop is a second place for the `-x`/`-r` bug to come back):

```bash
# $REVIEW_GATE is already resolved — empty means "no discriminator available".
if [ -n "$REVIEW_GATE" ]; then
  verdict="$(bash "$REVIEW_GATE" plan-authored "$plan" 2>&1)"; rc=$?
else
  verdict="authored: no discriminator available"; rc=0
fi
```

- `rc = 32` → **scaffold**: silent. This is the ONLY value that buys silence.
- **any other rc, including 0, 1, or a crash** → **authored**: surface it.

Carry `rc` forward — the **Git hygiene** step below consumes exactly this value,
and must not re-derive the tier by any other means.

The helper derives its sentinels from `plan-template.md` itself, so it stays
correct as the template evolves and there is no second copy of the template's
prose to drift. Do not re-implement this judgment in prose, and do not
second-guess a `32` by reading the file.

**The fail direction is not negotiable: when in doubt, ask.** Asking costs one
button. Staying silent costs a session's only artifact. Every ambiguity —
helper missing, template unreadable, ref unresolvable — is an **authored**, and
if `review-gate.sh` cannot be resolved at all, every uncommitted plan file is
surfaced.

Scaffold silence still has its original justification and keeps working:
wrap-up's own `mstack-plan-new` route creates a plan file and correctly does not
commit it, and the NEXT session's wrap-up — with no memory of that route running
— must not hand the user a question the framework already answered. That case is
an empty form, and the helper recognizes it as one.

### Say what this run wrote

The final report ends with a line naming every path this run created, modified,
or deleted, including the routes' own writes:

```
This run wrote: docs/health-gate.md (new sub-doc) + AGENTS.md pointer (approved finding, applied)
This run created: docs/plans/043-fix-health-detector.md (uncommitted scaffold — not committed by design)
This run deleted: scratch/probe.sh (untracked scaffolding, approved)
```

Provenance lives in the **transcript**, not in a state file. Do not add a ledger,
a manifest, or a "files I touched" artifact to satisfy this — the routing
boundary above forbids exactly that, and the report line is sufficient. If
nothing was written, say nothing.

### Routing boundary

Routing sends findings to **existing sinks**. It creates no new state directory
and no new artifact type, and it never widens what this skill may touch: the
guardrails at the bottom of this file bind every route. In particular, no route
may edit plan review state, `git add .`, or push — those are hard rules, not
defaults.

Nothing is lost by declining every route. **The findings are re-derivable**:
re-running wrap-up in a later session re-runs the mechanical scan, and the
recall pass is worth re-running anyway.

### Compact empty state (a requirement, not a nicety)

A clean session ends in **~3 lines and zero findings-questions** (every
terminal-mode session still gets its one unconditional ending question — see
**Ending**; nothing else is asked):

```
Recall: nothing in any category
Scan: clean (/Users/me/dev/myrepo)
✅ cleared to close
```

The prune footer the **Ending** prints sits outside those ~3 lines, like the
ending question itself; a clean prune report adds no finding and no question.

When every recall category is empty, collapse them to that **single line** —
do not print five empty category paragraphs. Five empty paragraphs is a **spec
violation, not thoroughness**. Expand a category only when it has something in
it. If some categories have findings and others do not, print the ones with
findings and note the empty ones compactly ("nothing in this category" on one
line each, or omitted from an already-long report — never padded out).

## Router — finding type → sink

Every finding routes to an **existing** sink. These six rows are the whole
table; there is no seventh destination and no new artifact type. (An
eligible litter finding's destination is `delete`, handled by **Litter
deletion** above — it is not a router row, since it is not a knowledge
sink.) Hand-off is likewise not a router row: unfinished work with
follow-on value is folded automatically into the unconditional **Ending**
question's Hand off option, below — a finding never needs to name
`mstack-handoff` as its own destination.

**Durable knowledge belongs in committed docs, not an uncommitted store.** The
default sink for anything a future session would need — a convention, a pitfall,
an architectural decision, a constraint discovered this session — is a
**proposed edit to a tracked doc** (see **Progressive-disclosure doc routing**
below), reviewed and committed like any other repo change.
`mstack-learned-patterns` writes to `.mstack/`, which is **gitignored**: it is a
**fallback for cross-project or genuinely transient hints only**, never the home
for knowledge that belongs to this repo.

| Finding type | Sink | Real entry point |
|---|---|---|
| Durable project knowledge — a convention, pitfall, architectural decision, or constraint about this repo | a **proposed edit to the relevant tracked doc** (progressive disclosure) | No skill: render the diff (a new sub-doc, or a section plus an AGENTS.md pointer); write once the finding is approved. See **Progressive-disclosure doc routing** and **Write policy** below. Fallback for cross-project/global or truly transient hints only: `mstack-learned-patterns` (helper `mstack-run/scripts/learnings.sh append '<json>'`, gitignored `.mstack/`) |
| Shipped-but-unlogged changes | `mstack-changelog` | Skill `mstack-changelog` (no arguments — it discovers CHANGELOG files, diffs git history, and drafts entries for approval) |
| Docs the session made stale or false | a **proposed edit** | No skill: render a diff/summary of the proposed edit; write once the finding is approved (see **Write policy** below) |
| A genuinely personal, cross-project user preference (about the user, not this repo) | host agent memory | Narrow — see the operational rule below |
| Ideas not ready to plan | `mstack-stash` | Skill `mstack-stash` with a quoted string — its save mode: `/mstack-stash "auth token strategy"` |
| Cleanup too big for now | `mstack-plan-new` | Skill `mstack-plan-new` with a one-line title: `/mstack-plan-new "delete the legacy probe harness"` |

### Progressive-disclosure doc routing

Committed docs are the primary knowledge sink, so route them the way this repo
already documents itself — **by topic and architecture, never as a "learnings"
log**:

- **Prefer a topic sub-doc over bloating AGENTS.md.** A durable finding lands in
  the tracked doc that owns its subject: a `docs/<topic>.md` for a repo-level
  concept, a skill's `references/<topic>.md` for skill-local knowledge, or a
  README next to the code. AGENTS.md stays lean.
- **AGENTS.md gets a pointer, not the payload.** When a finding is genuinely
  repo-wide, or when a new sub-doc is created, add at most a **one-line index
  pointer** in AGENTS.md (`- [Topic](docs/topic.md) — one-line hook`) rather
  than the full text. When a doc section would grow large, **split it into a
  sub-doc and leave a pointer** — that is the progressive-disclosure rule.
- **The doc reads as documentation, not as a capture.** No confidence scores, no
  "learning entry" framing, no plan-id evidence tags in prose — write the
  section a maintainer would want to find. The knowledge is the product; that it
  came from a harvest is invisible in the result.
- **Shown before it writes, reusing the existing flow.** Render the ready diff
  (a new file, or a section addition plus its pointer) as part of the finding;
  it is applied once that finding is approved at the findings question — see
  **Write policy** below.

**Host agent memory — the narrow operational rule.** Memory is *only* for a
preference about **the user across all projects** (e.g. "prefers concise prose"),
**never** for knowledge about this repo — that goes to a committed doc. Route to
host memory only when the RUNNING agent already documents a persistent-memory
mechanism in its own instructions (e.g. a Claude Code session whose system prompt
announces a memory directory); never probe a foreign agent's config to find out.
With no such mechanism, and only for a genuinely cross-project preference, fall
back to a `mstack-learned-patterns` global entry.

### Write policy: approved at the findings question, applied in-flow

Every sink that writes to the repo or to docs shows what would be written
before writing it, **but the approval is the findings question itself**
(the apply-question in **Interaction budget**, below) — not a second,
separate prompt. The primary knowledge route — a committed doc edit — is
no different from the other routes here: its diff is rendered as part of
the finding, and once that finding is selected (by name in the `1–4`
multiSelect, by `Pick`, or swept into `Apply all`), it is written during
**Route execution order**, in-flow, before the verdict.

**The single unprompted-write exception is `mstack-learned-patterns`**, which may
write without being named in the findings question at all — its `.mstack/` store
is gitignored, prunable, and low blast radius. That latitude is *why* it is only
the fallback: an unprompted write to an uncommitted store is acceptable precisely
because it is not the durable record. The committed-doc route, which is the
durable record, is always shown and always approved before it writes — it is
simply approved at the same moment as every other route, not a moment later.

### Committing what the routes wrote

Routes that write to the tracked tree — `mstack-plan-new`, `mstack-changelog`,
and applied doc edits — leave uncommitted changes behind. That is not a defect to
paper over: uncommitted work **is** uncommitted, and a later scan reporting it is
the tool working. (The `.mstack/` sinks — learned-patterns, stash — are
gitignored and leave nothing behind at all.)

**Terminal mode:** these writes already exist in the tree by the time **Git
hygiene before the ending** runs (routes execute before the verdict; git
hygiene runs after it), so that single disposition question covers them
together with any pre-existing dirt — see **Git hygiene before the
ending** for the combined file list. There is no separate route-write
commit offer in terminal mode; folding it into git-hygiene is the whole
point of widening that step.

**Mid-session mode:** no git-hygiene step runs at all (it is explicitly
skipped there), so route writes are left for the user. Once the findings
question(s) have been answered and `Continuing — harvest recorded.` has
been printed, the main agent is outside the question budget entirely and
may offer to commit what the routes just wrote **in the same exchange** —
with an **explicit file list** and explicit approval, exactly as the
guardrails require. Never `git add .`, never `git add -A`, never a push,
and never a commit the user did not ask for. The budget is not a reason to
skip the offer, and the offer is not a reason to break the budget: it
costs nothing precisely *because* the flow is already over.

## Interaction budget (button-only)

The budget is: **0–2 FINDINGS questions, plus at most 1 GIT-HYGIENE question,
plus at most 1 ENDING question.** No path exceeds **4 questions total**, and only
a **terminal session whose tree carries actionable uncommitted work** ever
reaches 4 — the git-hygiene question is gated on that dirt (see **Git hygiene
before the ending**) and is silent otherwise. A clean, terminal-mode session
still asks its one unconditional **Ending** question (see below); a
mid-session-mode invocation never reaches **Ending** at all, so a clean
mid-session run asks nothing. Most findings-and-hygiene activity, in other
words, is 0–1 questions; the ending question is separate and is not part of
that count.

Findings questions, by count of findings:

- **0 findings → ZERO findings-questions.** The ~3-line clean ending above.
- **1–4 findings → ONE multiSelect** listing the findings directly. Each label
  names the finding **and** its destination ("stale README section → propose
  edit"), so one question carries both "should we act" and "where it goes".
- **>4 findings → ONE triage question**: `Apply all` / `Pick` / `Report only`.
  - `Apply all` → apply every **non-deletion** finding via its route; a
    proposed doc edit still shows its diff as part of the finding, then
    writes, exactly like any other route (see **Write policy**). Any
    pending litter-deletion finding, and the prune finding, is excluded from
    `Apply all` by construction (see **Litter deletion** and **Prune report
    and the prune finding**) and, if any are pending, spends
    the **second** findings-question slot below on a deletions-only
    multiSelect — it is never left as free text.
  - `Pick` → spends the **second** findings-question: a multiSelect of the
    **top 4 findings by value**, with the remainder explicitly listed in the
    report as report-only. A deletion finding may be actioned through this
    path. (This is the same slot `Apply all` conditionally spends on a
    deletions-only multiSelect, above — the budget never pays for both in
    the same run, since `Apply all` and `Pick` are mutually exclusive
    answers to the same triage question.)
  - `Report only` → route nothing; print the findings.

**Never a third findings-question.** AskUserQuestion caps at 4 options; that cap
is honored by **triage-then-top-4**, never by paginating through findings.

**Hosts without a usable UI question tool** ask the same questions as plain
numbered prose under the **same budget arithmetic**. First check the question
routing above: absence of `AskUserQuestion` alone does not justify chat fallback.
A reply is a number/letter list — minimal typing is the floor, never a free-text essay.

### Route execution order

Routes execute **after** the findings question(s) and **before** the verdict —
every selected route (doc edit, `mstack-plan-new`, `mstack-changelog`,
`mstack-stash`, an eligible litter deletion, the prune finding) writes or
deletes at this point, in
whatever order is convenient. `mstack-handoff` is never a findings route (see
**Router**) — it is reached only from the **Ending** question, below, which
always runs last.

### Budget boundary

The 0–2 budget binds **`mstack-wrap-up`'s own flow**. Once the user opts into a
routed skill at the ending (choosing Hand off), **that skill's own questions**
(delivery mode, WIP-commit, and so on) run under **its** rules — a
user-consented handover, not a budget violation. Wrap-up itself asks nothing
further after that transfer.

## Verdict (terminal mode only)

Render last:

```
✅ cleared to close
```

or

```
⚠️ not cleared
  - <concrete reason>
  - <concrete reason>
```

Reasons must be concrete and actionable ("3 untracked artifacts from this
session's debugging are unclassified", "the change to `foo.sh` makes the README
flow section false"). "Some things need attention" is not a reason.

Honest but never blocking: `⚠️ not cleared` reports; it never refuses, gates,
or stalls.

**Mid-session mode ends here differently**: skip the verdict block entirely,
skip the **Git hygiene** and **Ending** steps below (no git-hygiene question, no
ending question — no close offer and no hand-off offer either — the findings
question(s) already happened), and print `Continuing — harvest recorded.`

## Git hygiene before the ending (terminal mode only)

After the verdict and before the **Ending**, drive the session's git state to a
deliberate disposition — **a session must not close on top of uncommitted work
product by default.** This step **reuses the Pass B `wrapup-scan.sh` output
already in hand** (its `uncommitted`, `stashes`, and `unpushed` sections) as its
base; it re-scans nothing and adds no new git-state logic. Because **Route
execution order** runs every selected route before the verdict, any **tracked-
tree** path a route just wrote in this run (an applied doc edit,
`mstack-plan-new`'s new scaffold — see the scaffold exception below,
`mstack-changelog`) did not exist when the Pass B scan ran — add those paths
to the set by name, from the in-session **Say what this run wrote**
bookkeeping, not by re-scanning. **`mstack-stash` and `mstack-learned-patterns`
are never added**: both write only to gitignored `.mstack/` paths (see
**Committing what the routes wrote**), and a gitignored path staged with
`git add` is refused by git — there is nothing there for this question to
offer. One combined question then covers both the pre-existing dirt the scan
found and what this run's own tracked-tree route writes just added. It is
**skipped entirely in mid-session mode** — nothing is closing, so there is
nothing to drive (route writes there are handled by the mid-session offer in
**Committing what the routes wrote**).

**Gate on actual dirt. A clean tree stays silent** — no line, no question; the
~3-line clean ending is preserved. Compute from the scan plus the merge/classify
result (both already in context):

- **actionable uncommitted work** = `uncommitted` paths classified as *work
  product* — i.e. NOT a **scaffold** plan file (`plan-authored` returned `32`;
  every other tier of `docs/plans/NNN-*.md` **is** actionable — an authored
  unreviewed plan and an approved dirty one both belong in the question) and NOT
  a pre-existing unrelated user edit — a file that was already dirty when this
  session started and that this session never touched is the user's, left
  alone. Decide this from session recall (what did this session actually
  edit?), not from any variable: wrap-up runs standalone and has no access to
  an mstack-run iteration's state. When recall is genuinely ambiguous about a
  path, treat it as actionable and let the question surface it. **Plus**: every
  **tracked-tree** path a findings route just wrote this run (an applied doc
  edit, `mstack-changelog`'s edit) — always actionable. **Two exceptions,
  both already covered by rules above, restated here so this bullet is not
  read as overriding them:** (a) `mstack-plan-new`'s freshly created plan
  file is a **scaffold** by construction — it is excluded here exactly as any
  other scaffold plan is, per the test above, not re-included because a route
  just wrote it; (b) `mstack-stash` and `mstack-learned-patterns` write only
  to gitignored `.mstack/` and are never added (see **Git hygiene**'s intro).
  A route-written **doc edit to a file that already had pre-existing,
  unrelated dirt before this run touched it** is still actionable, but label
  it as mixed in the git-state block (`"doc-edit route + pre-existing
  changes"`) rather than claiming the whole diff is this run's — `git add
  <path>` stages the entire file either way, so the label is what keeps the
  user from committing unrelated content by surprise.
- **stashes** = the `stashes` section (pre-existing; the user's to manage).
- **unpushed** = the `unpushed` section. It carries **two different facts**,
  which must never be rendered as one sentence:
  - `<branch> ahead=<n>` — n commits exist locally that the upstream does not
    have. Render: `<n> commits unpushed on <branch>`.
  - `<branch> upstream=none` — the branch tracks nothing at all, so "ahead" is
    undefined and no count is known. Render: `<branch> has no upstream`. Never
    invent a commit count for this line.

If none of the three is present → **silent**. Proceed straight to the Ending.

**Informational surface (no question).** Whenever `stashes` or `unpushed` is
non-empty, print one line per entry — these are never actions wrap-up performs:

```
2 commits unpushed on main — push is your call; wrap-up never pushes.
branch spike/retry has no upstream — nothing tracks it; publishing it is your call.
1 stash present — yours to manage.
```

**The one actionable question** fires ONLY when there is **actionable
uncommitted work**, and is scoped to the **primary repo** (the one containing
`$PWD`); any additional scanned repo's dirt is surfaced as an informational line
only — wrap-up never commits into a secondary repo at close. Print the git-state
block, then ask ONE disposition question:

```
Git state before close (/Users/me/dev/myrepo):
  M skills/mstack-run/scripts/foo.sh    (uncommitted, work product)
  A skills/mstack-run/scripts/bar.sh    (uncommitted, work product)
  ? docs/plans/075-encrypt-creds.md     (uncommitted, authored plan — not reviewed yet)
  M docs/architecture.md                (this run's doc-edit route, just applied)
  2 commits unpushed on main — push is your call.
→ commit these 4 files / stash them / leave as-is?
```

An authored plan listed here is **labeled as a plan**, not silently lumped in
with code: the user is choosing a disposition for a session's writing, and
"leave as-is" remains a perfectly good answer for it. A **scaffold** plan never
appears in this block at all.

- **Commit** — stage the **explicit classified work-product file list shown in
  the question** with `git add <those exact paths>` (**never `git add .` / `-A`,
  never `git commit -a`**) and commit with the clear message shown. Picking this
  option approves **both** the file list and the message. Never pushes.
- **Stash** — `git stash push -u -- <those exact paths>` (or a plain
  `git stash` when that is what the state warrants): the work is preserved,
  reversibly, off the working tree.
- **Leave as-is (defer)** — the no-judgment option. Plan-authoring dirt,
  deliberately-unfinished work you want to carry forward visibly, or anything you
  would rather keep in the tree stays exactly as it is. **Deferring is a
  legitimate close state, not a failure.**

This is the **single sanctioned in-flow commit**, and it is fully bounded by the
guardrails at the bottom of this file: an explicit file list, explicit approval
(the button IS the approval), a real message, and **never a push, never
`git add .`**. It does not loosen those rules one inch. In terminal mode it is
also the **only** commit offer — **Committing what the routes wrote**'s deferred,
post-flow offer applies to mid-session mode only, where this step never runs.

Run the **Ending after** this step, so the close offer's warning reflects the
**post-hygiene** state: a commit you just made is now itself unpushed, and
deferred work is honestly reported as still uncommitted.

## Ending (terminal mode only)

**At most ONE ending question, ever**, asked **unconditionally** after the
verdict and git-hygiene disposition — not gated on a Pass A/B finding having
named follow-on work; the harvest's findings are not what makes hand-off
available, the **Ending** step always does. The ending question is **excluded
from the 0–2 findings budget** (it is the ending, not a finding); so is the
git-hygiene question (it is a pre-close disposition, not a finding). That is
why the ceiling is 2 findings + 1 git-hygiene + 1 ending = 4 questions and
never more, reached only by a dirty-tree terminal session.

Before the ending question, print the prune footer again (`PRUNE_FOOTER` from
**Prune report and the prune finding**; re-run the report without
`--write-approval` if the prune finding was applied, so the footer shows what
is left). Nothing is printed when `PRUNE=none`.

It offers up to three options, gated purely on the `cctrl-status` fields
captured during the **cctrl probe** (`available`, `can_close_self`) — never
inferred from anything else:

| `available` | `can_close_self` | Options offered |
|---|---|---|
| `true` | `true` | Close session `<id>` / Hand off remaining work / Stay open |
| `true` | `false` | Hand off remaining work / Stay open |
| `false` | n/a | Hand off remaining work / Stay open |

This is still **one** host UI question with 2–3 options, not a
sequence — never ask "close or hand off?" and then a second question to
confirm either branch; the warning-folding and spawn/close mechanics below
happen inside the single option the user picked.

**Close** (only offered when `can_close_self=true`) — its label **folds in**
any unpushed-commit warning rather than printing a separate line, following
the same `unpushed` rendering rule as **Git hygiene**: `ahead=<n>` becomes a
commit count, `upstream=none` becomes "`<branch>` has no upstream". Never
state a count the scan did not report. Example label: `Close session
<session> (2 commits unpushed)`. Picking it runs
`bash "$HANDOFF_HELPER" close-self`. **Never offered at all** when
`can_close_self=false` — gate purely on that field, never infer closability
from anything else.

**Hand off** — invoke `mstack-handoff`. There is **no prefill API** — do not
invent one, and do not pass invented parameters. The loose ends and
unfinished items the harvest surfaced are already in session context, and
handoff's own content-gathering step (which folds a session's open items
into "Next step" / "Open questions") picks them up, so nothing from the
harvest is lost. The delivery mode is decided here, by which branch of the
table applied — `mstack-handoff`'s own delivery question (**Delivery
mode**, in its own file) is skipped entirely, the same way it is already
skipped when a user says "save to file" up front:

- `available=true` → go straight to `mstack-handoff`'s **Spawn mode**, as
  if the user had picked "Save + spawn fresh session": write the
  checkpoint, spawn a detached session seeded with it, and validate
  `spawn_ok`. **Then the `can_close_self` captured by wrap-up's own cctrl
  probe gates what happens next, overriding `mstack-handoff`'s own
  step 3 for this caller** — `mstack-handoff`'s spawn-mode close
  confirmation does not itself check `can_close_self` (see
  `skills/mstack-run/scripts/handoff.sh`'s `cmd_spawn`/`cmd_close_self`),
  and wrap-up's own guardrail ("NEVER close a session that
  `can_close_self=false`") binds regardless of which skill is driving:
  - `can_close_self=true` and `spawn_ok=true` → ask whether to close *this*
    session now, exactly as `mstack-handoff`'s **Spawn mode** step 3
    describes; that confirmation is the **Budget boundary** exception, not
    a second wrap-up question.
  - `can_close_self=false` → **do not ask to close this session at all,
    even after `spawn_ok=true`.** Report the new session and the attach
    command, and stop.
  - `spawn_ok=false` → report it exactly as `mstack-handoff` does: the
    current session is untouched, give the manual resume command, and stop
    — no close question either way. (Exit 78, `needs-user-decision:
    orchestrator-kind`, is the one exception: ask the user which kind and
    re-run via `handoff.sh spawn <summary> --orch-kind <chosen>`.)
- `available=false` → go straight to `mstack-handoff`'s checkpoint mode:
  write the file, tell the user the resume command, and stop. There is no
  session to spawn into or close.

**Stay open** — do nothing further. The verdict already rendered; this option
exists so "neither closing nor handing off yet" is a first-class, explicit
answer rather than something the user has to decline out of a yes/no.

**Without cctrl**, the verdict STATE phrase `✅ cleared to close` is still
fine to render — it is an assessment, not an offer — and "Close" is simply
never one of the ending options; "closing is never mentioned as an action"
continues to mean exactly that, since the only options offered there are
Hand off and Stay open.

## Related skills

- `mstack-handoff` — the continuation; also the Hand off option on the
  unconditional **Ending** question.
- `mstack-learned-patterns`, `mstack-changelog`, `mstack-stash`,
  `mstack-plan-new` — the routed sinks.
- `cctrl-session-end` — the close, owned by the external cctrl repo. **Seam
  note:** that skill invoking `/mstack-wrap-up` as a **soft dependency** (probe
  for it, silently skip when mstack is absent) is the other half of this
  design. It lives in the cctrl repo and is deliberately **not** part of this
  skill; documented here so the seam is visible from this side. **Overlap with
  its step 1 (uncommitted-work check):** now that wrap-up drives a
  commit/stash/defer disposition in its **Git hygiene** step, a cctrl session
  that reaches wrap-up via session-end's step 3 gets that disposition for free,
  making session-end's own prose-only step-1 check partially redundant. Thinning
  step 1 to defer to wrap-up was a change for the **cctrl repo** to make (not this
  one). That side has now landed: step 1 notes that step 3's harvest drives its own
  disposition, and the "never commits" description has been corrected to the single
  approved, explicit-file-list commit wrap-up may make.

## Guardrails

Each of these is a rule, not a preference.

- **Never `git add .`** — and never `git add -A`, never `git commit -a`.
  Staging is explicit file lists with explicit approval, always. A wrap-up that
  sweeps unrelated work into a commit is worse than no wrap-up.
- **Report unpushed commits, but NEVER push.** The `unpushed` scan section is
  informational. Pushing is the user's call, in the user's own command. The
  **Git hygiene** step surfaces unpushed commits; it never runs `git push`.
- **The Git-hygiene commit is bounded by the two rules above.** It stages only
  the explicit classified work-product file list it displayed, on an explicit
  button-approval, with a real message — never `git add .`/`-A`, never a push.
  It fires only on actionable uncommitted work and is silent on a clean tree.
- **NEVER touch plan review state.** Do not edit a plan's `status`,
  `needs-review`, `review-required`, or `reviews` fields, and do not mark a
  plan done. This is plan-035 doctrine: only the named review skills write
  review records or clear gates, and wrap-up is not one of them. The most this
  skill may ever do is *report*: "plan NNN looks near-complete." The one
  `review-gate.sh` call it makes — `plan-authored` — is **read-only by
  construction**: it reads no review state and writes nothing.
- **Multi-repo needs an explicit repo list**, and the output **says which repos
  were checked**. Never scan a repo the user did not name and the session did
  not certainly touch; never let an unscanned repo pass as scanned.
- **Non-git targets fail loud**, never "clean": "mechanical check unavailable,
  recall list only".
- **Every write is shown before it happens, and the findings question IS the
  approval.** Doc writes are no exception: the diff is rendered as part of the
  finding, and it is written once that finding is selected — never behind a
  *second*, separate in-flow prompt. `mstack-learned-patterns` is the single
  exception that may write without being named in the findings question at
  all — and it is only the fallback sink; durable knowledge routes to a
  committed doc.
- **Never delete anything the user did not individually, explicitly approve.**
  A litter-deletion finding is never swept into a blanket `Apply all` — only a
  finding the user picked by name may be removed, and only when its path is
  untracked (see **Litter deletion**). Deletion is always an exact `rm --
  <path>`; never a glob, never `git clean`, never a dirname-derived pattern,
  never a tracked path. This rule has one named exception: the prune finding,
  when picked by name, runs `prune.sh --apply --paths-from` on its approval
  file (Trash moves of media files, and `git worktree remove`, which refuses
  dirty worktrees), and nothing else.
- **NEVER close a session that `can_close_self=false`**, and never mention
  closing as an action when `available=false`. The close offer is gated purely
  on those `cctrl-status` fields.

## What NOT to do

- Don't skip Pass A because Pass B found nothing. The scan is the floor, not
  the ceiling — a clean `git status` says nothing about the doc your change
  just made wrong.
- Don't delegate the recall pass. A subagent has no session memory; delegating
  Pass A produces confident, empty output.
- Don't let the subagent classify. Raw findings and mechanical annotations
  only; litter-vs-deliberate is a main-agent call.
- Don't pad the empty state. Three lines is the correct output for a clean
  session.
- Don't turn the verdict into a gate. `⚠️ not cleared` is a report. The user
  closes whenever they want.
- Don't delete a tracked path, ever, and don't delete an untracked one unless
  the user individually named that exact finding — never as part of a blanket
  `Apply all`, never with a glob. The prune finding is the one exception to
  `rm --`, and it too runs only when picked by name.
- Don't run the prune report, or offer the prune finding, in mid-session mode.
- Don't ask a third findings-question. >4 findings is triage-then-top-4, never
  a second page of options.
- Don't ask an ending question at all in mid-session mode.
- Don't invent a prefill parameter for `mstack-handoff`. It has none.
- Don't defer a doc-edit's write to a later conversational "apply #2". It
  writes in-flow, during **Route execution order**, exactly like every other
  selected route — the diff is still rendered first, but the approval is the
  findings question itself.
- Don't report an uncommitted plan file as litter or unknown. It is a plan being
  authored — but "not litter" is not "not worth mentioning": run `plan-authored`
  and surface the authored ones in the git-hygiene question. Only an exit of
  `32` (pristine scaffold) buys silence.
- Don't quote a commit count for an `upstream=none` branch. The scan reported no
  count for it, and "no upstream" is a different fact from "N commits ahead".
- Don't build a ledger of what wrap-up wrote. The report line and the transcript
  are the record; a state artifact is exactly what the routing boundary forbids.
- Don't commit *route writes* separately from **Git hygiene** in terminal
  mode — they're folded into that same combined file list and that same single
  question, not a second commit prompt. In mid-session mode (no git-hygiene
  step), route writes stay uncommitted until the post-flow offer, with an
  explicit file list.
- Don't run the git-hygiene question on a clean tree, and never push from it.
  It is gated on actionable uncommitted work; unpushed commits and pre-existing
  stashes are surfaced as informational lines, never as actions.

## Optional verified session outcome report

After selected routes and their authorized writes finish, report `continuation` for an actual known plan through the shared `paperclip_lifecycle.sh emit` wrapper with the actual session label, the absolute current checkout and the verified outcome as the note. Resolve the mstack-run directory using standard lookup; pass `--repo "$REPO_ROOT" --plan "$PLAN_FILE" --outcome continuation --session="$PAPERCLIP_SESSION" --worktree="$REPO_ROOT" --note="$PAPERCLIP_NOTE"`. Never paste note text or URLs into the command line itself and never write a metadata file into the checkout: in the same shell command, read each value into its variable from a single-quoted heredoc (`IFS= read -r -d '' VAR <<'MSTACK_VALUE' || true`, then `VAR="${VAR%$'\n'}"`), choose a terminator line that does not occur in the value, and pass every value in the `--flag="$VAR"` form so a value starting with a dash stays a value. mstack-run's Paperclip reporting section shows the full recipe, including how to label the session. Skip if no plan is known. Wrap-up never invents done; only mstack-run's post-archive/tag boundary can report done. Surface pending/conflict and preserve the existing commit/approval/checkpoint behavior. Disabled bindings exit in the shell wrapper.
