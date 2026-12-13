---
id: 106
title: stream the pre-commit WSL snapshot instead of reading /mnt/c
status: done
blocked-by: []
priority:
goal: stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-13
completed: 2026-12-13
reviewed: false
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

On the Windows laptop, commits that touch a script cannot get through the
pre-commit hook: its smoke-suite run hits the 300 s deadline before the
suites finish. The slowest step is not the tests but the hook's `git clone`
of the checkout into Linux, which reads the repository's object files one
by one across the Windows drive bridge (`/mnt/c`). It took 38 s and 69 s in
two measurements and failed outright once. The outcome: Git Bash packs the
objects the snapshot needs into one file and streams it into WSL, so the
clone step drops to a few seconds and commits pass the hook within its
existing deadline, testing the same content as today.

**What changes in the code:** In the hook's Windows branch, Git Bash builds
one Git pack (the history of `HEAD` plus every object the index names, so
staged content that is not committed yet travels too) into a temp file and
feeds it to the single `wsl.exe` process on stdin. That process creates an
empty repository, loads the pack, points `HEAD` at the commit, then copies
the index entries and working files over `/mnt/c` exactly as today (those
steps measured 0.19 s and 5.1 s) and runs the suites. The separate
`wslpath` launch moves inside that one WSL process.

## Requirements

Whoever commits to mstack from Git Bash on this laptop (Matthew, and every
`/mstack-run` worker that commits here) is blocked: on 2026-12-13 a commit
staging `bin/mstack-update-check` and `skills/mstack-run/scripts/wrapup-scan.sh`
failed the hook twice, once killed by the caller's 200 s limit and once at
the hook's own 300 s deadline, whose captured output ended in
`fetch-pack: unexpected disconnect while reading sideband packet`.

Measured on this laptop:

| Step | Today | Source |
|---|---|---|
| Warm `wsl.exe -e true` | 0.605 s | `docs/rules/development-commands-detail.md` (plan 105) |
| Cold `wsl.exe -e true` (VM boot) | 13.8 s | hand-timed 2026-12-13 |
| `git clone` of `/mnt/c/...` (6.1 MB `.git`, 978 loose objects) | 38.0 s; 69 s on a second run | plan 105 notes; hand-timed 2026-12-13 |
| Index copy (`ls-files -s` into `update-index`) over `/mnt/c` | 0.186 s | plan 105 notes |
| Working-file copy (`tar`) over `/mnt/c` | 5.064 s | plan 105 notes |
| Suites run directly in the snapshot | 89.2 s | plan 105 notes |
| Replacement: `git pack-objects --revs --stdout` of `HEAD` plus index objects, in Git Bash | 0.816 s, 2.2 MB | hand-timed 2026-12-13 |

A pack streamed from Git Bash replaces only the clone. Streaming the working
files through Git Bash's tar was also tried (10.8 s for 276 files) and is
slower than today's 5.1 s copy, so the working files keep today's path.

Behaviour of the replacement, tested 2026-12-13 in throwaway repos: a pack
of `HEAD` plus the index's blob ids, loaded with `git index-pack --stdin`
into a fresh repository, makes `git write-tree` and `git diff --cached`
succeed for a staged new file; a pack of `HEAD` alone (a bundle) does not
(`write-tree`: "invalid object"). A truncated pack is rejected
(`index-pack`: "fatal: early EOF", rc 128). A repository with no commits
packs without error (index objects only).

Plan 105 explicitly left this hook path out of scope ("fixing it is a
separate plan"); this is that plan. It touches none of plan 105's files.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] The change is made in the shipped hook,
      `skills/mstack-run/hooks/pre-commit`, and `.githooks/pre-commit` is a
      byte-identical `cp` of it (AGENTS.md: an edit made only in
      `.githooks/` is reverted by `review-gate.sh ensure-hook-installed`).
- [ ] On Windows (`MINGW*|MSYS*|CYGWIN*`), the hook launches `wsl.exe`
      exactly once per smoke run: the `wslpath` translation runs inside that
      process, not as a separate launch.
- [ ] Nothing inside WSL runs `git clone` or reads the checkout's object
      database (`.git/objects`) through `/mnt/c`. Objects reach WSL only as
      one pack on that process's stdin.
- [ ] The pack is built in Git Bash before `wsl.exe` starts, written to a
      private temp file (removed on every exit path), and its exit status is
      checked directly; WSL reads it with `< file`. If building the pack
      fails, the hook exits non-zero with a message naming the pack step and
      does not start WSL. (After `output="$(… | …)"`, `PIPESTATUS` holds one
      entry, so a pipe stage's status cannot be recovered; tested.)
- [ ] The pack holds the commits, trees and blobs reachable from `HEAD`
      (when `HEAD` exists) plus every blob the index names (modes `100644`,
      `100755`, `120000`; gitlink `160000` entries, which name commits in
      another repository, are skipped). The pack step clears Git's local
      environment variables the same way the WSL side does
      (`git rev-parse --local-env-vars`), so both read the same index.
- [ ] In WSL the snapshot is built as: `git init` in the `mktemp -d` scratch
      dir, `git index-pack --stdin` from the pack, `HEAD` pointed at the
      source commit (passed as an argument; skipped when there is none),
      then the index copy and working-file copy over `/mnt/c` unchanged from
      today, with `core.hooksPath=/dev/null` set in the snapshot. Before the
      suites run, `git write-tree` must succeed in the snapshot; if it does
      not (an object is missing), the hook fails naming the snapshot step.
- [ ] A truncated or corrupt pack fails the hook with a message naming the
      pack-load step, and the hook never reports the suites as passed.
- [ ] A repository with no commits yet (the first commit) still runs the
      suites: no `HEAD` is set, and the snapshot has the index entries and
      working files.
- [ ] The 300 s limit (`MSTACK_WSL_SMOKE_LIMIT`) still wraps everything that
      runs in WSL (pack load, copies, suites), with its exit-code handling
      (124/137 report "exceeded"); the scratch-dir cleanup trap, the
      `TMPDIR`/`MSTACK_SKILL_DIR` exports, `GIT_ALLOW_PROTOCOL=file`, the
      `MSTACK_SKIP_SMOKE` bypass and the Unix branch all behave as today.
- [ ] `bash skills/mstack-run/scripts/hook-env-smoke.sh` and
      `bash bin/mstack-hook-isolation-smoke`, run from Git Bash on this
      laptop, pass. Both copy the shipped hook into fixture repos and stage a
      `.sh` file, so they exercise the new Windows branch. Both fixtures
      commit on top of an existing commit, so the no-`HEAD` case is checked
      by hand (Task 4).
- [ ] Measured on this laptop after the change: the hook's total wall time
      inside a real `git commit` staging a `skills/**/*.sh` file, plus the
      pack-build, pack-load and suite times measured by hand with the same
      commands, recorded in Implementation Notes and in the Windows note in
      `docs/rules/development-commands-detail.md`. The hook itself prints no
      timings.

## Design

**Only the clone changes.** The clone is the one step that is slow (38 to
69 s) and that failed; the index copy (0.19 s) and the working-file copy
(5.1 s) over `/mnt/c` are cheap and stay byte-for-byte as they are, which
keeps the snapshot's working files, executable bits and index identical to
today's. The clone is slow because it opens each object file through the
drive bridge; one pack is one sequential read.

**Build the pack in Git Bash.** In the hook, before WSL starts and with
Git's local variables unset as the WSL side does:

```bash
{ git rev-parse -q --verify HEAD
  git ls-files -s | awk '$1 ~ /^(100644|100755|120000)$/ { print $2 }'
} | git pack-objects --revs --stdout -q >"$pack"
```

Check its status directly. `$pack` is a `mktemp` file removed by the hook
on every exit path. `--revs` takes `HEAD` as a revision (history, trees and
blobs) and the blob ids as individual objects; duplicates are packed once.
Record `HEAD`'s id (empty for a repo with no commits) for the WSL side.

**Load it in WSL.** The single `wsl.exe -e bash -lc '…' _ "$root" …` call
receives the Windows path, the commit id, the limit and the metadata flag
as arguments, and the pack on stdin. Inside, under the existing `timeout`:
translate the path with `wslpath -a`, `git init -q` the snapshot,
`git -C "$snap" index-pack --stdin` (it verifies the trailing checksum, so
a short read fails), `git update-ref HEAD "$commit"` when a commit was
given, `git config core.hooksPath /dev/null`, then the existing index copy
and `tar` working-file copy, then `git write-tree >/dev/null` as a
completeness check, then the suites. The pack arrives on the outer bash's
stdin; make sure it reaches `index-pack` (pass stdin through `timeout` and
the inner `bash -c`, or load the pack before entering the inner script,
inside the time limit either way) and that nothing earlier in the script
reads stdin.

**The code stays inline in the hook.** No new script: the WSL side keeps
running as the inline `bash -c` text it is today, so there is no question
of how WSL reaches a script file, and the two hook fixtures keep working
without copying anything new.

**Other refs are not carried.** Only `HEAD`'s history is in the pack. The
worker confirms first that no suite reads refs other than `HEAD` (grep the
suites for `rev-parse`, `branch`, `for-each-ref`, `origin`) and records the
result in Implementation Notes. If one does, stop and report rather than
widening the pack silently.

**Files expected to change:**

- `skills/mstack-run/hooks/pre-commit`: the Windows branch of
  `_mstack_repo_smoke` as above.
- `.githooks/pre-commit`: `cp` of the shipped hook.
- `docs/rules/development-commands-detail.md`: measured hook times.
- `CHANGELOG.md`: one Fixed entry.

**Out of scope:**

- Raising `MSTACK_WSL_SMOKE_LIMIT` or changing which staged paths trigger
  the smoke run.
- Streaming the working files or the index through Git Bash (measured
  slower, see Requirements).
- Running the suites in Git Bash instead of WSL, or making the suites
  themselves faster.
- The Unix branch of the hook.
- Any change to antivirus, Defender, EDR or WSL configuration
  (`.wslconfig`, mount options).
- The "the suites exercise the working tree, not the staged content"
  limitation the hook comment documents; keep it, and keep that comment.

## Tasks

1. Before changing anything, time on this laptop with WSL warm:
   `wsl.exe -e true`; the hook's current clone, index copy and working-file
   copy run by hand into a WSL `/tmp` scratch dir; and the pack build in
   Git Bash. Record the figures in Implementation Notes and delete the
   scratch dir.
2. Check which refs the suites read (see Design). Stop and report if any
   suite needs more than `HEAD`.
3. Rewrite the Windows branch of `skills/mstack-run/hooks/pre-commit` as in
   the Design, then `cp` it to `.githooks/pre-commit`.
4. Run `hook-env-smoke.sh` and `bin/mstack-hook-isolation-smoke` from Git
   Bash. Then check by hand, in throwaway repos with the hook installed:
   a first commit (no `HEAD`) staging a `skills/**/*.sh` file runs the
   suites; a corrupt pack (for example a pack build forced to fail, or a
   truncated copy fed to the WSL side) fails the hook with the pack step
   named. Record what was run.
5. Commit the change through the hook (no `MSTACK_SKIP_SMOKE`, no
   `--no-verify`) under `time`, and record the wall time and the
   hand-measured phases.
6. Update the Windows note in `docs/rules/development-commands-detail.md`
   and add the CHANGELOG entry.

## Verification

Checks:

- [cmd] `bash -n skills/mstack-run/hooks/pre-commit`
- [cmd] `shellcheck skills/mstack-run/hooks/pre-commit`
- [cmd] `cmp skills/mstack-run/hooks/pre-commit .githooks/pre-commit`
- [cmd] `bash skills/mstack-run/scripts/hook-env-smoke.sh`
- [cmd] `bash bin/mstack-hook-isolation-smoke`
- [cmd] `bash skills/mstack-run/scripts/hook-chain-smoke.sh`
- [cmd] `! grep -nE 'git clone' skills/mstack-run/hooks/pre-commit`
- [cmd] `grep -q 'pack-objects' skills/mstack-run/hooks/pre-commit`
- [manual] On the Windows laptop: the implementation commit passes the hook
  without `MSTACK_SKIP_SMOKE` or `--no-verify`, with its wall time and the
  hand-measured phases recorded in Implementation Notes. Not a gate:
  timings depend on the machine and its load.
- [manual] A first commit with no `HEAD` runs the suites, and a corrupt or
  failed pack fails the hook with the step named (Task 4).

## Eng Review (2026-12-13)

### Decision ledger

| ID | Finding | Answer | Accepted scope |
|---|---|---|---|
| D1 | P1: a HEAD bundle leaves staged blobs out; `write-tree` fails "invalid object" [measured] | A: send the staged objects too | Carried into D5: index blob ids go into the one pack; `write-tree` check in the hook |
| D2 | P1: GNU tar exits 0 on a truncated stream [measured] | A: end marker plus `pack` status | Superseded by D5: no tar stream; `index-pack` checksum rejects truncation [measured]; pack status checked directly |
| D3 | P2: "same executable bits as today" unachievable through Git Bash tar | A: bits from the index | Superseded by D5: working files keep today's `/mnt/c` copy, so bits are unchanged |
| D4 | P2: the new suite would run under bsdtar on macOS | B: GNU tar only, SKIP elsewhere | Superseded by D5: no new script or suite |
| D5 | Outside voice, High: working-file streaming measured 10.8 s against today's 5.1 s copy; only the clone is slow | A: replace only the clone with one pack | This plan as written above |

Corrections applied without a decision (factual or required by repo rules):
edit the shipped hook and `cp` it (AGENTS.md hook rule; outside voice,
High); build the pack into a file and check its status, because
`PIPESTATUS` after `$(…)` has one entry [measured] (outside voice, Medium);
the pack step reads the same index as the WSL side (outside voice, Low);
the WSL start-up cost is 0.6 s warm, 13.8 s only on a cold VM boot; phases
are measured by hand, the hook prints no timings (outside voice, Low); both
hook fixtures must pass from Git Bash (outside voice, Medium).

Approval readiness: PASS (D1-D5 answered by Matthew in this review; D2-D4
recorded as superseded by D5).

### What already exists

- The hook's Windows branch (`_mstack_repo_smoke`): scratch dir, trap,
  timeout, env-var clearing, index copy and working-file copy are all
  reused unchanged; only the clone line is replaced.
- `hook-env-smoke.sh` and `bin/mstack-hook-isolation-smoke` already drive
  the shipped hook in fixture repos, which exercises the Windows branch
  when run from Git Bash. No new test file is needed.
- Plan 105's measurements in `docs/rules/development-commands-detail.md`
  supply the per-phase baseline.

### NOT in scope (considered and dropped)

- A tar stream of working files and index metadata through Git Bash (the
  original version of this plan): slower than today's copy and needed an
  end marker, GNU tar on Windows, a reserved directory and an
  executable-bit fix.
- A separate `smoke-snapshot.sh` with its own suite: the remaining logic is
  a few lines of inline hook code, and a script file would need its own way
  into WSL and into both hook fixtures.

### Flow

```
Git Bash (hook)                          WSL (one wsl.exe, under timeout 300 s)
---------------                          ---------------------------------------
unset local git vars                     wslpath -a <root>       (no extra launch)
pack-objects --revs: HEAD + index blobs  git init <snap>
  -> $pack (temp file); check status  ==stdin==> index-pack --stdin (checksum)
commit=$(rev-parse -q --verify HEAD)     update-ref HEAD $commit (if any)
                                         ls-files -s | update-index  (via /mnt/c, 0.19 s)
                                         tar copy of working files   (via /mnt/c, 5.1 s)
                                         write-tree (completeness check)
                                         repo-smoke.sh
rm $pack; map 124/137 to "exceeded"
```

### Failure modes

| Path | Failure | Handling | Visible? |
|---|---|---|---|
| Pack build | `pack-objects` fails (missing object, disk full) | status checked before WSL starts; hook fails naming the step | yes |
| Pack transfer | stdin cut short or corrupted | `index-pack` checksum fails (tested) inside the timeout; hook fails | yes |
| Pack contents | an object the index names is missing (filter bug) | `write-tree` check fails before the suites | yes |
| Stdin plumbing | pack never reaches `index-pack` (consumed or not passed through `timeout`/`bash -c`) | `index-pack` fails on empty input; `hook-env-smoke` from Git Bash catches it | yes |
| Index mismatch | pack built from a different index than the WSL side reads | both clear Git's local variables; the `write-tree` check catches a mismatch | yes |
| Temp file | pack file left behind | removed on every exit path (trap) | n/a |

No critical gaps: every new path has a check that fails loudly.

### Test plan

- Critical path: a commit from Git Bash staging a `skills/**/*.sh` file
  passes the hook within 300 s with no bypass. Value: protects the only
  commit path on this laptop; fails when the clone replacement regresses;
  covered by Task 5 (manual) and both hook fixtures.
- Edge cases: a first commit with no `HEAD` (Task 4, manual); a staged
  new file (the `write-tree` check runs on every hook run); a failed or
  truncated pack (Task 4, manual).
- Tests to retire: none.
- Windows-only coverage limit: on Linux and macOS the hook takes the Unix
  branch, so the new code is exercised only when the fixtures run from Git
  Bash.

### Parallelization

Sequential implementation, no parallelization opportunity.

### Implementation Tasks

- [ ] **T1 (P1, human: ~2h / CC: ~20min)** hook: replace the WSL clone with a streamed pack (Tasks 1-5). Surfaced by D1, D5. Files: `skills/mstack-run/hooks/pre-commit`, `.githooks/pre-commit`. Verify: the Verification checks above.
- [ ] **T2 (P2, human: ~20min / CC: ~5min)** docs: record measured hook times and a CHANGELOG entry (Task 6). Files: `docs/rules/development-commands-detail.md`, `CHANGELOG.md`.

### Completion summary

- Step 0, scope challenge: scope reduced per recommendation (D5)
- Reality rows: `gstack-plan-reality` ran only through `bun` directly (its `env -S` shebang fails in Git Bash); numbers re-derived and tagged in Requirements; 0 unverified premises
- Architecture: 2 issues (D1, D5); Code quality: 1 (D3); Tests: 2 gaps (D2, D4); Performance: 0 beyond D5
- NOT in scope and What already exists: written
- TODOS.md: no items (repo has no TODOS.md; nothing deferred)
- Failure modes: 0 critical gaps
- Unresolved decisions: 0
- Outside voice: native Claude reviewer (Codex not installed); finished after 8m50s, past the 5-minute limit, so recorded as unavailable coverage; its findings were verified and resolved through D5 and the corrections
- Lake score: 5/5

## GSTACK REVIEW REPORT

| Review | Trigger | Why | Runs | Status | Findings |
|--------|---------|-----|------|--------|----------|
| CEO Review | `/plan-ceo-review` | Scope & strategy | 0 | — | — |
| Outside Review | native Claude reviewer (Codex not installed) | Independent 2nd opinion | 1 | unavailable (past 5-minute limit) | 3 High, 4 Medium, 2 Low; all resolved |
| Eng Review | `/plan-eng-review` | Architecture & tests (required) | 1 | issues_open (all resolved) | 5 issues, 0 critical gaps |
| Design Review | `/plan-design-review` | UI/UX gaps | 0 | — | — |
| DX Review | `/plan-devex-review` | Developer experience gaps | 0 | — | — |

- **OUTSIDE COVERAGE:** codex not installed; native fallback finished late, so no outside credit.
- **VERDICT:** ENG reviewed, all findings resolved in the plan; ready to implement.

NO UNRESOLVED DECISIONS

## Implementation Notes

- Git Bash baseline: WSL startup was 14.345 s cold and 0.402 s warm;
  clone 30.614 s, index copy 0.065 s, working-tree copy 5.306 s, and a
  standalone pack build 1.774 s. The WSL scratch directory was removed.
- The suite registry has no snapshot ref dependency beyond `HEAD`. Branch
  and `origin` references in smoke scripts target their own fixtures.
- Direct pre-commit invocation with a staged shell change in a temporary
  index passed all suites in 270.151 s; no implementation commit was made.
  In a separate instrumented run, pack build took 5.042 s, pack load 0.803 s,
  and the suites 132.537 s. Neither run used a bypass.
- A throwaway repository with unborn `HEAD` reached its suite and found the
  staged script. Replacing the pack input with empty stdin in a throwaway
  copy produced `fatal: early EOF` and `WSL smoke pack load failed` without
  running the suite.
- The Windows detached-worktree fixture exposed a Windows-absolute `.git`
  pointer that Linux Git cannot resolve. The hook passes the translated Git
  directory explicitly for the same index and working-file enumeration.
  The environment fixture makes its child repository inside the snapshot
  instead of expecting a Git Bash-only environment variable to cross into WSL.

The Windows hook now streams one checked Git pack into WSL instead of cloning
across `/mnt/c`. The index and working-file copy still use the mounted
checkout, with explicit Git-directory translation for Windows linked
worktrees. The unborn-HEAD fixture ran its suite, and truncated input failed
at pack load without running the suite. Code review (independent reviewer):
one Medium finding fixed (`hook-env-smoke.sh` now requires the fixture
suite's success line in the hook output), one Low message fix applied.

**Files changed:**

- `skills/mstack-run/hooks/pre-commit` (modified)
- `.githooks/pre-commit` (modified)
- `skills/mstack-run/scripts/hook-env-smoke.sh` (modified)
- `CHANGELOG.md` (modified)
- `docs/rules/development-commands-detail.md` (modified)
- `docs/plans/106-stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c.md` (modified)

**Implementation commit through the hook (Task 5):** a real `git commit` from
Git Bash on this laptop, staging the shipped hook and `hook-env-smoke.sh`,
ran all 22 suites through the hook and finished in 60.6 s wall time, with no
bypass (before this change the same kind of commit hit the 300 s limit).

**Commit:** 8e8b08e perf(mstack-run): stream the pre-commit WSL snapshot as one Git pack
