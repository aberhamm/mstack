---
id: 102
title: Report and optionally remove finished mstack run state and integrated worktrees (prune.sh)
status: done
blocked-by: []
priority:
goal: prune-mstack-run-state
allows-migrations: false
needs-review: none
review-required: eng
review: adversarial
tui-fixture: n/a  # reads only tmux's pane_current_path (a directory) to detect live use; never scrapes pane content
created: 2026-12-10
completed: 2026-12-13
reviewed: false
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-12 by=plan-eng-review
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
removes exactly the "can go" entries and nothing else: the media files of a
finished plan's run state go to the Trash (recoverable) while its text
(`summary.md`, small `.md`/`.txt`/`.json`/`.log` files) stays forever, and
worktrees go through `git worktree remove` (which refuses anything with
uncommitted changes). A per-repo size budget (default 5 GB for `.mstack/`)
decides how much more to offer when the age rule alone is not enough: media
of the oldest finished plans goes first, and the three most recently
finished plans keep their media whole. Nothing calls `--apply` automatically
in this plan; wiring it into plan completion is 103: Run prune at plan
completion and report it from wrap-up.

**What changes in the code:** A new helper script in the shared mstack-run
scripts folder, with a smoke suite that builds throwaway fixture repos and
proves every keep rule holds. The smoke suite is added to the repo's single
suite registry, `skills/mstack-run/scripts/repo-smoke.sh` (101: make the
pre-commit smoke suite pass on Windows and WSL, and add seam-check-smoke to
it has landed, tag `mstack/plan-101-done`). Two new exit codes go into the
shared exit-code table. No skill prose changes in this plan.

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
`.worktrees/`. MacBook (`mattbook-pro`), **reported by another agent
(homelab disk-hygiene worker, 2026-12-11), not measured by this plan**:
almost no bloat; worktrees cloudflare-infra-mcp 1, django-celery-scraper 2,
mstack 3, tiktok-remotion 1, each under 0.1 GB, and `.mstack/` under 0.1 GB
in every repo. The older 2026-11-30 MacBook figures (408 worktrees, about
39 GB of evidence) are superseded.

**What the measurement means for scope.** The safe worktree rule (HEAD
already in the integration branch, nothing uncommitted) reclaims only about
2.3 GB of the roughly 55 GB of worktrees above. Most worktrees hold work that
never reached `main`, or have uncommitted changes. That is correct behaviour,
not a gap: those need Matthew's decision, so the report lists them as "keep"
with the reason, and he can decide them in one batch. The large wins are in
`.mstack/`, and they are media, not text (next section).

### Text vs media, and why there is a size budget (amended 2026-12-12)

The first version of this plan kept the newest evidence set per plan and the
canonical `evidence/plan-NNN/` folder whole. A report-only run of the partial
implementation (2026-12-12, saved under
`.mstack/evidence/plan-102/partial-impl-20261212/tracked.diff`) showed what
that means: in expense-sharing-app it offered 3 entries (0.34 GB) and kept
55 entries (16 GB), 23 of them `canonical-evidence` and 18 `newest-for-plan`;
in voice-studio it offered 0.02 GB of run state and kept 9.3 GB. The keep
rules protected almost everything, so the command would not fix the disk.
Matthew stopped the run and asked for a size budget (Open Questions,
decided 2026-12-12).

Measured read-only on the Studio, 2026-12-12 (`find -type f` plus `stat`):

| Repo | `.mstack/evidence/` | text files (`.md` `.txt` `.json` `.log` under 1 MB) | biggest media |
|---|---|---|---|
| expense-sharing-app | 12.6 GB, 126,241 files | 91 MB (87 MiB), 4,446 files; 23 `summary.md` | `.mp4` 2.2 GB, browser-cache blobs (`0~...` names) several GB |
| voice-studio | 7.9 GB | 294 MB, 44,867 files | `.wav` 4.5 GB, `.sqlite` 0.7 GB, `.gz` 0.2 GB |

The text is what a later reader needs: verification writes its record to
`.mstack/evidence/plan-${PLAN_ID}/summary.md`
(`skills/mstack-run/references/verification-spec.md:110`), and logs and JSON
results are small. Keeping all of it costs about 1-4% of the evidence. For
scale, every archived plan in this repo is 788 KB (`docs/plans/archive/`,
65 files). The media (video, audio, browser caches, databases, archives) is
what fills the disk and is not reread once a plan is done and integrated.

Prior art for the shape: gstack caps its own evidence log by size and age
(`LOG_MAX_BYTES = 2 * 1024 * 1024`, `LOG_PRUNE_DAYS = 30`,
`~/.claude/skills/gstack/bin/gstack-evidence:45-46`, verified 2026-12-12);
ccache (`max_size`) and Docker's build cache (`docker builder prune
--keep-storage`) evict oldest-first down to a size budget; GitLab's
"keep latest artifacts" keeps the most recent results whole. The last three
are unverified descriptions of public tools, cited for the pattern only.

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

**Decided by Matthew (picker, 2026-12-10):** Q1 retention = 14 days. Q2 =
move to the Trash. Q3 = never apply silently; "can it prompt the user": any
removal is proposed to the user as a question (N entries, X GB, to the
Trash) and `--apply` runs only on a yes. An unattended run has no one to ask,
so it reports only. Q4 is still open; the default list below stands unless
the eng review changes it.

**Decided by Matthew (picker, 2026-12-12): "Stop 102 and amend it".**

- **D1, size budget.** Keep the TEXT forever: in a done and tagged plan's
  run state, `summary.md` and small text files (`.md` `.txt` `.json` `.log`
  under 1 MB) always stay. MEDIA (every other file: video, audio, browser
  cache, log archives, anything else) of done plans becomes removable after
  `--days` (14), including in the plan's newest folder. This REPLACES the
  2026-12-10 "newest evidence set per plan always kept" rule and the
  `canonical-evidence` rule. Unfinished plans and entries with no plan id
  are still never touched. A per-repo `.mstack/` budget `--budget-gb`
  (default 5): when over budget, propose removing media from the OLDEST
  done plans first (ranked by completion tag date) until under budget; the
  last 3 done plans' media stays whole (`--keep-plans 3`). The 10 GB `large`
  flag line stays. Unchanged: report first; removal only to the Trash and
  only after the user says yes (fingerprinted approval file); unattended
  runs report only.
- **D2, no NAS archive.** "We should only be archiving to Synology when we
  actually need those files. I don't want to be archiving junk to my
  Synology." prune has no archive option. Archiving files that are actually
  needed is a deliberate manual act, outside this command (Out of scope).
- **D3, no follow-up plans** for "record only on failure" or "always write
  summary.md"; both are listed under Out of scope only.

Resolve the rest at the eng review; the plan states a default for each so the
review can approve the default instead.

1. **Retention age.** Default: 14 days since the newest file in the entry
   was modified, overridable with `--days N`. No entry is kept just for being
   the newest for its plan (D1); the text inside every entry is kept instead.
2. **Trash or delete for `.mstack/` media.** Decided: move to the macOS
   Trash (`$HOME/.Trash`). Reasoning: the fleet rule is "unsure: move to the
   Trash; never delete fetched or collected data, archive it". Evidence is
   generated output (screenshots, recordings, logs a run made), not fetched
   data, so permanent deletion is defensible, but the Trash is the reversible
   choice for a first version. The cost: disk is not freed until the Trash is
   emptied. Archiving to the Synology is ruled out (D2). Entries the script
   cannot tie to a finished plan are never moved at all.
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
      `[--repo DIR] [--ref REF] [--days N] [--budget-gb N] [--keep-plans N]
      [--large-mb N] [--json] [--write-approval FILE]
      [--apply [--paths-from FILE]]`. With no
      flags it inspects the repo containing the working directory, prints the
      report, and changes nothing on disk: the smoke suite records a listing
      of every path in the fixture with its type, size and modification time
      (never access time, which reads can move) before and after a
      report-only run and asserts the two are identical.
- [ ] Integration ref: `--ref` when given; otherwise the local branch named
      by `refs/remotes/origin/HEAD` (so `refs/heads/main`, never
      `origin/main`, because mstack-run never pushes, per
      `skills/mstack-run/SKILL.md:6`); otherwise local `main`, then `master`.
      If none resolves, the script prints one line naming the problem, lists
      nothing, and exits `EXIT_PRUNE_NO_REF` (41), a new constant in
      `skills/mstack-run/scripts/lib.sh` next to `EXIT_WAIVER_INVALID`
      (`skills/mstack-run/scripts/lib.sh:207`). 41 and 42 are unused there
      today.
- [ ] Run-state scan covers exactly these locations in the scanned repo and
      no other: the children of `<repo>/.mstack/evidence/`,
      `<repo>/.mstack/completed-worktree-state/` and
      `<repo>/.mstack/retained-worktree-evidence/`, plus top-level
      `<repo>/.mstack/recovery-*` and `<repo>/.mstack/execution-*`
      DIRECTORIES (top-level files are never scanned). Every other `.mstack/`
      entry (`reviews/`, `handoffs/`, `checkpoints/`, `stashed/`,
      `amendments/`, the config file, `health-history.jsonl`, and anything
      unknown) never appears in the output, in either mode. In particular
      mstack's live goal manifest (`MANIFEST_FILE` at `skills/mstack-run/scripts/lib.sh:797`, deleted only
      by mstack-run Step 7a step 10 at `skills/mstack-run/SKILL.md:1194`; it
      normally absent from this checkout, but the anomaly path keeps it for
      debugging, `skills/mstack-run/SKILL.md:1301`) is a top-level file and
      is never listed. Only `evidence/plan-NNN` is written by
      mstack (`skills/mstack-run/references/verification-spec.md:31`); the
      other names exist only in other repos and were measured read-only on
      2026-12-10 at `/Users/matthew/dev/expense-sharing-app/.mstack/completed-worktree-state/`,
      `/Users/matthew/dev/object-palette/.mstack/retained-worktree-evidence/`,
      `/Users/matthew/dev/object-palette/.mstack/recovery-012-broker-implementation-20261022/`
      and `/Users/matthew/dev/voice-studio/.mstack/execution-20261116/` (see
      Summary). The smoke fixtures recreate each shape.
- [ ] Plan id parsing is strict: an entry yields a plan id only from a
      leading `plan-<digits>`, a leading `<3 digits>` followed by end or `-`,
      or `recovery-<digits>-`. Anything else (for example
      `native-glass-run-20261027`, `execution-20261116`,
      `cleanup-20261021-diagnosis-01a155e5`) is reported `keep` with reason
      `no-plan-id` and its size, and is never eligible for `--apply`.
- [ ] Text vs media. Every regular file inside a run-state entry (or the
      entry itself, when the entry is a file) is TEXT when its basename is exactly the basename of
      the verification record `.mstack/evidence/plan-<id>/summary.md`
      (`skills/mstack-run/references/verification-spec.md:110`), in any
      directory of any run-state entry and of any size, or when its
      extension, case-insensitive, is one of `md`, `txt`, `json`, `log` AND
      its `du -k` size is under 1024 KB. Every other regular file is MEDIA.
      Symlinks and other non-regular files are never moved (they count as
      text). The extension list and the 1024 KB limit are one array and one
      constant (`PRUNE_TEXT_MAX_KB=1024`) at the top of `prune.sh`. Text is never removed by any mode or
      flag; only media is. A plan's text survives every `--apply`.
- [ ] A run-state entry is `prune` only when ALL hold, and otherwise `keep`
      with the first failing reason: (1) its plan id resolves to exactly one
      plan file under the repo's plans dir or its `archive/` in the
      integration ref's tree (`git ls-tree`, not the working tree), with
      `status: done` in that committed copy (reason `plan-not-done` or
      `plan-not-found`); (2) a tag `mstack/plan-<id>-done`, zero-padded or
      not (both forms exist, see Summary; the tag name comes from
      `skills/mstack-run/SKILL.md:1170`), peeled with `^{commit}` because the
      tag is annotated, points at a commit that is an ancestor of the
      integration ref (reason `not-integrated`); (3) the plan is not one of
      the `--keep-plans` (default 3) most recently completed plans (reason
      `keep-plans`; ranking below); (4) the entry holds at least one media
      file (reason `text-only`); (5) no file inside it was modified within
      `--days` (default 14) (reason `recent`), unless the budget rule below
      selects it. An entry that passes all five is `prune` with reason
      `eligible`; one selected by the budget rule is `prune` with reason
      `over-budget`. There is no `newest-for-plan` and no
      `canonical-evidence` reason: `evidence/plan-<id>` is judged like every
      other entry, and its `.mstack/evidence/plan-<id>/summary.md` stays
      because it is text.
- [ ] Completion ranking. A plan's completion time is the tagger date of the
      `mstack/plan-<id>-done` tag that satisfied rule (2) (the older one when
      both the padded and unpadded tag do), read with `git for-each-ref
      --format='%(taggerdate:unix)'`, falling back to the committer date of
      the peeled commit for a lightweight tag. The `--keep-plans` set is the
      N plans with the newest completion times among ALL plans that pass
      rules (1) and (2), whether or not they have run state. Ties break by
      higher plan id first. `--keep-plans 0` protects none.
- [ ] Size budget (`.mstack/` only; worktrees never count). Let `TOTAL` be
      `du -sk <repo>/.mstack` times 1024 and `PROJECTED` be `TOTAL` minus
      the media bytes of every `eligible` entry. If `--budget-gb` is above 0
      and `PROJECTED` is over `--budget-gb` × 1024³, the entries that failed
      ONLY rule (5) `recent` are candidates; take candidate plans oldest
      completion first, mark every candidate entry of that plan `prune
      over-budget`, subtract its media bytes from `PROJECTED`, and stop after
      the first plan that brings `PROJECTED` to or under the budget.
      Entries never become candidates through any other failed rule, so
      unfinished, unintegrated, `keep-plans`, `text-only` and `no-plan-id`
      entries stay whatever the budget. `--budget-gb 0` turns the budget
      rule off. The smoke suite sets the budget in bytes through the test
      hook `PRUNE_TEST_BUDGET_BYTES` (overrides `--budget-gb`; it can only
      change which entries are proposed, never turn `--apply` on).
- [ ] Worktree scan covers only worktrees that the primary checkout's
      `git worktree list --porcelain` registers AND whose path is under
      `<repo>/.worktrees/`. A worktree is `prune` only when ALL hold, and
      otherwise `keep` with the first failing reason: not `locked` (reason
      `locked`); its directory exists (reason `missing`; prune never runs
      `git worktree prune`); HEAD is an ancestor of the integration ref
      (reason `not-integrated`); `git --no-optional-locks status
      --porcelain --untracked-files=all` is empty (reason `dirty`); every
      entry of `git --no-optional-locks status --porcelain --ignored
      --untracked-files=all` matches the
      regenerable list in Design (reason `ignored-content:<first path>`,
      where the path is cut to its first segment plus `/` when Git lists a
      file deeper than that, so an ignored file anywhere under the
      worktree's `.mstack/` reports `ignored-content:.mstack/`; an ignored `.mstack/` inside the worktree
      always fails this); no process
      has its working directory inside it, no tmux pane on any tmux server
      has its working path inside it, and no installed skill resolves inside
      it (reason `in-use`). Installed skills are the primary checkout's
      `git config --get-all mstack.skillDir` values (written by `setup:193`),
      every symlink directly under (setup links with `ln -sf`, `setup:144`),
      and every `mstack-run/.mstack-source-root` file beneath (copy-mode
      installs write it into the copied `mstack-run` skill, `setup:141`),
      each skill directory `setup` recognises (`is_skill_dir`,
      `setup:84-92`: `~/.config/skillshare/skills`, `~/.agents/skills`,
      `~/.codex/skills`, `~/.claude/skills`, `~/.copilot/skills`,
      `~/.cursor/skills`, `~/.gemini/skills`), the primary checkout's own
      repo-local skill roots that the shipped hook also loads from
      (`<primary>/.github/skills`, `<primary>/.agents/skills`,
      `<primary>/.claude/skills`, `<primary>/.cursor/skills`,
      `<primary>/.gemini/skills`; `skills/mstack-run/hooks/pre-commit:59-60`)
      and the same five roots inside every OTHER registered worktree (the
      hook resolves them from whichever checkout it runs in,
      `skills/mstack-run/hooks/pre-commit:52`),
      plus `$MSTACK_SKILL_DIR` when set (`setup:95`). For every root, the
      root itself is tested too (a root that is itself a symlink, such as a
      sibling's `.github/skills` linked into the candidate, counts), not only
      its children; each target is resolved with `pwd -P` before the
      inside-the-worktree test. Honest residual: a skill linked into a custom
      `MSTACK_SKILL_DIR` that is not set when prune runs is invisible to this
      probe (`mstack.skillDir` does not help there: `setup:193` always sets
      it to the source checkout's own `skills/`, never to the install
      target).
- [ ] The liveness probes fail closed: if `lsof` is missing, exits above 1,
      or exits 1 with anything on stderr (partial output after a permission
      error is not "nothing found"), or any tmux socket's `list-panes -a`
      fails, or `tmux -S <socket> info` fails with anything other than the
      no-server / connection-refused message of a stale socket, every
      worktree is `keep` with reason `liveness-unknown`. Only a socket
      proven stale is skipped. The smoke suite stubs `lsof` and `tmux` through a
      `PATH` directory, points `TMUX_TMPDIR` and `HOME` at fixture
      directories, and never talks to a real tmux server.
- [ ] Report format: one line per entry,
      `<prune|keep>\t<run-state|worktree>\t<bytes>\t<path>\t<reason>`
      (reason `eligible` or `over-budget` for a run-state `prune`, `eligible`
      for a worktree `prune`). `<bytes>` is what `--apply` would free: for a
      run-state `prune` line, the media bytes only; for every other line, the
      whole entry. Then a footer: exactly four lines
      `total\t<prune|keep>\t<run-state|worktree>\t<count>\t<bytes>`, one per
      action and class, zero counts included, each summing its lines'
      `<bytes>` (103: Run prune at plan completion and report it from
      wrap-up reads them with `grep '^total'` and needs the per-class split
      for its question); then one line
      `text\tkept\t<file count>\t<bytes>` (the text left in place inside
      `prune` run-state entries); then one line
      `budget\t<budget bytes>\t<TOTAL>\t<PROJECTED after every prune line>\t<under|over|off>`.
      `grep -c '^total'` is always 4. `--json` prints one JSON object per
      line with keys `repo`, `class`, `path`, `bytes`, `action`, `reason`,
      `large`, `text_bytes` (text left in place; 0 except on run-state
      `prune` lines) and no footer. Every size is `du -k` times 1024: `du -sk`
      per entry, `du -ak` (one pass) for the per-file text/media split, so
      entry, media and budget figures use the same block arithmetic.
- [ ] Large-folder flag (report only): every scanned run-state entry or
      worktree, whether `prune` or `keep`, whose size is over `--large-mb`
      (default 10240, i.e. 10 GB; `0` disables; size here is always the
      whole entry, media and text, even on a `prune` line) gets one extra line
      `large\t<run-state|worktree>\t<bytes>\t<path>\tover-<N>MB` right after
      its entry line (and `"large": true` in `--json`). It is never a reason:
      it does not change `action`, never makes an entry eligible, and is
      ignored by `--apply`. The footer and `grep '^total'` are unaffected.
      Source: the global agent rule "Watch the size of folders you write ...
      Prune them once integrated or when one passes ~10 GB, and report what
      you kept and why" (`~/.config/agents/AGENTS.md:87`, homelab commit
      `f6fb937b`); the flag tells the reader which kept entries that rule
      asks them to look at.
- [ ] `--apply` re-checks every `prune` entry immediately before acting and
      skips any that no longer qualifies (reason `changed-since-report`).
      The budget selection is global, so it is never re-derived per entry:
      `--apply` takes the `over-budget` set from its own fresh `prune_scan`,
      and the per-entry re-check of an `over-budget` entry re-tests rules
      (1)-(4) and its fingerprint only.
      `--write-approval FILE` (report mode) writes one line per `prune`
      entry, `<path>\t<fingerprint>`, where the fingerprint is the HEAD
      commit for a worktree and
      `<media bytes>:<media file count>:<newest media file mtime, epoch>` for
      a run-state entry. `--paths-from FILE` reads that file and limits
      `--apply` to entries that are in FILE, still eligible, AND still have
      the same fingerprint; an entry eligible now but absent from FILE is
      left alone with reason `not-approved`, and any path in FILE that is
      no longer eligible for whatever reason, or whose fingerprint changed
      (for example a folder replaced at the same path after the question),
      is left alone and printed with reason `changed-since-report`. Without
      `--paths-from`, `--apply` acts on the fresh scan (manual CLI use). For a
      run-state entry it moves ONLY the media files into
      `${MSTACK_TRASH_DIR:-$HOME/.Trash}` under a unique folder
      (`<repo-name>-<entry>-<timestamp>`, where `<entry>` is the path
      relative to `.mstack/` with every `/` replaced by `-`), keeping each
      file's path relative to the entry; text files, symlinks and the
      directories themselves stay in place (emptied directories are left,
      not removed). An entry that is itself a media file moves as that one
      file. Immediately before each move it resolves the file's parent with
      `pwd -P` and moves it only if that lies inside `pwd -P` of
      `<repo>/.mstack/`; the scan never follows symlinks (`find -P`, a
      symlinked directory is never descended), so a parent swapped for a
      symlink between scan and act is skipped `changed-since-report`, never
      followed out of `.mstack/`. Honest residual: a parent swapped in the
      instant between that check and the `mv` is not caught (shell has no
      `openat`); prune runs as the repo's owner on the owner's own files, so
      this is a race with the owner's own processes, not a security
      boundary. It skips run-state entries with reason
      `no-trash` when the trash directory does not exist. Honest residual:
      the fingerprint is a change detector, not an identity proof; a worktree
      recreated at the same path and HEAD, or replacement media with the
      same bytes, count and newest mtime, passes it. Every rule is still
      re-checked at act time, so such an entry is moved only if it is itself
      eligible. It removes
      worktrees with `git -C <primary> worktree remove <path>`, the path as
      the only argument after `remove`, and never passes `--force`, `-f`, or
      `--unlock`. It prints one line per action
      taken. If any action fails it exits `EXIT_PRUNE_APPLY_PARTIAL` (42);
      otherwise 0.
- [ ] Nothing outside `<repo>/.mstack/`, `<repo>/.worktrees/` and the
      trash directory is read for removal or written, except the
      caller-named `--write-approval FILE` and the worktree registration that `git worktree remove` itself deletes from the common
      git directory (`<git-common-dir>/worktrees/<name>`). In particular
      `~/.local/state/fleet/` is never touched, and nothing is copied or
      archived to a NAS or any other location (D2). No environment variable
      or config key turns `--apply` on.
- [ ] `skills/mstack-run/scripts/prune-smoke.sh` exists, is committed
      `100755`, builds its fixture repos under `mktemp -d`, removes them on
      exit (the `fd6deee` lesson from pick-next-smoke), and covers each case
      in Verification. It is registered in the `suites=(...)` array of
      `skills/mstack-run/scripts/repo-smoke.sh:39`, the single canonical
      suite registry that the pre-commit hook calls
      (`skills/mstack-run/hooks/pre-commit:108`) and that `AGENTS.md` names
      (plan 101 moved the list there; neither the hook files nor `AGENTS.md`
      carry a per-suite list any more, so they do not change).

## Design

**Files expected to change:**

- `skills/mstack-run/scripts/prune.sh` (new, 100755): the command, including
  the functions `prune_scan` and `prune_check_entry`, the `--json` key
  `text_bytes` and the `PRUNE_TEXT_MAX_KB` constant. It reads
  the standard tmux variable `TMUX_TMPDIR` (socket directory) and
  `MSTACK_TRASH_DIR`, and exposes the test hooks `PRUNE_TEST_BEFORE_ACT` and
  `PRUNE_TEST_BUDGET_BYTES`.
- `skills/mstack-run/scripts/prune-smoke.sh` (new, 100755): fixture suite.
- `skills/mstack-run/scripts/lib.sh`: add `EXIT_PRUNE_NO_REF=41` and
  `EXIT_PRUNE_APPLY_PARTIAL=42` with a comment in the style of the
  surrounding table.
- `skills/mstack-run/scripts/repo-smoke.sh`: add `prune-smoke` to
  `suites=(...)`.

**Structure.** `prune.sh` builds the candidate list in one function
(`prune_scan`) that both modes call, so report and apply cannot disagree.
`--apply` calls `prune_scan`, then for each `prune` entry calls the same
per-entry predicate again (`prune_check_entry`) before acting. Plan-file
lookup uses `git ls-tree -r --name-only <ref> -- <plans dir>` and
`git show <ref>:<path>`; do not reuse `resolve_plan_ref`, which reads the
working tree.

**Text stays, media goes (D1).** The unit of removal is the media inside an
entry, not the entry. One `du -ak <entry>` pass gives every file's size;
classify each regular file as text or media (acceptance criterion), sum the
media bytes, and keep the media file list for `--apply`. Plan ids group
numerically (`10#` arithmetic so `024` and `24` are one plan) for the
completion ranking and the budget walk. There is deliberately no per-plan
"newest" or "canonical" protection any more: the 2026-12-12 partial run
showed those two rules kept 41 of 58 entries and 16 GB in expense-sharing-app
(Summary). The verification record survives because `summary.md` and the
small logs and JSON next to it are text.

**Budget walk.** Compute every entry's action and reason first (rules 1-5,
no budget). Then, only if the budget is on and `PROJECTED` is over it, walk
the candidate plans (entries whose only failure was `recent`) in ascending
completion time, flipping each plan's candidate entries to `prune
over-budget` until `PROJECTED` is at or under the budget. The walk works on
whole plans so a plan's media goes together. Ages and the `--keep-plans` set
are both computed once per run, so report and `--apply` agree (same
`prune_scan`). If even the full walk cannot reach the budget (most of
`.mstack/` is `no-plan-id`, unfinished, protected or text), the `budget` line
says `over` and the report is the explanation; nothing else happens.

"Modification time" for a directory entry is the newest
file inside it; use `find <entry> -newermt "<cutoff>" -print -quit` for the
age test so a 12 GB tree is not walked twice.

**Regenerable ignored list** (Open Question 4): match on path segments, not
substrings: `node_modules/`, `.venv*/`, `venv/`, `__pycache__/`,
`.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`, `dist/`, `build/`,
`.next/`, `.turbo/`, `coverage/`, `target/`, `test-results/`, `.DS_Store`.
Keep it in one array at the top of the script.

**Liveness.** `lsof -d cwd -Fn` lists every process's current directory
(macOS and Linux); a worktree is in use when any `n` line equals the path or
starts with `<path>/`. tmux: cctrl runs sessions on a second server
(`tmux -L fleet`, see cctrl's `CHANGELOG.md` "Second tmux server"), so a
default-server probe alone misses them. Enumerate every socket in
`${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)/` and, for each, run
`tmux -S <socket> list-panes -a -F '#{pane_current_path}'`; a socket whose
`tmux -S <socket> info` fails with the no-server / connection-refused message
is stale and skipped; any other failure is `liveness-unknown` (acceptance
criterion).
No cctrl-specific probe: the socket sweep plus the cwd probe cover cctrl
sessions without coupling mstack to cctrl's config. Installed skills: see
the acceptance criterion; a worktree that a skill symlink or
`mstack.skillDir` resolves into is `in-use` even with no live process.

**Trash.** `mv` each media file into the entry's unique trash folder
(`mkdir -p` its parent there first); do not use Finder scripting. A
cross-volume `mv` copies, so the report notes the trash directory's volume
when it differs from the repo's. Linux has no default trash: `no-trash`
skips are expected there. No NAS or archive destination exists (D2).

**Edge cases the worker must handle:**

- Paths with spaces (fixture: a worktree named `a b`).
- A worktree registered under `.worktrees/` whose directory is gone: `keep`,
  `missing`. Never run `git worktree prune`.
- A run-state entry that is a file, not a directory (e.g.
  `retained-worktree-evidence/actual51-full-plan-repass.json`): same rules,
  id parse fails, `no-plan-id`. A file entry that does carry a plan id is
  classified as one file: text stays (`text-only`), media can move.
- File names with spaces, newlines or leading dashes inside evidence (the
  measured browser-cache blobs are named `0~<base64>`): read the `du -ak`
  and `find` output NUL-safely or line-safely and pass paths after `--`.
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
- Archiving anything to the Synology or another NAS (D2). prune only reports
  and moves media to the Trash. Files that are actually needed later are
  archived by a deliberate manual act, not by this command.
- Recording evidence only on failure, and making verification always write
  `summary.md` (D3): not planned; no follow-up plan is queued for either.

## Tasks

0. Starting point: a partial implementation of the ORIGINAL (pre-budget)
   design was saved, not committed, at
   `.mstack/evidence/plan-102/partial-impl-20261212/` (`prune.sh`,
   `prune-smoke.sh`, `tracked.diff` with the `lib.sh` constants and the
   `repo-smoke.sh` registration). Read it first; reuse what still matches
   (ref resolution, plan-id parsing, plan lookup in the ref, tag check,
   worktree rules, liveness probes, approval file, `--apply` skeleton), and
   drop its `newest-for-plan` / `canonical-evidence` logic and the smoke
   cases that assert them. It is a reference, not the deliverable: every
   criterion above is checked against the code that lands, and the folder
   itself is never committed or edited.
1. Add the two exit constants to `lib.sh`.
2. Write `prune-smoke.sh` first, with every case from Verification, against
   a stub `prune.sh` that exits 1, and confirm every case fails.
3. Write `prune.sh` (`prune_scan`, text/media classification, the budget
   walk, `prune_check_entry`, report, `--json`, `--apply`). `chmod +x` both
   scripts and `git update-index --chmod=+x` them.
4. Register the suite in `skills/mstack-run/scripts/repo-smoke.sh`.
5. Run `bash -n`, `shellcheck`, `prune-smoke.sh`, `script-mode-smoke.sh`,
   and `repo-smoke.sh`.
6. Run `prune.sh --repo /Users/matthew/dev/voice-studio` and
   `prune.sh --repo /Users/matthew/dev/expense-sharing-app` report-only and
   paste the footers (the four `total` lines, the `text` line and the
   `budget` line) into Implementation Notes, with the count of each keep
   reason. Do NOT run `--apply` against any real repo; that is Matthew's
   call.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/scripts/prune.sh skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/*.sh`
- [cmd] `bash skills/mstack-run/scripts/prune-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [assert] `git ls-files -s skills/mstack-run/scripts/prune.sh` contains `100755`
- [assert] `grep -c prune-smoke skills/mstack-run/scripts/repo-smoke.sh` contains `1`
- [cmd] `bash -c '! grep -qE "worktree +remove +-" skills/mstack-run/scripts/prune.sh'`
- [cmd] `bash -c '! grep -q "worktree unlock" skills/mstack-run/scripts/prune.sh'`
- [cmd] `bash -c '! grep -qE "newest-for-plan|canonical-evidence" skills/mstack-run/scripts/prune.sh'`

The negated greps above exit 0 only when no option of any kind follows
`worktree remove`, no `worktree unlock` appears, and neither retired keep
reason survives (a `grep -c` with zero matches exits 1, so it cannot be the
check); the first two are scoped to the worktree call on purpose, since a
bare `-f` pattern would also match ordinary file tests in the script. Smoke
case 20 additionally records every `git` argv through a `PATH` shim and
asserts no `worktree remove` call carries an option.

`prune-smoke.sh` cases (each a fixture repo; each asserts the exact report
line). Unless a case says otherwise, run with `--budget-gb 0` so the budget
rule does not interfere, and with plans 6, 7 and 8 done, tagged and
integrated AFTER plan 5 (tagger dates set with `GIT_COMMITTER_DATE`), so the
default `--keep-plans 3` protects 6-8 and not 5. Media fixtures are 2 MB
files (so the `du -k` rounding cannot hide them).

1. Report-only changes nothing (stat listing before = after).
2. Done, tagged, integrated plan 5, all entries older than 20 days:
   `evidence/plan-005` (holding `summary.md`, a 2 KB `notes.txt`, a 2 KB
   `result.json`, a 2 MB `video.mp4` and a 2 MB `big.log`),
   `completed-worktree-state/005` (a 2 MB `cache.bin`) and the newer
   `evidence/plan-005-retry` (a 2 MB `shot.png`): all three are `prune
   eligible`; the `evidence/plan-005` line's bytes equal the `du -k` sum of
   `video.mp4` and `big.log` only, and its `--json` `text_bytes` equals the
   sum for `summary.md`, `notes.txt` and `result.json`. No output line
   contains `newest-for-plan` or `canonical-evidence`.
3. An entry of plan 5 holding only `summary.md` and a 2 KB `result.json`:
   `keep text-only`.
4. A 2 MB `summary.md` is text; a 2 MB `trace.json` is media; `REPORT.MD`
   (upper case) under 1 MB is text; a symlink inside an eligible entry is
   never counted as media and is still there after `--apply`.
5. Plan `status: done` only in the working tree, `in-progress` in the ref:
   `keep plan-not-done`.
6. Done plan whose tag is on an unmerged branch: `keep not-integrated`.
7. Unpadded `plan-5` groups with tag `mstack/plan-005-done` and vice versa.
8. Entry 3 days old: `keep recent`; `--days 1` flips it to eligible.
9. `native-glass-run-20261027` and a top-level file: `keep no-plan-id`.
10. `.mstack/reviews/`, `.mstack/handoffs/`, `.mstack/config.json`,
    `.mstack/execution-manifest.json` and a top-level
    `.mstack/recovery-012-x.json` file never appear in output.
11. keep-plans: old media entries of plans 6, 7 and 8 are `keep keep-plans`;
    `--keep-plans 2` flips plan 6's to `prune eligible`; `--keep-plans 0`
    flips all three. Ranking is by tag date, not plan id: a plan 9 tagged
    BEFORE plan 5 is not protected and its old media entry is eligible.
12. Budget walk: plans 4 and 5 each have one 3-day-old entry with 2 MB of
    media (plan 4 completed before plan 5); with `PRUNE_TEST_BUDGET_BYTES`
    set to `TOTAL` minus 1 MB, plan 4's entry is `prune over-budget`, plan
    5's stays `keep recent`, and the `budget` line ends `under`; with it set
    to 1, both are `prune over-budget`, the protected plans 6-8 and every
    `text-only`, `plan-not-done` and `no-plan-id` entry are unchanged, and
    the line ends `over`; with `--budget-gb 0` both stay `keep recent` and
    the line ends `off`. Then, on a FRESH copy of that fixture, write a `--write-approval`
    file from a budget-1 report of that same copy and run `--apply
    --paths-from` it, budget still 1: both
    `over-budget` entries' media move (the act-time re-check skips rule (5)
    for them, so a correct budget selection is never rejected as
    `changed-since-report`); and on a second fresh copy, with the approval
    file written at budget 1 and the budget raised to `TOTAL` before the
    `--apply` (so the fresh scan no longer selects them), both print
    `changed-since-report` and nothing moves.
13. Footer shape: `grep -c '^total'` is 4, exactly one `text` line and one
    `budget` line follow, and the `total` byte sums equal the sums of their
    entry lines.
14. Worktree with HEAD in `main`, clean, only `node_modules/` ignored:
    `prune eligible`; with an ignored `.mstack/evidence/x`:
    `keep ignored-content:.mstack/`.
15. Worktree dirty (untracked file): `keep dirty`, also with
    `git config status.showUntrackedFiles no` set in the fixture repo (and
    an ignored `.mstack/` is still reported `ignored-content:.mstack/`); HEAD not in `main`:
    `keep not-integrated`; `git worktree lock`: `keep locked`; directory
    deleted: `keep missing`.
16. Stub `lsof` reporting a cwd inside the worktree: `keep in-use`; stub
    `lsof` exiting 2, or exiting 1 with a permission error on stderr: every
    worktree `keep liveness-unknown`; a stub `tmux` whose `info` fails with
    an error other than no-server: every worktree `keep liveness-unknown`;
    a symlink in the fixture primary's `.claude/skills`, or in a second
    registered worktree's `.claude/skills`, or a second worktree's whole
    `.github/skills` directory being a symlink, resolving into the worktree:
    `keep in-use`; stub `tmux`
    with two sockets in the fixture `TMUX_TMPDIR`, a pane on the second one
    inside the worktree: `keep in-use`; a symlink in the fixture
    `$HOME/.claude/skills` resolving into the worktree: `keep in-use`; a
    fixture `$HOME/.agents/skills/mstack-run/.mstack-source-root` naming the
    worktree: `keep in-use`.
17. Worktree outside `.worktrees/`: absent from output.
18. No resolvable ref: exit 41, no entry lines.
19. `--apply` with `MSTACK_TRASH_DIR` set to a fixture dir: the media files
    of each eligible run-state entry are in the trash dir under
    `<repo-name>-<entry>-<timestamp>/` at their paths relative to the entry;
    `summary.md`, `notes.txt` and `result.json` are still in place and
    byte-identical; the eligible worktree is gone from `git worktree list`;
    every `keep` entry is byte-identical.
20. `--apply` where the eligible worktree gains an untracked file between
    scan and act (inject via `PRUNE_TEST_BEFORE_ACT`): skipped
    `changed-since-report`, exit 0; a worktree whose `git worktree remove`
    fails: exit 42. Every `git` argv is recorded through a `PATH` shim; no
    `worktree remove` call carries an option.
21. `--apply` with no trash dir: run-state entries `no-trash`, nothing moved.
    `--apply --paths-from` a `--write-approval` file trimmed to one of two
    eligible entries: only that one's media moves; the other prints
    `not-approved` and is byte-identical. Add a new 2 MB media file to the
    approved entry before `--apply` (once with a fresh mtime, so it now
    fails `recent`; once back-dated to 21 days, so it is still eligible but
    its fingerprint's media bytes and count differ): both times it prints
    `changed-since-report` and nothing in it moves. Swap an eligible
    entry's subdirectory for a symlink to a directory outside `.mstack/`
    through `PRUNE_TEST_BEFORE_ACT`: the move is skipped
    `changed-since-report` and the outside directory is byte-identical.
22. `--json` lines parse with `jq -c .` and carry all eight keys.
23. `--large-mb 1` with a 2 MB `keep` entry and a 2 MB `prune` entry: each
    gets a `large` line after its entry line, both actions are unchanged,
    the footer is unchanged, and `--large-mb 0` prints no `large` line.

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|--------|---------|-----|------|--------|----------|
| Eng Review | `/plan-eng-review` | Architecture & tests (required) | 1 (2026-12-12, post-amendment) | CLEAR (PLAN) | 1 issue (test gap, folded), 0 critical gaps; Codex re-passes of rounds 7-9 found 9 more, all folded (rounds 9-10) |
| Codex Review | `codex exec` premise audit | Independent 2nd opinion | 1 | folded | 5 findings, 5 folded (amendment round 7) |

- **CODEX:** repo-local skill roots added to the in-use probe; `--untracked-files=all` on both status calls; liveness fails closed on partial `lsof` output and non-stale tmux errors; act-time containment check against symlink swaps; manifest can outlive a goal on the anomaly path; fingerprint documented as a change detector, not identity.
- **CROSS-MODEL:** no overlap; Claude's one finding (over-budget entries under `--apply` were untested, so a re-check that applied rule (5) would silently reject every budget selection) is independent of Codex's five.
- **VERDICT:** ENG CLEARED — ready to implement.

NO UNRESOLVED DECISIONS

## Implementation Notes

Report-only runs on the Studio (`ms-128g-bln`), 2026-12-12, against the
amended (text/media + budget) implementation, with `TMUX_TMPDIR` pointed at an
empty scratch directory so no live tmux server was queried (lsof ran
normally). No `--apply` was run against any real repo.

`prune.sh --repo /Users/matthew/dev/voice-studio` (exit 0, 32 s):

```
total	prune	run-state	22	8058548224
total	prune	worktree	2	154288128
total	keep	run-state	17	835764224
total	keep	worktree	14	7936151552
text	kept	50461	464617472
budget	5368709120	9398157312	1339609088	under
```

Prune reasons: 22 eligible (run state), 2 eligible (worktrees). Keep
reasons: 8 no-plan-id, 7 text-only, 1 not-integrated, 1 keep-plans (run
state); 7 dirty, 3 `ignored-content:.mstack/`, 2 `ignored-content:static/`,
2 not-integrated (worktrees).

`prune.sh --repo /Users/matthew/dev/expense-sharing-app` (exit 0, 5 s):

```
total	prune	run-state	42	2259824640
total	prune	worktree	0	0
total	keep	run-state	16	14015520768
total	keep	worktree	0	0
text	kept	2927	53862400
budget	5368709120	16341192704	14081368064	over
```

Prune reasons: 42 eligible. Keep reasons: 5 no-plan-id, 4 keep-plans,
3 plan-not-done, 2 text-only, 2 not-integrated. The budget stays `over`
because no entry failed only `recent`; the biggest kept entries are
`evidence/native-glass-run-20261027` (4.9 GB, no-plan-id),
`evidence/plan-036` (2.6 GB, keep-plans), `evidence/plan-24` and
`completed-worktree-state/024-foreground-20261025` (2.5 and 2.1 GB,
plan-not-done in the committed plan file).

Implementation choices worth knowing:

- Per-file sizes for the text/media split come from one Perl `lstat` walk
  using `du -k`'s arithmetic (512-byte blocks rounded up to KiB, a hard-linked
  inode counted once), not from parsing `du -ak` output: BSD `du` has no NUL
  output, and the measured evidence holds names that are not line-safe. Entry
  sizes and `TOTAL` still come from `du -sk`. The same walk yields the newest
  file time for rule (5), so a tree is not walked a second time by `find`.
- A tmux socket whose `info` fails with "No such file or directory" (the
  socket vanished between listing and probing) is treated as stale, like the
  no-server and connection-refused messages.
- `git status --ignored` is read with `-z`, and a failed `git status` keeps
  the worktree as `dirty` (fail closed).
- On `--apply`, a changed git ref reloads the committed plan index, and the
  completion tags are re-read for every re-check.
- Adversarial review hardening (both real-repo reports re-run afterwards,
  identical output): an ignored path inside any `.mstack/` segment is never
  regenerable, even under a regenerable name (`.mstack/.../test-results/`);
  an ignored `dir/` entry is never regenerable, because with
  `--untracked-files=all` Git lists the files of an ignored directory one by
  one, so a `dir/` entry is a nested repository Git did not descend into;
  `git ls-files -v` tags of assume-unchanged (lowercase) or skip-worktree
  (`S`) files mark the worktree `dirty`, since status hides those edits and
  `worktree remove` would discard them. A failed move reports its trash
  folder (`mv-failed:<dest>`).
- Design deviation: worktree recency guard, added per Matthew 2026-12-13
  (picker: "Add 14-day guard"). After the `in-use` check, a worktree
  created or changed within `--days` (default 14) is `keep recent`; if its
  times cannot be read it is `keep recency-unknown` (fail closed). "Changed"
  is the newest mtime of the worktree directory and of `HEAD`, `index` and
  `logs/HEAD` in its private git dir (`.git/worktrees/<name>/`): creation,
  checkout, commit, reset and index refresh all move one of them. File
  contents are not walked (a tracked edit is already `dirty`; walking
  `node_modules` would be slow), and the scan's own git calls write none of
  these (`--no-optional-locks`). `--apply` recomputes the cutoff and
  re-checks, so a worktree touched between report and apply is skipped
  `changed-since-report` (smoke case 24). This closes the adversarial
  review's high finding that an agent working in a worktree only by
  absolute path (no cwd, no tmux pane there) was not seen as in use. Re-run
  report-only on both repos with the guard: output identical to the
  footers above (the two eligible voice-studio worktrees were last changed
  2026-10-20).

### Completion summary

prune.sh reports finished run state and integrated worktrees; with
`--apply` it moves only media files to the Trash and removes worktrees with
a plain `git worktree remove`. lib.sh gains exit codes 41 and 42, and
prune-smoke.sh (24 cases, bash 5 and /bin/bash 3.2) is registered in
repo-smoke.sh. Per Matthew (picker, 2026-12-13), a clean, integrated
worktree changed within `--days` is kept as `recent` (or `recency-unknown`),
closing the adversarial high finding about agents using a worktree only by
absolute path. Matthew's picker answers of 2026-12-12 confirmed the Design
as written: the budget may propose media younger than `--days` from older
done plans, text is summary.md plus md/txt/json/log under 1 MB, and the
regenerable-ignored list stands.

**Files changed:**

- `skills/mstack-run/scripts/lib.sh` (modified)
- `skills/mstack-run/scripts/repo-smoke.sh` (modified)
- `docs/plans/102-prune-sh-reports-and-removes-finished-mstack-run-state.md` (modified)
- `skills/mstack-run/scripts/prune.sh` (created)
- `skills/mstack-run/scripts/prune-smoke.sh` (created)

**Commit:** `50ad3d9` — `feat(mstack-run): add prune.sh to report and remove finished run state`
