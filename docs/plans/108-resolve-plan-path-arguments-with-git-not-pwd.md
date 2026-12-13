---
id: 108
title: resolve plan path arguments with git, not pwd
status: done
blocked-by: []
priority:
goal: resolve-plan-path-arguments-with-git-not-pwd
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

Several mstack scripts accept a plan as a number or as a file path. For a
path, they work out the plan's location inside the repository by taking the
directory's full path from the shell and cutting off the repository root at
the front. This works only when the shell writes both paths the same way.
Under omp's built-in `bash` on Windows it does not: inside a subshell, and
with `pwd -P`, it writes `C:\Users\matthew.aberham\.claude\skills\mstack`
with every separator a backslash. The root and the plan's directory both
come out that way, and the code cuts off "root plus `/`", which never
matches the `\` that follows the root, so nothing is cut off.
`review-gate.sh` then joins the root to the already full path, and `record`,
`assert-committed` and `assert-work-committed` stop with "plan file not
found". `mstack-run` Step 7a calls `assert-no-downgrade` and
`assert-work-committed` with the plan's path, so an omp session cannot
complete a plan by the documented steps, and `/mstack-status` lists every
approved plan as uncommitted. The outcome: a plan path works the
same in every shell, because git reports where the file is in the repository.

**What changes in the code:** one shared helper in `lib.sh` asks git for the
plan's repository-relative path. The five copies of the old logic
(`review-gate.sh` and four lint scripts) are replaced by it, and commands that
need a plan inside the repository say so when given one outside it.

## Requirements

Who hits it: anyone running mstack skills from omp on this Windows laptop
(Matthew, and every `/mstack-run` and `/mstack-plan-doctor` run inside an omp
session). Measured 2026-12-13 from the mstack checkout, with a committed,
reviewed plan (`docs/plans/104-…md`):

| Shell | `assert-committed <path>` | `record <path> eng approved` | same with the plan id |
|---|---|---|---|
| omp built-in `bash` | rc 1, "plan file not found: C:\…\mstack/C:\…\mstack\docs\plans/104-…md" | rc 1, same | rc 0 |
| Git Bash (`/c/Program Files/Git/bin/bash.exe`) | rc 0 | not run | rc 0 |

In Git Bash, `pwd` and `pwd -P` both give `/c/Users/matthew.aberham/...`
[measured]. In omp's shell, `pwd` after `cd C:/…` gives `C:/Users/...`
with forward slashes, while `(cd X && pwd)` in a subshell and `pwd -P` give
all backslashes [measured by the outside reviewer]. `repo_root`
(lib.sh:272) builds the root with `(cd … && pwd)`, so the root is
`C:\…\mstack`; `_plan_relpath` (review-gate.sh:93-99) builds the plan path
with `pwd -P`, so it is `C:\…\mstack\docs\plans/104-…md`; the strip
`${abs#"$root"/}` needs a `/` after the root and finds `\`. The same class
fails anywhere the two spellings differ: the four lint copies strip a `pwd`
path by a root that `repo_root` built from git's physical toplevel, so a
plan reached through a directory link (macOS `/tmp`, a junction) misses too
[measured: `fixture-lint.sh` through a link prints the absolute path today].

The same failure reaches two read-only reports. `status.sh dashboard`
(status.sh:100) and `mstack-backlog` (SKILL.md:131) run
`review-gate.sh assert-committed` with the plan's absolute path, so in omp
today they report every approved plan as uncommitted. Both are fixed by
this plan without changing them.

Acceptance criteria:

- [ ] `lib.sh` defines `plan_relpath <arg>`. For an existing file inside the
      current repository it prints the path relative to the repository root
      (the form `plan_file_for_id` prints), whatever spelling the argument, the cwd and
      the shell use for that location. For an existing file in no
      repository, or in a different one, it prints an absolute path and
      returns 0. For a non-file argument it falls through to the existing
      `resolve_plan_ref` and `plan_file_for_id` lookup, unchanged.
- [ ] `review-gate.sh`'s `_plan_relpath` and the copies `_plan_relpath_vl`
      (`verify-lint.sh:459`), `_plan_relpath_pl` (`premise-lint.sh:477`),
      `_plan_relpath_fl` (`fixture-lint.sh:304`) and `_plan_relpath_ar`
      (`amendment-repass.sh:162`) are deleted; every caller uses
      `plan_relpath`.
- [ ] `record`, `assert-committed`, `assert-work-committed`,
      `assert-no-downgrade` and `backfill` (`review-gate.sh:300-731`) accept
      a plan path in any spelling that `plan_relpath` maps to the repository.
      Given a plan outside the repository they exit nonzero with
      "plan is not in this repository: <path>" instead of "plan file not
      found: <root>/<path>".
- [ ] `required`, `cleared`, `assert-completable` (through `_read_target`)
      and `plan-authored` keep reading plans outside the repository; the
      existing cases at `review-gate-smoke.sh:63-76` still pass.
- [ ] The four lints print the repository-relative path in their header line
      for a plan path inside the repository, as they do today in Git Bash.
- [ ] No script strips a plan path by a shell-built root: none of the five
      scripts contains `abs#"$root"/`, and each lint calls `plan_relpath`.
- [ ] A smoke case that makes the shell write paths with backslashes (an
      exported `pwd` override; see Tests) fails against the pre-change
      `review-gate.sh` and passes after. The worker records the failing run
      in Implementation Notes.
- [ ] A path command launches git at most twice, as today: `repo_root`
      caches git's raw toplevel, the entry shell fills the cache once, and
      `plan_relpath` compares against the cached value.
- [ ] From omp's built-in `bash` in this checkout,
      `bash skills/mstack-run/scripts/review-gate.sh assert-committed
      docs/plans/archive/106-stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c.md`
      exits 0.
- [ ] `CHANGELOG.md` records the fix under Unreleased, Fixed.

## Design

**Ask git, not the shell.** `git -C <dir> rev-parse --show-toplevel
--show-prefix` prints the directory's repository root and its path inside
that repository in git's own form, which does not depend on how the shell or
the argument spells the location. One launch gives both lines. Comparing
that toplevel with the toplevel of the cwd (`git rev-parse --show-toplevel`,
the same form) decides inside or outside; both come from git, so the
comparison is like for like. Git resolves directory links for both and
normalizes drive-letter case, so a plan reached through a link or a
differently cased path maps to the same repository [measured: all four
linked/physical combinations of cwd and plan path, and a lower-cased path,
give the identical toplevel string].

The cwd's toplevel is the one `repo_root` already asks git for.
`repo_root` keeps its normalized `_MSTACK_REPO_ROOT` and also stores git's
raw answer in `_MSTACK_GIT_TOP` (empty outside a repository).
`review-gate.sh` and the four lint mains call `repo_root >/dev/null` once
in the entry shell, so the `$(…)` subshells that follow inherit both
values instead of launching git again.

```bash
# plan_relpath <arg>: repository-relative path of a plan file, an absolute
# path for a file outside the current repository, or the resolver's answer
# for an id/slug. Never strips one shell path by another.
plan_relpath() {
  local arg="$1" dir base out top prefix here out_ref id
  if [ -f "$arg" ]; then
    dir="$(dirname "$arg")"; base="$(basename "$arg")"
    repo_root >/dev/null || true      # no-op when the entry shell filled it
    here="$_MSTACK_GIT_TOP"
    if out="$(git -C "$dir" rev-parse --show-toplevel --show-prefix 2>/dev/null)"; then
      top="${out%%$'\n'*}"; prefix="${out#*$'\n'}"
      [ "$prefix" = "$out" ] && prefix=""   # repo root: git prints an empty line
      if [ -n "$here" ] && [ "$top" = "$here" ]; then
        printf '%s%s\n' "$prefix" "$base"; return 0
      fi
    fi
    printf '%s/%s\n' "$(cd "$dir" && pwd -P)" "$base"; return 0
  fi
  out_ref="$(resolve_plan_ref "$arg")" || return 1
  id="${out_ref%% *}"
  plan_file_for_id "$id"
}
```

The sketch is the contract, not the final text: the implementer checks the
empty-prefix case (a plan file at the repository root) against git's real
output and keeps the function under `set -u`. `pwd -P` remains only for the
outside-repository absolute path, which is opened, never stripped.

**Inside-only callers.** A shared guard in `review-gate.sh` replaces
`abs="$root/$rel"` in the five inside-only commands:

```bash
_inside_target() {   # <arg> -> repository-relative path, or die
  local rel
  rel="$(plan_relpath "$1")" || die "cannot resolve plan: $1"
  case "$rel" in /*|[A-Za-z]:[\\/]*) die "plan is not in this repository: $rel" ;; esac
  printf '%s\n' "$rel"
}
```

Each then sets `abs="$root/$rel"`. `_read_target` keeps its absolute-path
case and calls `plan_relpath`. `plan-authored` keeps its own handling
(`review-gate.sh:526-535`) and calls `plan_relpath`; its absolute test
matches only `/*`, so it takes `_read_target`'s pattern
(`/*|[A-Za-z]:[\\/]*`), or the `C:\…` path `pwd -P` gives in omp's shell
would be re-rooted.

**Cost.** Two git launches per path command, as today: today each one runs
`repo_root` twice (once in the command, once in `_plan_relpath`, both in
subshells, so the cache never fills); after, the entry shell fills the
cache with one launch and `plan_relpath` adds the plan-dir launch. A git
launch costs about 0.18 s in Git Bash and about 0.4 s in omp's shell, where
`git` runs through a wrapper [measured by the outside reviewer]. The
per-plan `review-gate.sh` calls from `status.sh` (lines 76 and 100) are
plan 107's to remove; this plan does not add to them.

**Why not normalize the spellings instead.** Converting `\` to `/` and
`C:` to `/c` would fix this shell and not the next one, and does nothing for
directory links. Git already answers the real question.

**Tests.** The omp shell is not available to the smoke suites, so the
regression cases make the cwd's spelling differ from the physical one in
ways every platform has:

- The regression case, in `review-gate-smoke.sh`: an exported `pwd`
  override that writes every path with backslashes, the way omp's shell
  does (`pwd() { builtin pwd "$@" | tr / '\\'; }; export -f pwd`; on
  MINGW/MSYS map through `cygpath -w` instead). Under it, `record`,
  `assert-committed`, `assert-work-committed` and `assert-no-downgrade`
  succeed for an inside-repository path, relative and absolute. Against
  today's script it fails with "plan file not found: \…/\…" [measured by
  the outside reviewer]; the worker shows that failure before the change.
  The directory-link cases below do not reproduce the bug for
  `review-gate.sh` (git and `pwd -P` both resolve the link today), so they
  guard the lint copies and the new helper, not this command.
- A fixture repository reached through a directory link: `ln -s` on
  Linux/macOS, a junction on MINGW/MSYS (the `install-paths-smoke.sh:40-53`
  pattern, which also checks `[ -L ]`). `cd` into the linked path, then
  pass a relative path, an absolute path through the link, and on MINGW the
  `cygpath -m` (`C:/...`) spelling.
- `plan-ref-smoke.sh` gets the `plan_relpath` cases: inside via each
  spelling prints the same relative path as `plan_file_for_id` for that
  id; a file in an unrelated temp
  directory prints an absolute path that `[ -f ]` accepts; a numeric id
  still resolves.
- `review-gate-smoke.sh` gets, in the linked fixture: `record`,
  `assert-committed`, `assert-work-committed` and `assert-no-downgrade`
  succeed with each path spelling; `record` with the outside plan from
  lines 65-67 exits nonzero and names "not in this repository" and leaves
  that file unchanged. `assert-work-committed` needs its baseline file, as
  in the existing case at lines 304-307: add `.mstack/` to
  `.git/info/exclude` and create an empty `.mstack/pre-dirty-<id>.txt`
  (`write_baseline` writes the plan file, not this).
- Each lint smoke (`verify-lint-smoke.sh`, `premise-lint-smoke.sh`,
  `fixture-lint-smoke.sh`, `amendment-repass-smoke.sh`) gets one case: a
  plan path through the link resolves and the header shows the relative
  path.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: `plan_relpath`; `repo_root` also
  caches git's raw toplevel in `_MSTACK_GIT_TOP`.
- `skills/mstack-run/scripts/review-gate.sh`: delete `_plan_relpath`, add
  `_inside_target`, update the seven callers.
- `skills/mstack-run/scripts/verify-lint.sh`, `premise-lint.sh`,
  `fixture-lint.sh`, `amendment-repass.sh`: delete the copy, call
  `plan_relpath`.
- `skills/mstack-run/scripts/plan-ref-smoke.sh`, `review-gate-smoke.sh` and
  the four lint smokes: the cases above.
- `CHANGELOG.md`: Unreleased, Fixed.

**Out of scope:**

- `repo_root`'s normalization of `_MSTACK_REPO_ROOT` (`lib.sh:272-279`;
  only the extra cached value is added) and the many
  `"${f#"$_MSTACK_REPO_ROOT"/}"` strips of paths that `find` produced from
  that same root (one spelling on both sides, so they hold).
- omp's `pwd` behaviour itself (reported to omp separately).
- Changing Step 7a to pass ids instead of paths.

## Tasks

1. Add `_MSTACK_GIT_TOP` to `repo_root`, and `plan_relpath` to `lib.sh`
   next to `plan_file_for_id`, with the comment from Design. Call
   `repo_root >/dev/null` once at the entry of `review-gate.sh` and the
   four lint mains.
2. Add `plan_relpath` cases to `plan-ref-smoke.sh`, including the directory
   link fixture and the outside file.
3. In `review-gate.sh`: delete `_plan_relpath`; add `_inside_target`; switch
   `record`, `assert-committed`, `assert-work-committed`,
   `assert-no-downgrade` and `backfill` to it; switch `_read_target` and
   `plan-authored` to `plan_relpath`.
4. Add the `pwd`-override case to `review-gate-smoke.sh` and run it against
   the unchanged script first (it must fail; record the output), then the
   linked-fixture and outside-plan cases.
5. Replace the four lint copies with `plan_relpath`; add one linked-path
   case to each lint smoke.
6. Run the suites in Verification from Git Bash, then the omp-shell check.
7. `CHANGELOG.md`: one line under Unreleased, Fixed.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/plan-ref-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/verify-lint-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/premise-lint-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/fixture-lint-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/amendment-repass-smoke.sh`
- [cmd] `test "$(grep -c -e '_plan_relpath' skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/verify-lint.sh skills/mstack-run/scripts/premise-lint.sh skills/mstack-run/scripts/fixture-lint.sh skills/mstack-run/scripts/amendment-repass.sh | awk -F: '{s+=$NF} END {print s}')" = 0`
- [cmd] `! grep -nE 'abs#"\$root"/' skills/mstack-run/scripts/review-gate.sh skills/mstack-run/scripts/verify-lint.sh skills/mstack-run/scripts/premise-lint.sh skills/mstack-run/scripts/fixture-lint.sh skills/mstack-run/scripts/amendment-repass.sh`
- [cmd] `grep -q 'plan_relpath' skills/mstack-run/scripts/verify-lint.sh && grep -q 'plan_relpath' skills/mstack-run/scripts/premise-lint.sh && grep -q 'plan_relpath' skills/mstack-run/scripts/fixture-lint.sh && grep -q 'plan_relpath' skills/mstack-run/scripts/amendment-repass.sh`
- [cmd] `bash skills/mstack-run/scripts/review-gate.sh assert-committed docs/plans/archive/106-stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c.md`
- [manual] From omp's built-in `bash` (the shell where it fails today),
  run the previous check, `assert-no-downgrade` on the same relative path,
  and `assert-committed` on `"$PWD/docs/plans/archive/106-…md"` (the
  absolute form Step 7a's `$NEXT` uses, and the call `status.sh:100`
  makes); all exit 0. `status.sh dashboard` itself is not run here: until
  plan 107 lands it does not finish in usable time on this laptop.

## Eng Review (2026-12-13)

### Decision ledger

No decisions needed: every finding had one clear fix, and none changed
scope beyond the bug.

Corrections applied (native outside reviewer, no `codex` on this machine;
the reviewer ran the proposed helper on temp copies in both shells, and
`assert-committed`, `assert-no-downgrade`, `assert-work-committed` and
`required` exited 0 for every spelling):

- The linked-fixture cases and the `[cmd] assert-committed` check both pass
  against today's code, so neither proved the fix; added the exported
  `pwd`-override case, which reproduces the failure on every platform, and
  required it to be shown failing first (High).
- Cost: git launches are about 0.18 s (Git Bash) and 0.4 s (omp), not
  0.1 s, and the sketch added a third launch; `repo_root` now caches git's
  raw toplevel and the entry shell fills it once, keeping two launches
  (Medium).
- `status.sh:100` and `mstack-backlog/SKILL.md:131` falsely report approved
  plans as uncommitted in omp; named in Requirements and the manual check
  (Medium).
- `write_baseline` does not write the `pre-dirty` baseline; the test now
  follows `review-gate-smoke.sh:304-307` (Medium).
- The `_plan_relpath` grep only proved a name was gone; added the
  strip-pattern grep and the lint `plan_relpath` grep, and extended the
  manual step to `assert-no-downgrade` and the absolute `$NEXT` form
  (Medium).
- The mechanism is the `/` after a backslash root, not mixed separators in
  `pwd`; restated. Line range is 300-731 (backfill's caller at 729) (Low).

Checked with no finding: a file outside any repository, inside another
repository or inside `.git` falls back to an absolute path; paths with
spaces; the external-fixture cases at `review-gate-smoke.sh:63-76`.

Approval readiness: PASS.

### What already exists

- `repo_root` (lib.sh:272) already asks git for the toplevel and caches it;
  the cache is extended, not duplicated.
- `install-paths-smoke.sh:40-53` already builds a junction or symlink
  fixture and checks `[ -L ]`.
- `_read_target` already accepts plans outside the repository; its absolute
  pattern `/*|[A-Za-z]:[\\/]*` is reused by `plan-authored` and
  `_inside_target`.

## Implementation Notes

A shared Git-based resolver in `lib.sh` now gives a plan's
repository-relative path in every shell and through directory links, keeps
absolute paths for plans outside the repository, and gives a clear error
when a review command needs a plan inside the repository. The old
`pwd`-stripping logic is gone from `review-gate.sh` and the four lint
scripts. Health gate PASS 7.0; 10/10 verification checks and three extra
omp-shell probes passed. The independent reviewer found one medium issue
(the four lint smokes ignored failures in the new linked-path case, because
the fixture runs its check in a subshell); it was fixed with `|| exit 1` at
each call site and shown to fail against the old implementation. The
pre-commit hook's WSL run then caught a mode-only diff in the linked-path
case of `review-gate-smoke.sh`: the case restored the fixture plan's content
but not its committed mode after `record` rewrote it. It now restores with
`git checkout`; the smoke passes in WSL (72 ok) and Git Bash (76 ok).

**Files changed:**

- `CHANGELOG.md` (modified)
- `skills/mstack-run/scripts/lib.sh` (modified)
- `skills/mstack-run/scripts/plan-ref-smoke.sh` (modified)
- `skills/mstack-run/scripts/review-gate.sh` (modified)
- `skills/mstack-run/scripts/review-gate-smoke.sh` (modified)
- `skills/mstack-run/scripts/verify-lint.sh` (modified)
- `skills/mstack-run/scripts/verify-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/premise-lint.sh` (modified)
- `skills/mstack-run/scripts/premise-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/fixture-lint.sh` (modified)
- `skills/mstack-run/scripts/fixture-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/amendment-repass.sh` (modified)
- `skills/mstack-run/scripts/amendment-repass-smoke.sh` (modified)
- `skills/mstack-run/scripts/fixtures/plan-path.bash` (created)

**Commit:** `2427b1f` — `fix(mstack-run): resolve plan path arguments with git, not pwd`
