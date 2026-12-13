---
id: 106
title: stream the pre-commit WSL snapshot instead of reading /mnt/c
status: blocked
blocked-by: []
priority:
goal: stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
---

## Plain-English Summary

On the Windows laptop, commits that touch a script cannot get through the
pre-commit hook: its smoke-suite run hits the 300 s deadline before the
suites finish. Most of that time goes on copying the repository into Linux,
not on the tests. The hook makes the copy by having Linux read the checkout
file by file across the Windows drive bridge, which is very slow on this
machine and failed outright once. The outcome: the hook builds the same
copy by streaming it from the Windows side in one pipe, so commits pass the
hook within its existing deadline and test the same content as today.

**What changes in the code:** The pre-commit hook's Windows branch stops
cloning the checkout through `/mnt/c` and stops copying the working files
through it. Git Bash packs the history (a `git bundle`), the index entries
and the working files into one stream on the Windows side, and a single
WSL process unpacks that stream into a scratch snapshot on the Linux
filesystem and runs the smoke suites there, as today. The pack and unpack
steps move into a small script that can be tested on Linux by piping one
into the other.

## Requirements

Whoever commits to mstack from Git Bash on this laptop (Matthew, and every
`/mstack-run` worker that commits here) is blocked: on 2026-12-13 a commit
staging `bin/mstack-update-check` and `skills/mstack-run/scripts/wrapup-scan.sh`
failed the hook twice, once killed by the caller's 200 s limit and once at
the hook's own 300 s deadline, whose captured output ended in
`fetch-pack: unexpected disconnect while reading sideband packet`. Measured
by hand the same day on this laptop (one run each, machine under normal
load):

| Step | Current hook method | Piped from Git Bash |
|---|---|---|
| `wsl.exe -e true` start-up | 13.8 s | 13.8 s (paid once instead of twice) |
| History | 69 s (`git clone --no-checkout --no-hardlinks` of `/mnt/c/...`, 6.1 MB `.git`) | 3.7 s (`git bundle create - HEAD` piped to WSL, then `git clone` of the bundle) |
| Working files (276) | not timed (`tar` reading `/mnt/c`) | 10.8 s (Git's `/usr/bin/tar` piped to WSL `tar -x`) |

The hook also runs `wsl.exe wslpath -a` as a separate launch before the
snapshot, which costs another WSL start-up. Plan 105 measured the suites
themselves at 84 s run directly. Plan 105 explicitly leaves this hook path
out of scope ("fixing it is a separate plan"); this is that plan. It does
not depend on plan 105 and touches none of its files.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] On Windows (`MINGW*|MSYS*|CYGWIN*`), the hook launches `wsl.exe`
      exactly once per smoke run (no separate `wslpath` launch), and no
      command inside WSL reads the checkout through `/mnt/c`: neither
      `git clone`, `git -C "$root"`, `tar` nor `cd "$root"` take a `/mnt/`
      path. The snapshot data reaches WSL only on that process's stdin.
- [ ] The snapshot the suites run in is equivalent to today's: the same
      `HEAD` commit; `git ls-files -s` output byte-identical to the source
      checkout's index (staged-but-uncommitted entries and modes included,
      which `script-mode-smoke` reads); and the same set of working files
      with the same content and executable bits, selected exactly as today
      (`git ls-files -z --deduplicate -co --exclude-standard`, keeping only
      paths that exist, never recursing through a path that became a
      directory, symlinks preserved as symlinks).
- [ ] The pack and unpack steps live in a new script,
      `skills/mstack-run/scripts/smoke-snapshot.sh` (`100755` in git), with
      two modes: `pack` (run in the source checkout, writes the stream to
      stdout) and `unpack DIR` (reads the stream from stdin, creates the
      snapshot in `DIR`). The hook's Windows branch uses both; the Unix
      branch is unchanged (it still runs `repo-smoke.sh` in place).
- [ ] A new `smoke-snapshot-smoke.sh`, added to the `suites` list in
      `repo-smoke.sh`, builds a fixture repo and runs
      `smoke-snapshot.sh pack | smoke-snapshot.sh unpack DIR` on Linux
      (no WSL needed), then asserts the equivalence above for: a modified
      tracked file, an untracked non-ignored file, an ignored file (absent
      from the snapshot), a staged mode change to `100755` with the working
      file unchanged, a staged new file, a file deleted from the working
      tree but still in the index (absent from the snapshot's working tree,
      present in its index), a path with spaces, and a symlink.
- [ ] A repository with no commits yet (the first commit) is handled: `pack`
      must not fail on a missing `HEAD`; the snapshot then has the index
      entries and working files and no history, and the suites run as they
      would on a fresh clone of an empty repo. Covered by a case in the
      smoke suite.
- [ ] Failure stays loud and fail-closed: if `pack` fails, if the stream is
      truncated or `unpack` fails, the hook exits non-zero with a message
      naming the failed step, and it never reports the suites as passed.
      A truncated-stream case is covered in the smoke suite.
- [ ] The 300 s limit (`MSTACK_WSL_SMOKE_LIMIT`) and its exit-code handling
      (124/137 report "exceeded"), the scratch-dir cleanup trap, the
      `TMPDIR`/`MSTACK_SKILL_DIR` exports, the `git rev-parse
      --local-env-vars` unsetting, `core.hooksPath=/dev/null` for the
      snapshot, and the `MSTACK_SKIP_SMOKE` bypass all behave as today.
- [ ] Measured on this laptop after the change: the hook's wall time inside
      a real `git commit` staging a `skills/**/*.sh` file, with the phase
      split (WSL start-up, unpack, suites), recorded in Implementation
      Notes and in the Windows note in
      `docs/rules/development-commands-detail.md`.

## Design

**One process, one stream.** Every WSL start-up costs about 14 s here and
every file opened through `/mnt/c` pays the drive bridge's per-file cost,
while one sequential pipe into WSL is cheap. So all of the snapshot's
inputs are produced in Git Bash and sent through the stdin of the single
`wsl.exe` that also runs the suites. The checkout path is no longer needed
inside WSL, which removes the `wslpath` launch.

**Stream format.** A single tar stream built with Git for Windows' GNU tar
(`/usr/bin/tar` inside Git Bash; not `C:\Windows\System32\tar.exe`, which
`tar` resolves to in some shells and which rejected the stream in testing).
It carries the working files at their repo-relative paths plus a reserved
top-level directory, for example `.mstack-snapshot/`, holding `head.bundle`
(from `git bundle create`, omitted when there is no `HEAD`) and
`index-info` (from `git ls-files -s -z`). The worker picks how to put the
extra members into one archive (for example a scratch directory on the
Windows side plus a second `-C` operand), with two constraints: the reserved
name must not collide with a tracked path (refuse with a clear message if
it does), and no extra process launches per file. Git for Windows' `tar`
handles symlinks per Git's `core.symlinks` setting; the smoke case pins the
behavior on Linux, and the worker notes what it observed on Windows.

**Unpack.** In WSL: create the snapshot under `mktemp -d /tmp/...` as
today, extract the stream into it, `git init`, fetch `HEAD` from the bundle
when present and point `HEAD` at it, load `index-info` with
`git update-index -z --index-info` as today, then remove the reserved
directory before the suites run so it is not an untracked file in the
snapshot. History beyond `HEAD` (other branches, tags) is not carried; the
worker confirms first that no suite reads refs other than `HEAD` (grep the
suites for `rev-parse`, `branch`, `for-each-ref`, `origin`) and records the
result in Implementation Notes. If one does, stop and report rather than
widening the bundle silently.

**Where the deadline applies.** Today the 300 s `timeout` wraps clone,
copy and suites inside WSL. Keep it wrapping unpack plus suites. The pack
step runs in Git Bash before WSL starts; it is not under the limit, so it
must not be able to hang on input (no reads from the terminal or stdin).

**Files expected to change:**

- `.githooks/pre-commit`: the Windows branch of `_mstack_repo_smoke` pipes
  `smoke-snapshot.sh pack` into one `wsl.exe` that runs
  `smoke-snapshot.sh unpack` and `repo-smoke.sh`; the `wslpath` call goes.
- `skills/mstack-run/scripts/smoke-snapshot.sh` (new, `100755`).
- `skills/mstack-run/scripts/smoke-snapshot-smoke.sh` (new, `100755`).
- `skills/mstack-run/scripts/repo-smoke.sh`: add the new suite to `suites`.
- `docs/rules/development-commands-detail.md`: measured hook phases.
- `CHANGELOG.md`: one Fixed entry.

**Out of scope:**

- Raising `MSTACK_WSL_SMOKE_LIMIT` or changing which staged paths trigger
  the smoke run.
- Running the suites in Git Bash instead of WSL, or making the suites
  themselves faster (plan 105's area for `lib.sh`).
- The Unix branch of the hook.
- Any change to antivirus, Defender, EDR or WSL configuration
  (`.wslconfig`, mount options).
- The "the suites exercise the working tree, not the staged content"
  limitation the hook comment documents; keep it, and keep that comment.

## Tasks

1. Before changing anything, time on this laptop: `wsl.exe -e true`; the
   hook's current `git clone` and `tar` copy run by hand into a WSL `/tmp`
   scratch dir; and `repo-smoke.sh` in that snapshot. Record the figures
   in Implementation Notes. Delete the scratch dir.
2. Check which refs the suites read (see Design). Stop and report if any
   suite needs more than `HEAD`.
3. Write `smoke-snapshot.sh` with `pack` and `unpack DIR`, and
   `git add --chmod=+x` it.
4. Write `smoke-snapshot-smoke.sh` covering every case in the acceptance
   criteria, `git add --chmod=+x` it, and add it to `repo-smoke.sh`.
5. Rewrite the hook's Windows branch to use one `wsl.exe` fed by `pack`.
6. Commit the change through the hook (no `MSTACK_SKIP_SMOKE`, no
   `--no-verify`) under `time`, and record the wall time and phase split.
7. Update the Windows note in `docs/rules/development-commands-detail.md`
   and add the CHANGELOG entry.

## Verification

Checks:

- [cmd] `bash -n .githooks/pre-commit skills/mstack-run/scripts/smoke-snapshot.sh skills/mstack-run/scripts/smoke-snapshot-smoke.sh`
- [cmd] `shellcheck .githooks/pre-commit skills/mstack-run/scripts/smoke-snapshot.sh skills/mstack-run/scripts/smoke-snapshot-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/smoke-snapshot-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/hook-chain-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [assert] `git ls-files -s skills/mstack-run/scripts/smoke-snapshot.sh` contains `100755`
- [cmd] `! grep -nE 'wslpath|git clone' .githooks/pre-commit`
- [manual] On the Windows laptop: the implementation commit passes the hook
  without `MSTACK_SKIP_SMOKE` or `--no-verify`, with its wall time and phase
  split recorded in Implementation Notes. Not a gate: timings depend on the
  machine and its load.
