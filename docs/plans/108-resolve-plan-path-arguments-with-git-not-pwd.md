---
id: 108
title: resolve plan path arguments with git, not pwd
status: pending
blocked-by: []
priority:
goal: resolve-plan-path-arguments-with-git-not-pwd
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
---

## Plain-English Summary

Several mstack scripts accept a plan as a number or as a file path. For a
path, they work out the plan's location inside the repository by taking the
directory's full path from the shell and cutting off the repository root at
the front. This works only when the shell writes both paths the same way.
Under omp's built-in `bash` on Windows it does not: `pwd` gives
`C:\Users\matthew.aberham/.claude/skills/mstack` and `pwd -P` gives the same
path with every separator a backslash, so nothing is cut off. `review-gate.sh`
then joins the root to the already full path, and `record`,
`assert-committed` and `assert-work-committed` stop with "plan file not
found". `mstack-run` Step 7a calls `assert-no-downgrade` and
`assert-work-committed` with the plan's path, so an omp session cannot
complete a plan by the documented steps. The outcome: a plan path works the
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
[measured]. In omp's shell, `pwd` gives mixed separators after `cd` to a
`C:/` path and `pwd -P` gives all backslashes [measured]. The same class
fails anywhere the two spellings differ: `review-gate.sh` strips a `pwd -P`
path by a `pwd`-form root, and the four lint copies strip a `pwd` path by a
root that `repo_root` built from git's physical toplevel, so a plan reached
through a directory link (macOS `/tmp`, a junction) misses too.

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
      `assert-no-downgrade` and `backfill` (`review-gate.sh:300-726`) accept
      a plan path in any spelling that `plan_relpath` maps to the repository.
      Given a plan outside the repository they exit nonzero with
      "plan is not in this repository: <path>" instead of "plan file not
      found: <root>/<path>".
- [ ] `required`, `cleared`, `assert-completable` (through `_read_target`)
      and `plan-authored` keep reading plans outside the repository; the
      existing cases at `review-gate-smoke.sh:63-76` still pass.
- [ ] The four lints print the repository-relative path in their header line
      for a plan path inside the repository, as they do today in Git Bash.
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
comparison is like for like. Git resolves directory links for both, so a
plan reached through a link maps to the same repository.

```bash
# plan_relpath <arg>: repository-relative path of a plan file, an absolute
# path for a file outside the current repository, or the resolver's answer
# for an id/slug. Never strips one shell path by another.
plan_relpath() {
  local arg="$1" dir base out top prefix here out_ref id
  if [ -f "$arg" ]; then
    dir="$(dirname "$arg")"; base="$(basename "$arg")"
    here="$(git rev-parse --show-toplevel 2>/dev/null || true)"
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

**Cost.** Two git launches per path argument (cwd toplevel, plan dir), the
same order as today's `repo_root` plus `cd`/`pwd` subshells. On this laptop
a git launch is about 0.1 s warm; these commands run a handful of times per
plan completion.

**Why not normalize the spellings instead.** Converting `\` to `/` and
`C:` to `/c` would fix this shell and not the next one, and does nothing for
directory links. Git already answers the real question.

**Tests.** The omp shell is not available to the smoke suites, so the
regression cases make the cwd's spelling differ from the physical one in
ways every platform has:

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
  `assert-committed`, `assert-work-committed` (with a written baseline, the
  `write_baseline` helper at line 149) and `assert-no-downgrade` succeed with
  each path spelling; `record` with the outside plan from lines 65-67 exits
  nonzero and names "not in this repository" and leaves that file unchanged.
- Each lint smoke (`verify-lint-smoke.sh`, `premise-lint-smoke.sh`,
  `fixture-lint-smoke.sh`, `amendment-repass-smoke.sh`) gets one case: a
  plan path through the link resolves and the header shows the relative
  path.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh`: `plan_relpath`.
- `skills/mstack-run/scripts/review-gate.sh`: delete `_plan_relpath`, add
  `_inside_target`, update the seven callers.
- `skills/mstack-run/scripts/verify-lint.sh`, `premise-lint.sh`,
  `fixture-lint.sh`, `amendment-repass.sh`: delete the copy, call
  `plan_relpath`.
- `skills/mstack-run/scripts/plan-ref-smoke.sh`, `review-gate-smoke.sh` and
  the four lint smokes: the cases above.
- `CHANGELOG.md`: Unreleased, Fixed.

**Out of scope:**

- `repo_root`'s own normalization (`lib.sh:272-279`) and the many
  `"${f#"$_MSTACK_REPO_ROOT"/}"` strips of paths that `find` produced from
  that same root (one spelling on both sides, so they hold).
- omp's `pwd` behaviour itself (reported to omp separately).
- Changing Step 7a to pass ids instead of paths.

## Tasks

1. Add `plan_relpath` to `lib.sh` next to `plan_file_for_id`, with the
   comment from Design.
2. Add `plan_relpath` cases to `plan-ref-smoke.sh`, including the directory
   link fixture and the outside file.
3. In `review-gate.sh`: delete `_plan_relpath`; add `_inside_target`; switch
   `record`, `assert-committed`, `assert-work-committed`,
   `assert-no-downgrade` and `backfill` to it; switch `_read_target` and
   `plan-authored` to `plan_relpath`.
4. Add the linked-fixture and outside-plan cases to `review-gate-smoke.sh`.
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
- [cmd] `bash skills/mstack-run/scripts/review-gate.sh assert-committed docs/plans/archive/106-stream-the-pre-commit-wsl-snapshot-instead-of-reading-mnt-c.md`
- [manual] Run the previous check from omp's built-in `bash` (the shell
  where it fails today) and confirm exit 0.
