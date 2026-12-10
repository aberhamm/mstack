---
id: 102
title: Report and optionally remove finished mstack run state and integrated worktrees (prune.sh)
status: blocked
blocked-by: []
priority:
goal: prune-mstack-run-state
allows-migrations: false
needs-review: eng
review-required: eng
review: adversarial
tui-fixture: n/a  # reads only tmux's pane_current_path (a directory) to detect live use; never scrapes pane content
created: 2026-12-10
qa: automated
---

## Plain-English Summary

MStack never cleans up after a finished plan except for the run's own
worktree and old handoff and checkpoint files. Screenshots, recordings,
copied worktree state and abandoned worktrees pile up in every repo it runs
in, and on the Studio they now take tens of gigabytes. Matthew notices it as
a full disk and as a disk-hygiene sweep that has to be done by hand, one repo
at a time, with no tool that can say which leftovers are safe to remove.

This plan adds one command that answers that question. By default it only
reports: for one repo, it lists each leftover with its path, its size, and
either "can go" or "keep" plus the reason. With an explicit `--apply` flag it
removes exactly the "can go" entries and nothing else: run-state folders go
to the Trash (recoverable), and worktrees go through `git worktree remove`
(which refuses anything with uncommitted changes). Nothing calls `--apply`
automatically in this plan; wiring it into plan completion is 103: Run prune
at plan completion and report it from wrap-up.

**What changes in the code:** A new helper script in the shared mstack-run
scripts folder, with a smoke suite that builds throwaway fixture repos and
proves every keep rule holds. The smoke suite is added to the repo's suite
list and to `AGENTS.md`. Two new exit codes go into the shared exit-code
table. No skill prose changes in this plan.

### Measured on the Studio (`ms-128g-bln`), 2026-12-10, read-only

`du -sh` of each repo's `.mstack/` and `.worktrees/`, and per-worktree
`git merge-base --is-ancestor HEAD main` plus
`git --no-optional-locks status --porcelain`:

| Repo | `.mstack/` | biggest entries | `.worktrees/` | registered under `.worktrees/` | HEAD in local `main` and clean |
|---|---|---|---|---|---|
| expense-sharing-app | 15 GB | `evidence/` 12 GB (`native-glass-run-20261027` 4.9 GB, `plan-036` 2.6 GB, `plan-24` 2.5 GB), `completed-worktree-state/` 3.0 GB | 0 | 0 | n/a |
| object-palette | 14 GB | `recovery-012-broker-implementation-20261022/` 13 GB, `retained-worktree-evidence/` 118 MB | 64 MB | 2 | not measured |
| voice-studio | 8.8 GB | `evidence/` 7.9 GB, `execution-20261116/` 480 MB | 7.5 GB | 16 | 7 (about 1.8 GB) |
| tiktok-remotion | 4 KB | none | 42 GB | 54 | 0 (5 in `main` but all dirty, one is 21 GB) |
| homelab | 4.5 MB | `evidence/` 2.3 MB | 4.0 GB | 21 | 1 (533 MB) |
| django-celery-scraper | 61 MB | `evidence/` 60 MB | 1.1 GB | 24 | 0 |

The brief's figures (expense-sharing-app 16 GB, object-palette 14 GB,
voice-studio 9.2 GB, tiktok-remotion 54 worktrees / 42 GB, homelab 29,
django-celery-scraper 24, voice-studio 17) match within rounding; homelab's
and voice-studio's counts above exclude worktrees registered outside
`.worktrees/`. The MacBook figures from 2026-11-30 (408 worktrees across 16
repos, about 39 GB of evidence) are **reported, unverified**; this plan did
not measure the MacBook.

**What the measurement means for scope.** The safe worktree rule (HEAD
already in the integration branch, nothing uncommitted) reclaims only about
2.3 GB of the roughly 55 GB of worktrees above. Most worktrees hold work that
never reached `main`, or have uncommitted changes. That is correct behaviour,
not a gap: those need Matthew's decision, so the report lists them as "keep"
with the reason, and he can decide them in one batch. The large wins are in
`.mstack/`, where finished plans' evidence can go.

**Integration branch is the local branch, not `origin/`.** mstack-run never
pushes (`skills/mstack-run/SKILL.md:6`). Measured: tiktok-remotion's local
`main` is 105 commits ahead of `origin/main`; against `origin/main` none of
its 54 worktrees count as integrated, against local `main` five do.

### Who writes the run state (grep of `skills/`, 2026-12-10)

- `.mstack/evidence/plan-${PLAN_ID}/` is the only run-state path an mstack
  file names: `skills/mstack-run/references/verification-spec.md:31`
  (`mkdir -p`), `:85`, `:98`, `:110`, and
  `skills/mstack-run/references/subagent-prompt.md:149`.
- `completed-worktree-state/`, `retained-worktree-evidence/`, `recovery-*`
  and `execution-YYYYMMDD/` appear in no mstack file. They are names agents
  invented when following Step 7e's instruction that "needed ignored
  evidence/media/config is preserved outside" a worktree before removal
  (`skills/mstack-run/SKILL.md:1340-1341`), which names no location.
  Their child names are free-form: `completed-worktree-state/001`,
  `recovery-012-broker-implementation-20261022`,
  `retained-worktree-evidence/composition-editor-007-56a33f3`,
  `retained-worktree-evidence/cleanup-20261021-diagnosis-01a155e5`.
- Evidence names are not consistent either: expense-sharing-app has
  `plan-036`, unpadded `plan-24`, `plan-035-followup` and
  `native-glass-run-20261027` side by side; its completion tags are also
  mixed (`mstack/plan-1-done` and `mstack/plan-001-done` both exist).
  The tag is written as `mstack/plan-${PLAN_ID}-done` at
  `skills/mstack-run/SKILL.md:1170`.

### What already cleans up (verified)

- Step 7e removes only the worktrees the current iteration created
  (`skills/mstack-run/SKILL.md:1330-1356`).
- `handoff.sh prune` deletes handoff checkpoints older than 7 days
  (`skills/mstack-run/scripts/handoff.sh:337-360`, `find ... -mtime +6`),
  run automatically by mstack-handoff (`skills/mstack-handoff/SKILL.md:548-558`).
- `checkpoint.sh prune` deletes timestamped checkpoints older than 7 days and
  `.mstack/reviews/*.json` older than 30 days
  (`skills/mstack-run/scripts/checkpoint.sh:86-98`), run at
  `skills/mstack-run/SKILL.md:197`.

Nothing touches `evidence/`, the improvised folders, or other tasks'
worktrees.

## Open Questions For Matthew

**Decided by Matthew (picker, 2026-12-10):** Q1 retention = 14 days (newest
set per plan always kept). Q2 = move to the Trash. Q3 = never apply silently;
"can it prompt the user": any removal is proposed to the user as a question
(N entries, X GB, to the Trash) and `--apply` runs only on a yes. An
unattended run has no one to ask, so it reports only. Q4 is still open; the
default list below stands unless the eng review changes it.

Resolve the rest at the eng review; the plan states a default for each so the
review can approve the default instead.

1. **Retention age.** Default: 14 days since the newest file in the entry
   was modified, overridable with `--days N`. The newest evidence set per plan
   is always kept regardless of age.
2. **Trash, delete, or archive for `.mstack/` entries.** Default: move to
   the macOS Trash (`$HOME/.Trash`). Reasoning: the fleet rule is "unsure:
   move to the Trash; never delete fetched or collected data, archive it".
   Evidence is generated output (screenshots, recordings, logs a run made),
   not fetched data, so permanent deletion is defensible, but the Trash is the
   reversible choice for a first version. The cost: disk is not freed until
   the Trash is emptied. Alternatives: permanent delete (frees disk at once,
   not reversible) or archive to the Synology (keeps everything, needs the NAS
   mounted). Entries the script cannot tie to a finished plan are never moved
   at all, whichever answer is chosen.
3. **Is `--apply` ever automatic?** Default in this plan: never. 103: Run
   prune at plan completion and report it from wrap-up asks the same question
   for the completion hook and defaults to report-only.
4. **Regenerable ignored files.** A worktree whose only ignored files are
   dependency or build output can go; any other ignored file keeps it.
   Default list: `node_modules/`, `.venv*/`, `venv/`, `__pycache__/`,
   `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`, `dist/`, `build/`,
   `.next/`, `.turbo/`, `coverage/`, `target/`, `test-results/`,
   `.DS_Store`. Add or remove entries.

## Requirements

Matthew, or an agent doing disk hygiene for him, runs one command in a repo
and gets a trustworthy list of what mstack left behind that is safe to
remove, with sizes, and the reason everything else is kept. A second run with
`--apply` removes exactly that list. Today the same answer takes a manual
`du`, a per-worktree `git status`, a per-plan status lookup and a judgment
call for each of hundreds of entries.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] `skills/mstack-run/scripts/prune.sh` exists, is committed `100755`,
      sources `skills/mstack-run/scripts/lib.sh`, and accepts
      `[--repo DIR] [--ref REF] [--days N] [--json] [--apply]`. With no
      flags it inspects the repo containing the working directory, prints the
      report, and changes nothing on disk: the smoke suite records a
      `find <fixture> -exec stat` listing before and after a report-only run
      and asserts the two are identical.
- [ ] Integration ref: `--ref` when given; otherwise the local branch named
      by `refs/remotes/origin/HEAD` (so `refs/heads/main`, never
      `origin/main`, because mstack-run never pushes, per
      `skills/mstack-run/SKILL.md:6`); otherwise local `main`, then `master`.
      If none resolves, the script prints one line naming the problem, lists
      nothing, and exits `EXIT_PRUNE_NO_REF` (41), a new constant in
      `skills/mstack-run/scripts/lib.sh` next to `EXIT_WAIVER_INVALID`
      (`skills/mstack-run/scripts/lib.sh:207`). 41 and 42 are unused there
      today.
- [ ] Run-state scan covers exactly these locations and no other:
      the children of `.mstack/evidence/`, `.mstack/completed-worktree-state/`
      and `.mstack/retained-worktree-evidence/`, plus top-level
      `.mstack/recovery-*` and `.mstack/execution-*` directories. Every other
      `.mstack/` entry (`reviews/`, `handoffs/`, `checkpoints/`, `stashed/`,
      `amendments/`, the config file, `health-history.jsonl`, and anything
      unknown) never appears in the output, in either mode. The scanned names
      are the ones measured on 2026-12-10 (see Summary); `evidence/plan-NNN`
      is the one written by `skills/mstack-run/references/verification-spec.md:31`.
- [ ] Plan id parsing is strict: an entry yields a plan id only from a
      leading `plan-<digits>`, a leading `<3 digits>` followed by end or `-`,
      or `recovery-<digits>-`. Anything else (for example
      `native-glass-run-20261027`, `execution-20261116`,
      `cleanup-20261021-diagnosis-01a155e5`) is reported `keep` with reason
      `no-plan-id` and its size, and is never eligible for `--apply`.
- [ ] A run-state entry is `prune` only when ALL hold, and otherwise `keep`
      with the first failing reason: (1) its plan id resolves to exactly one
      plan file under the repo's plans dir or its `archive/` in the
      integration ref's tree (`git ls-tree`, not the working tree), with
      `status: done` in that committed copy (reason `plan-not-done` or
      `plan-not-found`); (2) a tag `mstack/plan-<id>-done`, zero-padded or
      not (both forms exist, see Summary; the tag name comes from
      `skills/mstack-run/SKILL.md:1170`), points at a commit that is an
      ancestor of the integration ref (reason `not-integrated`); (3) no file
      inside it was modified within `--days` (default 14) (reason `recent`);
      (4) it is not the newest entry for that plan id across all scanned
      locations (reason `newest-for-plan`).
- [ ] Worktree scan covers only worktrees that the primary checkout's
      `git worktree list --porcelain` registers AND whose path is under
      `<repo>/.worktrees/`. A worktree is `prune` only when ALL hold, and
      otherwise `keep` with the first failing reason: not `locked` (reason
      `locked`); its directory exists (reason `missing`; prune never runs
      `git worktree prune`); HEAD is an ancestor of the integration ref
      (reason `not-integrated`); `git --no-optional-locks status
      --porcelain` is empty (reason `dirty`); every entry of
      `git --no-optional-locks status --porcelain --ignored` matches the
      regenerable list in Design (reason `ignored-content:<first path>`; an
      ignored `.mstack/` inside the worktree always fails this); no process
      has its working directory inside it and no tmux pane's working path is
      inside it (reason `in-use`).
- [ ] The liveness probes fail closed: if `lsof` is missing or exits with an
      error other than "nothing found", or a tmux server is running and
      `tmux list-panes -a` fails, every worktree is `keep` with reason
      `liveness-unknown`. The smoke suite stubs `lsof` and `tmux` through a
      `PATH` directory and never talks to a real tmux server.
- [ ] Report format: one line per entry,
      `<prune|keep>\t<run-state|worktree>\t<bytes>\t<path>\t<reason>`
      (reason `eligible` for `prune`), then a footer with the count and total
      size of each action. `--json` prints one JSON object per line with keys
      `repo`, `class`, `path`, `bytes`, `action`, `reason` and no footer.
      Sizes come from `du -sk` times 1024.
- [ ] `--apply` re-checks every `prune` entry immediately before acting and
      skips any that no longer qualifies (reason `changed-since-report`). It
      moves run-state entries into `${MSTACK_TRASH_DIR:-$HOME/.Trash}` under a
      unique name (`<repo-name>-<entry>-<timestamp>`), and skips them with
      reason `no-trash` when that directory does not exist. It removes
      worktrees with `git -C <primary> worktree remove <path>` and never
      passes `--force`, `-f`, or `--unlock`. It prints one line per action
      taken. If any action fails it exits `EXIT_PRUNE_APPLY_PARTIAL` (42);
      otherwise 0.
- [ ] Nothing outside `<repo>/.mstack/`, `<repo>/.worktrees/` and the
      trash directory is read for removal or written. In particular
      `~/.local/state/fleet/` is never touched. No environment variable or
      config key turns `--apply` on.
- [ ] `skills/mstack-run/scripts/prune-smoke.sh` exists, is committed
      `100755`, builds its fixture repos under `mktemp -d`, removes them on
      exit (the `fd6deee` lesson from pick-next-smoke), and covers each case
      in Verification. It is registered in the `AGENTS.md` smoke list and in
      the hook suite list in `skills/mstack-run/hooks/pre-commit:113`, copied
      to `.githooks/pre-commit` (the two files are identical on 2026-12-10). If
      101: make the pre-commit smoke suite pass on Windows and WSL, and add
      seam-check-smoke to it has landed first and moved the suite list into
      its new runner script, register it there instead.

## Design

**Files expected to change:**

- `skills/mstack-run/scripts/prune.sh` (new, 100755): the command.
- `skills/mstack-run/scripts/prune-smoke.sh` (new, 100755): fixture suite.
- `skills/mstack-run/scripts/lib.sh`: add `EXIT_PRUNE_NO_REF=41` and
  `EXIT_PRUNE_APPLY_PARTIAL=42` with a comment in the style of the
  surrounding table.
- `skills/mstack-run/hooks/pre-commit` and `.githooks/pre-commit`: add
  `prune-smoke` to the suite list (or `repo-smoke.sh` if plan 101 moved it).
- `AGENTS.md`: one line in the smoke list,
  `bash skills/mstack-run/scripts/prune-smoke.sh # report-only by default; every keep rule holds; --apply never forces`.

**Structure.** `prune.sh` builds the candidate list in one function
(`prune_scan`) that both modes call, so report and apply cannot disagree.
`--apply` calls `prune_scan`, then for each `prune` entry calls the same
per-entry predicate again (`prune_check_entry`) before acting. Plan-file
lookup uses `git ls-tree -r --name-only <ref> -- <plans dir>` and
`git show <ref>:<path>`; do not reuse `resolve_plan_ref`, which reads the
working tree.

**Newest-for-plan.** Group eligible-so-far entries by numeric plan id
(`10#` arithmetic so `024` and `24` group together), across all scanned
locations; the entry with the newest modification time keeps with reason
`newest-for-plan`. "Modification time" for a directory entry is the newest
file inside it; use `find <entry> -newermt "<cutoff>" -print -quit` for the
age test so a 12 GB tree is not walked twice.

**Regenerable ignored list** (Open Question 4): match on path segments, not
substrings: `node_modules/`, `.venv*/`, `venv/`, `__pycache__/`,
`.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`, `dist/`, `build/`,
`.next/`, `.turbo/`, `coverage/`, `target/`, `test-results/`, `.DS_Store`.
Keep it in one array at the top of the script.

**Liveness.** `lsof -d cwd -Fn` lists every process's current directory
(macOS and Linux); a worktree is in use when any `n` line equals the path or
starts with `<path>/`. `tmux list-panes -a -F '#{pane_current_path}'` only
when `tmux info` reports a running server; no server is not an error. A cctrl
session probe is deliberately left out of this plan: eng review should decide
whether cctrl exposes session working directories in a stable form; until
then the cwd probe covers any session whose processes are alive.

**Trash.** `mv` into the trash directory with a unique name; do not use
Finder scripting. A cross-volume `mv` copies, so the report notes the trash
directory's volume when it differs from the repo's. Linux has no default
trash: `no-trash` skips are expected there.

**Edge cases the worker must handle:**

- Paths with spaces (fixture: a worktree named `a b`).
- A worktree registered under `.worktrees/` whose directory is gone: `keep`,
  `missing`. Never run `git worktree prune`.
- A run-state entry that is a file, not a directory (e.g.
  `retained-worktree-evidence/actual51-full-plan-repass.json`): same rules,
  id parse fails, `no-plan-id`.
- The repo itself is a linked worktree: resolve the primary checkout with
  `git worktree list --porcelain` (first entry) and scan that.
- A plan id with two plan files (duplicate ids): `plan-not-found`, fail
  closed.

**Out of scope:**

- Calling prune from mstack-run or wrap-up: 103: Run prune at plan
  completion and report it from wrap-up.
- Deleting branches, running `git worktree prune`, touching worktrees outside
  `.worktrees/`, or harness-managed worktrees.
- Changing where agents preserve evidence (Step 7e prose): 103.
- A multi-repo sweep or a LaunchAgent: a weekly report-only LaunchAgent that
  runs `prune.sh` over `~/dev` belongs in the homelab repo, not mstack. It is
  a follow-up only.
- `handoff.sh prune` and `checkpoint.sh prune`: unchanged.

## Tasks

1. Add the two exit constants to `lib.sh`.
2. Write `prune-smoke.sh` first, with every case from Verification, against
   a stub `prune.sh` that exits 1, and confirm every case fails.
3. Write `prune.sh` (`prune_scan`, `prune_check_entry`, report, `--json`,
   `--apply`). `chmod +x` both scripts and
   `git update-index --chmod=+x` them.
4. Register the suite: `AGENTS.md` smoke list, `skills/mstack-run/hooks/pre-commit`,
   then `cp` it to `.githooks/pre-commit` (or `repo-smoke.sh` if 101 landed).
5. Run `bash -n`, `shellcheck`, `prune-smoke.sh`, `script-mode-smoke.sh`,
   and the full smoke list from `AGENTS.md`.
6. Run `prune.sh --repo /Users/matthew/dev/voice-studio` and
   `prune.sh --repo /Users/matthew/dev/expense-sharing-app` report-only and
   paste the footers into Implementation Notes. Do NOT run `--apply` against
   any real repo; that is Matthew's call.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/prune.sh skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/prune.sh skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [assert] `git ls-files -s skills/mstack-run/scripts/prune.sh` contains `100755`
- [assert] `grep -c prune-smoke .githooks/pre-commit skills/mstack-run/hooks/pre-commit AGENTS.md` contains `:1`
- [cmd] `diff skills/mstack-run/hooks/pre-commit .githooks/pre-commit`
- [assert] `grep -nE -- '--force|-f |--unlock' skills/mstack-run/scripts/prune.sh` prints nothing (checked by the smoke suite as an exit status)

`prune-smoke.sh` cases (each a fixture repo; each asserts the exact report
line):

1. Report-only changes nothing (stat listing before = after).
2. `evidence/plan-005` of a done, tagged, integrated plan, 20 days old, with
   a newer `evidence/plan-005-retry`: the older is `prune eligible`, the
   newer `keep newest-for-plan`.
3. Same plan, only one evidence entry: `keep newest-for-plan`.
4. Plan `status: done` only in the working tree, `in-progress` in the ref:
   `keep plan-not-done`.
5. Done plan whose tag is on an unmerged branch: `keep not-integrated`.
6. Unpadded `plan-5` groups with tag `mstack/plan-005-done` and vice versa.
7. Entry 3 days old: `keep recent`; `--days 1` flips it to eligible.
8. `native-glass-run-20261027` and a top-level file: `keep no-plan-id`.
9. `.mstack/reviews/`, `.mstack/handoffs/`, `.mstack/config.json` never
   appear in output.
10. Worktree with HEAD in `main`, clean, only `node_modules/` ignored:
    `prune eligible`; with an ignored `.mstack/evidence/x`:
    `keep ignored-content:.mstack/`.
11. Worktree dirty (untracked file): `keep dirty`; HEAD not in `main`:
    `keep not-integrated`; `git worktree lock`: `keep locked`; directory
    deleted: `keep missing`.
12. Stub `lsof` reporting a cwd inside the worktree: `keep in-use`; stub
    `lsof` exiting 2: every worktree `keep liveness-unknown`.
13. Worktree outside `.worktrees/`: absent from output.
14. No resolvable ref: exit 41, no entry lines.
15. `--apply` with `MSTACK_TRASH_DIR` set to a fixture dir: the eligible
    run-state entry is now in the trash dir, the eligible worktree is gone
    from `git worktree list`, every `keep` entry is byte-identical.
16. `--apply` where the eligible worktree gains an untracked file between
    scan and act (inject via a hook point the script exposes for tests, e.g.
    `PRUNE_TEST_BEFORE_ACT`): skipped `changed-since-report`, exit 0;
    a worktree whose `git worktree remove` fails: exit 42.
17. `--apply` with no trash dir: run-state entries `no-trash`, nothing moved.
18. `--json` lines parse with `jq -c .` and carry all six keys.
