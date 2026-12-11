---
id: 101
title: make the pre-commit smoke suite pass on Windows and WSL, and add seam-check-smoke to it
status: done
blocked-by: []
priority:
goal: make-the-pre-commit-smoke-suite-pass-on-windows-and-wsl-and-add
allows-migrations: false
needs-review: none
created: 2026-12-04
completed: 2026-12-10
reviewed: false
qa: automated
---

## Plain-English Summary

Committing to this repo from a Windows laptop currently requires bypassing the
smoke suite. Some suites fail for environment reasons that have nothing to do
with the change being committed, some fail on real Windows path bugs, and
under Git Bash the full suite is too slow to run at commit time. A newly
added smoke test (seam-check) is also never run by the hook. The outcome: a
commit made from Git Bash runs the suite in WSL and passes, a commit made in
WSL passes natively, the Windows path bugs are fixed, and seam-check is
covered.

**Evidence from 2026-12-04, HEAD `e233e13`, unmodified tree:**

- *WSL Ubuntu, fresh clone, `MSTACK_SKILL_DIR` pointed at the clone, jq not
  installed (20 suites, 160 s total):* 7 suites fail: health-reach,
  premise-lint, rule-toggle, fixture-lint, amendment-repass, result-gate,
  waiver. health-score exits 0 with "SKIPPED: jq not found. NOTHING WAS
  VERIFIED." Every one of these traces to jq. result-gate and waiver say so
  explicitly. The other five fail through `json_get`'s awk fallback in
  `lib.sh`, which cannot read a compact one-line JSON value (the fixtures
  write `{"rules":{"citation_or_finding":false}}`), so a configured `false`
  reads back as empty and every "disabled rule" case prints `enabled`. The
  2-level branch also uses gawk's 3-argument `match()`, which mawk (Ubuntu's
  default awk) rejects. health-reach's
  `fixture config did not round-trip ... read back ''` is the same read.
- *Windows Git Bash, the Windows checkout (`core.autocrlf=true` from the Git
  for Windows system config, no `.gitattributes`), jq installed, no ruby:*
  the run hit its 3600 s cap after 18 of 20 suites. Per-suite times against
  WSL: verify-lint 165 s vs 4 s, health-score 380 s vs 0 s, premise-lint
  435 s vs 8 s, fixture-lint 381 s vs 19 s; plan-ref and result-gate hit the
  600 s per-suite timeout. Failures that are real bugs, not slowness:
  - review-gate-smoke: `git rev-parse --show-toplevel` returns
    `C:/Users/...` while `pwd` returns `/c/Users/...`, so `_plan_relpath` in
    `review-gate.sh` cannot strip the root prefix and `_read_target` builds
    `C:/.../mstack//c/Users/.../fixtures/review-gate/legacy-no-required.md`.
  - hook-chain-smoke: "prior pre-commit hook did NOT run". Git for Windows
    converts the MSYS path in `git config mstack.priorHooksPath /tmp/...` to
    `C:/Users/.../Temp/...` when storing it, and `_chain_prior_hook` in
    `review-gate.sh` only treats `/*` as absolute, so it builds
    `<root>/C:/Users/.../prior-hooks/pre-commit`, fails `[ -x ]`, and
    silently skips the user's own hook. Same `case ... /*)` pattern in
    `_chain_prior_precommit` / `_chain_prior_prepush` in both hook copies.
    This breaks hook chaining in any consumer repo on Windows, not just here.
  - pick-next-smoke: the fixture guard compares raw `--show-toplevel`
    (`C:/Users/.../Temp/pick-next-smoke-X`) with the `mktemp -d` path
    (`/tmp/pick-next-smoke-X`), aborts the fixture, and the rest of the
    suite then runs against the real checkout's plans.
  - install-paths-smoke: exits 1 with no output. Git Bash `ln -s` makes a
    copy unless native symlinks are permitted (verified:
    `MSYS=winsymlinks:nativestrict ln -s` gives "Operation not permitted" on
    this laptop, no Developer Mode), so the "linked install" case's
    `mstack_checkout` cannot find the source, and `set -e` kills the run with
    nothing printed.
- *Path forms under Git Bash, verified:* `cd C:/Users/.../Temp/x && pwd`
  prints `/tmp/x` (the mount form `mktemp` uses), and
  `wsl.exe wslpath -a C:/Users/.../mstack` prints `/mnt/c/Users/.../mstack`.
- *Line endings:* every tracked file is LF in the index (`git ls-files --eol`:
  267 `i/lf`) but CRLF in the Windows working tree. Git Bash tolerates CRLF
  scripts; WSL bash does not (`$'\r': command not found` sourcing
  `install-paths.sh`). WSL git on `/mnt/c/.../mstack` reports tracked files
  as modified for the same reason. `setup` installs with
  `MSTACK_LINK_MODE=copy` on Windows, so `~/.claude/skills/mstack-*/`
  inherits the CRLF copies.
- `seam-check-smoke` is absent from the suite list in `.githooks/pre-commit`
  and `skills/mstack-run/hooks/pre-commit` (identical files today).
- `bin/mstack-metadata-check` (run by the hook whenever a `SKILL.md` is
  staged) needs `ruby`, which is installed in neither shell on this laptop; a
  SKILL.md commit fails with a bare `ruby: command not found`.

**What changes in the code:** A `.gitattributes` makes every checkout use
LF. The suite runner moves out of the hook into one script,
`skills/mstack-run/scripts/repo-smoke.sh`, which checks for jq (and ruby when
needed), runs the metadata check and every suite, and reports. The hook still
decides from the staged set whether to run, then calls the runner natively,
or, under Git Bash, inside WSL against the same checkout. When WSL is not
available from Git Bash, the hook refuses with one line naming WSL and the
bypass. The Windows path bugs are fixed where they live: `repo_root` returns
the `pwd` form, absolute-path tests accept drive-letter paths, and the
pick-next fixture guard compares normalized paths. Each jq-dependent suite
fails with an explicit "jq not found, NOT VERIFIED" line, health-score's
passing skip becomes a failure, and install-paths-smoke names the case that
failed. seam-check-smoke joins the suite list.

## Requirements

The maintainer commits to this repo from a Windows laptop, using Git Bash for
git and WSL for agent work. Today every commit that touches an executable
surface (`skills/**/*.sh`, `skills/mstack-run/hooks/`, `bin/`, `setup`) has to
be made with `MSTACK_SKIP_SMOKE=1`, which turns off the one write-time guard
this repo built after three defects shipped in a single day. A guard that has
to be bypassed on every commit is a guard that never fires. After this plan,
the hook runs and passes from both shells without a bypass, in WSL-class
time, and when a machine lacks a required tool, the hook says which tool in
one line.

**Acceptance criteria** (the autonomous worker treats these as the test
oracle, so be specific):

- [ ] `.gitattributes` exists at the repo root and makes text files check out
      LF on every platform. In a Windows checkout with `core.autocrlf=true`,
      after the re-checkout step in Tasks, `git ls-files --eol` reports no
      `w/crlf` entry, and the index is unchanged (still all `i/lf`, no
      content diff from renormalizing).
- [ ] `skills/mstack-run/scripts/repo-smoke.sh` exists, is committed
      `100755`, and holds the only copy of the suite list, which includes
      `seam-check-smoke`. It takes one optional flag, `--metadata`, which
      also runs `ruby bin/mstack-metadata-check`. Before running anything it
      checks for `jq` (and `ruby` with `--metadata`); a missing tool exits 1
      with one line naming each missing tool, the environment it is missing
      from (WSL when the WSL_DISTRO_NAME variable is set, else `uname -s`), and the
      `MSTACK_SKIP_SMOKE=1` bypass, and no suite runs. Otherwise it runs the
      suites concurrently, at most `min(nproc, 8)` at a time (a fixed cap in
      the script, not read from the environment), each exactly as the hook
      does today (repository-local git variables unset,
      `GIT_ALLOW_PROTOCOL=file`) with its output in its own log. Suites that
      share state outside their own `mktemp` paths (fixed `/tmp` names,
      writes under `$HOME`, global git config) run afterward, one at a time,
      from a second list in the same script. As each suite finishes it prints
      one line `mstack smoke: <suite> ok|FAILED (<N> s)`. After all suites
      finish it prints the existing `<suite>.sh FAILED` line plus the last 15
      log lines for each failure, in suite-list order, and exits nonzero if
      any suite failed.
- [ ] `.githooks/pre-commit` and `skills/mstack-run/hooks/pre-commit` stay
      byte-identical. `_mstack_repo_smoke` keeps its current gates
      (`MSTACK_SKIP_SMOKE`, the `skills/mstack-run/scripts` presence check,
      the staged-path filters, both computed from the Windows index) and no
      longer contains a suite list. It runs
      `bash <root>/skills/mstack-run/scripts/repo-smoke.sh [--metadata]`
      directly when `uname -s` is not `MINGW*`/`MSYS*`/`CYGWIN*`.
- [ ] Under Git Bash, the hook runs the runner inside WSL against a snapshot
      of the checkout on WSL's own filesystem: it translates the root with
      `wsl.exe wslpath -a`, and inside WSL copies the working tree (tracked
      plus untracked-not-ignored files, as `git ls-files -co --exclude-standard`
      lists them) into a `mktemp -d` directory under WSL `/tmp`, as a git
      repository whose HEAD is the checkout's HEAD, whose index carries the
      checkout's staged entries (modes included), and whose working tree
      matches the checkout's working tree. The snapshot has no hooks
      configured and never writes back to the checkout. The hook sets
      `MSTACK_SKILL_DIR=<snapshot>/skills` so suites resolve the snapshot's
      skills rather than anything installed in WSL, passes the runner's exit
      status through, and deletes the snapshot on every exit, timeouts
      included. A commit from Git Bash that stages a `.sh` file and passes the
      suite in WSL is accepted; one where a suite fails in WSL is refused with
      that suite's output. When `wsl.exe` is not on PATH or `wslpath` fails,
      the commit is refused with one line naming WSL and the
      `MSTACK_SKIP_SMOKE=1` bypass. A staged set that touches no executable
      surface and no SKILL.md never invokes `wsl.exe`.
- [ ] The delegated WSL run, snapshot creation included, is capped at 300 s:
      inside WSL the hook runs `timeout --kill-after=10 <limit>` around the
      snapshot step and the runner. On exit 124 or 137 the
      commit is refused with one line naming the limit in seconds and the
      `MSTACK_SKIP_SMOKE=1` bypass, followed by the runner's last output
      lines. The limit lives in one named variable in the hook
      (new variable MSTACK_WSL_SMOKE_LIMIT=300, not read from the environment).
- [ ] `repo_root` in `lib.sh` returns the root in the same form as `pwd`
      (`/c/...` or `/tmp/...` under Git Bash, unchanged on Linux and macOS).
      Every script under `skills/` that strips or prepends a root to a
      `pwd`-derived path gets the root from `repo_root` (or the same
      `cd "$top" && pwd` normalization where it cannot source `lib.sh`).
- [ ] Every absolute-path test in `skills/mstack-run/scripts/*.sh` and both
      hook copies that decides whether to prefix a path with the repo root
      (`case "$x" in /*)` and equivalents) also treats `[A-Za-z]:/*` and
      `[A-Za-z]:\\*` as absolute.
- [ ] The pick-next-smoke fixture guard compares the normalized toplevel
      (`cd "$top" && pwd`) with the fixture path, and still aborts when the
      fixture resolves to any other repository.
- [ ] install-paths-smoke prints a named FAIL line for whichever case fails
      instead of exiting silently. When `ln -s` does not produce a symlink
      (`[ -L ]` false), the linked-install case fails with a line saying the
      platform cannot create symlinks and that the case was NOT VERIFIED; it
      is never a passing skip.
- [ ] Under Windows Git Bash on the Windows checkout, review-gate-smoke,
      pick-next-smoke, and hook-chain-smoke pass, and install-paths-smoke
      passes when native symlinks are permitted (otherwise it fails with the
      named symlink line above). These are the Git Bash checks; the full
      suite is not required to pass or finish under Git Bash.
- [ ] Each suite that needs jq (health-reach, premise-lint, rule-toggle,
      fixture-lint, amendment-repass, health-score, plus the existing
      result-gate and waiver guards) exits nonzero with a
      `[<suite>] FAIL: jq not found ... NOT VERIFIED` line when jq is not on
      PATH. health-score no longer exits 0 on a missing jq. `waiver-smoke`'s
      L3 block (`waiver-smoke.sh:510-520`, which already hides jq from PATH for result-gate and waiver)
      covers all eight suites and asserts both the nonzero exit and the
      `jq not found` line, so a suite failing for some other reason does not
      count as guarded.
- [ ] With jq installed in WSL, `repo-smoke.sh` passes in WSL Ubuntu against
      a fresh clone and against the Windows checkout through `/mnt/c`, and a
      real commit from Git Bash that stages a `.sh` file goes through the
      hook without `MSTACK_SKIP_SMOKE`, within the 300 s limit. Record the
      per-suite times and the total wall time of the delegated run in the
      Implementation Notes (2026-12-09 sequential baselines: 157 s fresh
      clone in WSL, 224 s on `/mnt/c`, and one hook run killed at 300 s with
      review-gate-smoke alone at 254 s on `/mnt/c` under load). If the
      delegated run still exceeds 300 s, stop and report the per-suite times;
      do not raise the limit.
- [ ] `bin/mstack-hook-isolation-smoke` copies `repo-smoke.sh` into its
      fixture next to the hook and still passes: the detached-worktree commit
      runs the stub suite through the runner and leaves the primary repo's
      metadata unchanged.
- [ ] AGENTS.md's smoke-suite block and
      `docs/rules/development-commands-detail.md` no longer list suites one
      by one; they point at `bash skills/mstack-run/scripts/repo-smoke.sh`,
      name jq as required, and describe the WSL delegation under Git Bash.

## Design

**Why `* text=auto eol=lf` for the whole repo, not just `*.sh`:** the
executable surface includes extensionless files (`setup`, `bin/*`,
`.githooks/*`, `skills/mstack-run/hooks/*`) that a per-extension rule would
miss, and SKILL.md files carry bash blocks agents copy and run. There are no
`.bat`, `.cmd`, or `.ps1` files that need CRLF. The index is already all LF,
so the attribute changes nothing in history; it only stops Windows from
writing CRLF into the working tree. Binary files are left alone by
`text=auto`. It is also a prerequisite for delegation: WSL bash cannot run
the CRLF working tree the Git Bash hook would hand it.

**Re-checkout, not renormalize:** `git add --renormalize .` only rewrites the
index, which is already LF. The Windows working tree has to be rewritten from
the index, which needs a clean tree first (see Tasks step 2).

**Why delegate to WSL instead of making Git Bash fast:** the slowness is
process creation under MSYS (each suite forks thousands of short-lived
`git`, `sed`, `awk` processes), not anything the suites can fix. A 60-plus
minute pre-commit run would be bypassed every time, which is the exact
failure this plan exists to remove. WSL runs the same suites in about 160 s,
and the maintainer already uses WSL on this laptop. The 300 s cap (chosen by
the maintainer 2026-12-07) keeps a hung suite or a slow `/mnt/c` from
turning the commit into the same long wait; it is fixed in the hook rather
than configurable, and it applies only to the delegated run (macOS lacks
GNU `timeout`, and native Linux runs are not slow).

**Why a WSL-native snapshot, not the checkout through `/mnt/c` (changed
2026-12-09):** the first two runs read the checkout through `/mnt/c`, and
the real hook commit was killed at the 300 s limit (306 s wall).
review-gate-smoke alone took 254 s there, against a 157 s total for the
whole sequential suite on a WSL-native clone. Each suite forks many `git`
processes against the repo, and every one of them pays 9p I/O on `/mnt/c`.
A snapshot copied into WSL `/tmp` pays that cost once, in one `tar` stream.
It still sees the uncommitted edits, because it copies the working tree
rather than cloning HEAD. The copy is made fresh on every commit and thrown
away afterward, so it cannot drift from the checkout. The snapshot's index
copies the checkout's staged entries (`git ls-files -s -z` into
`git update-index -z --index-info`), not HEAD: an index equal to HEAD would
hide new and mode-changed staged scripts from `script-mode-smoke`, which the
round-3 review caught. The staged-set decisions still stay in the hook.

**Why run suites concurrently (changed 2026-12-09):** timings on this
laptop vary from run to run by more than the 300 s budget allows (waiver-smoke
took 324 s alone during one loaded run). Concurrency keeps the total near the
slowest suite instead of the sum. Suites already build fixtures in their own
`mktemp` directories. Any suite that touches shared state stays in a serial
list rather than being rewritten, because isolating it is outside this
plan's scope. The fixed `min(nproc, 8)` cap avoids overloading a laptop that
is running other sessions. The per-suite completion line means a timeout's
output tail names what finished.

**Why extract `repo-smoke.sh`:** the delegated and native paths must run the
same list with the same environment scrubbing. Keeping the list in the hook
would mean either duplicating it into a `wsl.exe bash -c` string or
re-invoking the hook itself inside WSL with fake staged-set inputs. One
runner script, called with a path, is the boring option, and it shrinks both
hook copies. The staged-set decisions stay in the hook because only the
Windows git sees the Windows index (`git diff --cached` in WSL would read the
same index file, but the hook already has the answer and should not depend
on a second git agreeing).

**Why the metadata check moves into the runner:** under delegation, ruby is
needed where the check runs. Running it in the runner means one preflight
covers both tools in whichever environment executes, and Git Bash needs no
ruby.

**Why fix `repo_root` rather than each caller:** the mismatch is between
`git rev-parse --show-toplevel` (Windows form) and `pwd` (MSYS form). Doing
`cd "$top" && pwd` inside `repo_root` makes it agree with every
`$(cd ... && pwd)` the scripts already compute, including `/tmp`-mounted
fixture repos (verified: `cd C:/.../Temp/x && pwd` prints `/tmp/x`), and is a
no-op on Linux and macOS. Callers that use the raw value only to `cd` into it
or pass it to git need no change. Use `pwd`, not `pwd -P`: the scripts' own
path computations use plain `pwd`, and `-P` would introduce a
symlink-resolution mismatch on macOS installs.

**Why widen the absolute-path test instead of normalizing config values:**
the drive-letter form arrives from git config, written there by Git for
Windows' own argument conversion, and from `rev-parse --git-dir`. Both are
valid absolute paths that `[ -x ]` and `cd` accept under Git Bash, so
recognizing them as absolute is the whole fix. Normalizing every value read
from git would touch more lines for the same result.

**Why preflight in the runner and an explicit guard in each suite:** the
preflight gives the committer one actionable line instead of seven
assertion failures. The per-suite guard covers running a suite directly,
where the same misleading failures would otherwise appear. Both follow
`waiver-smoke`'s L3 rule: a missing jq is a failure, never a passing skip.
That rule is why health-score's rc-0 skip changes to a failure, and why the
install-paths symlink case fails rather than skips.

**Why require jq rather than fix the awk fallback:** the fallback's fail-open
polarity is deliberate (`lib.sh` comment above `rule_enabled`: a degraded read
must resolve to ENABLED), and making awk parse arbitrary JSON is a parser
project. The suites assert that a disable takes effect, which only the jq path
can do; they should say so instead of failing an assertion.

**Edge cases:**

- `wsl.exe` writes its own errors (no distro installed, WSL disabled) as
  UTF-16; strip NULs (`tr -d '\0'`) before echoing them so the refusal line
  is readable.
- `timeout` puts itself in a new process group and signals the whole group,
  so suites' child processes die with the runner; `--kill-after=10` covers a
  suite that traps TERM. Exit 124 (TERM) and 137 (KILL) both mean the limit
  was hit; any other nonzero status is a suite failure and is reported as
  today.
- Git exports repository-local variables to hooks; Windows variables do not
  cross into WSL unless listed in `WSLENV`, and the runner unsets them anyway.
  Pass `MSTACK_SKILL_DIR` and `GIT_ALLOW_PROTOCOL` on the `bash -c` command
  line inside WSL, not through `WSLENV`.
- Root paths with spaces: pass the WSL root as a positional argument to
  `bash -c`, never interpolated into the command string.
- `jq` from a Windows build on Git Bash PATH: verified 2026-12-04 that
  `jq -r` prints LF, not CRLF, so `[ "$val" = "false" ]` comparisons hold.
- Fixture suites build their own temp repos; those repos do not inherit
  `.gitattributes`. Their fixtures are written with `printf`, so they are LF
  regardless.
- `script-mode-smoke` checks committed modes: the new runner must be added
  with `git update-index --chmod=+x`, and the re-checkout must not change
  any executable bit.
- The shipped hook copy runs in consumer repos too. `_mstack_repo_smoke`
  already returns early when `skills/mstack-run/scripts` is absent, so the
  delegation code never runs there.

**Hook isolation smoke:** `bin/mstack-hook-isolation-smoke` copies only
the hook into a detached-worktree fixture with a stub
`script-mode-smoke.sh`. Once the hook calls `repo-smoke.sh`, that fixture
has no runner and the commit is refused. Copy
`skills/mstack-run/scripts/repo-smoke.sh` into the fixture as well; the
runner's skip-missing-suite rule (kept from today's loop) then runs only the
stub, and the stub's `GIT_DIR`/`GIT_INDEX_FILE` assertions now prove the
runner's scrubbing. The runner's jq preflight applies there too, so the
isolation smoke also needs jq.

**Other suite-list copies:** AGENTS.md (the "smoke suites" block) and
`docs/rules/development-commands-detail.md` describe the suites; AGENTS.md
lists them one by one and already drifts from the hook (no `hook-env-smoke`,
no `seam-check-smoke`). Replace that list with the single runner command so
the "only copy" criterion holds.

**Re-checkout ordering:** the re-checkout reads `.gitattributes` from the
working tree. Never stash it and never run the re-checkout before it exists:
a stash removes it, the reset then re-applies `core.autocrlf=true`, and the
tree comes back CRLF. `git rm -r --cached .` turns `.gitattributes` into an
untracked file, which `git reset --hard` leaves in place.

**Where checks run:** under Git Bash the full suite takes over an hour, so
every `[cmd]`/`[assert]` in Verification that runs a smoke suite or
`repo-smoke.sh` runs in WSL against this checkout (from Git Bash:
`wsl.exe -e bash -lc 'cd "$1" && <check>' _ "$(wsl.exe wslpath -a "$PWD" | tr -d '\r')"`).
Only the `git ls-files --eol` check and the Git Bash manual line run under
Git Bash.

**Coupling with plan 068:** 068 is `blocked-by: [101]` (set 2026-12-07), so
it lands second and registers `misc-scripts-smoke` and `handoff.sh
self-test` in `repo-smoke.sh`. This plan does not register them.

**Files expected to change:**

- `.gitattributes`: new, `* text=auto eol=lf`.
- `skills/mstack-run/scripts/repo-smoke.sh`: new, `100755`. Preflight,
  optional metadata check, suite list including `seam-check-smoke`,
  concurrent runner with a serial list for suites that share state.
- `.githooks/pre-commit` and `skills/mstack-run/hooks/pre-commit`:
  `_mstack_repo_smoke` calls the runner natively, or under Git Bash through
  WSL on a WSL-native snapshot; suite list removed; drive-letter absolute
  test in `_chain_prior_precommit`.
- `.githooks/pre-push` and `skills/mstack-run/hooks/pre-push`: drive-letter
  absolute test in `_chain_prior_prepush`.
- `skills/mstack-run/scripts/lib.sh`: `repo_root` normalizes to `pwd` form.
- `skills/mstack-run/scripts/review-gate.sh`: drive-letter absolute test in
  `_chain_prior_hook`, plus any root/`pwd` arithmetic the audit finds.
- Other `skills/mstack-run/scripts/*.sh` that do root/`pwd` path arithmetic
  on a raw `git rev-parse --show-toplevel` or use a `/*`-only absolute test
  (audit candidates: `pick-next.sh`, `seam-check.sh`, `wrapup-scan.sh`).
- `skills/mstack-run/scripts/pick-next-smoke.sh`: normalized fixture guard.
- `skills/mstack-run/scripts/install-paths-smoke.sh`: named FAIL lines;
  symlink capability check.
- `skills/mstack-run/scripts/{health-reach,premise-lint,rule-toggle,fixture-lint,amendment-repass,health-score}-smoke.sh`:
  explicit jq guard; health-score's skip becomes a failure.
- `skills/mstack-run/scripts/waiver-smoke.sh`: L3 covers all eight suites.
- `bin/mstack-hook-isolation-smoke`: fixture also copies `repo-smoke.sh`.
- `AGENTS.md`: smoke-suite block points at `repo-smoke.sh`.
- `docs/rules/development-commands-detail.md`: runner, jq requirement,
  WSL delegation.
- `CHANGELOG.md`: entry.

**Out of scope:**

- The awk fallback in `json_get` (mawk compatibility, compact JSON). It fails
  open by design; correcting it is a separate change to product behavior on
  jq-less consumer machines.
- Installing jq or ruby, enabling Windows Developer Mode, or installing a WSL
  distro on any machine. That is environment setup, done by the maintainer.
- Making the full suite pass or finish under Git Bash.
- Making the hook prefer the checkout's own `review-gate.sh` over an installed
  copy in the source repo.
- Changing the suite list beyond adding seam-check-smoke.
- Running `./setup`. `docs/rules/development-commands-detail.md` forbids
  routine setup runs from a development checkout; refreshing the installed
  copies to LF is a maintainer step after merge (the last manual check).

## Tasks

1. Add `.gitattributes` with `* text=auto eol=lf`. Confirm
   `git add --renormalize . && git status --porcelain` shows only
   `.gitattributes` (index already LF).
2. Before any other edit, on the Windows checkout, rewrite the working tree
   from the index. Precondition: `git status --porcelain` lists only
   `.gitattributes`; otherwise stop and report (never stash, never discard
   uncommitted work). Run `git rm -r --cached -q . && git reset -q --hard HEAD`,
   then `git add .gitattributes`, and confirm
   `git ls-files --eol | grep -c w/crlf` prints 0 and WSL
   `git -C /mnt/c/.../mstack status --porcelain` shows only `.gitattributes`.
3. Change `repo_root` in `lib.sh` to return `$(cd "$top" && pwd)`.
4. Audit every `git rev-parse --show-toplevel` / `--git-dir` use and every
   `/*` absolute-path `case` under `skills/`, `bin/`, and the four hook
   files. Switch root arithmetic to `repo_root` (or inline the same
   normalization in the hooks) and add the drive-letter patterns to
   absolute tests; leave `cd`/git-only uses alone.
5. Fix the pick-next-smoke fixture guard and the install-paths-smoke silent
   failure and symlink check.
6. Add the jq guard to the six suites listed in Design, using
   `waiver-smoke`'s wording; turn health-score's SKIPPED exit 0 into a
   FAIL exit 1. Extend `waiver-smoke`'s L3 block to run all eight
   jq-guarded suites with jq hidden and assert each exits nonzero and
   prints `jq not found`.
7. Write `repo-smoke.sh` (preflight, `--metadata`, suite list with
   `seam-check-smoke`, concurrent runner with per-suite logs and completion
   lines). Audit each suite for state shared outside its own `mktemp` paths
   and put those suites in the serial list. Rewrite `_mstack_repo_smoke` in
   the shipped source `skills/mstack-run/hooks/pre-commit` to call it
   natively, or through WSL on a snapshot under WSL `/tmp` that is deleted on
   every exit, then copy the file to `.githooks/pre-commit`; make the
   pre-push edits the same way. Update `bin/mstack-hook-isolation-smoke` to
   copy the runner into its fixture.
8. Run the Git Bash checks on the Windows checkout, `repo-smoke.sh` in WSL on
   a fresh clone and on `/mnt/c`, and a real Git Bash commit through the
   hook; fix anything still failing that is caused by the platform rather
   than by a real defect.
9. Replace AGENTS.md's smoke-suite list with the runner command, update
   `docs/rules/development-commands-detail.md`, and add the CHANGELOG entry.
   Do not run `./setup`.

## Verification

Checks:

Smoke-suite and `repo-smoke.sh` checks run in WSL against this checkout (see
Design, "Where checks run"); the rest are shell-neutral.

- [cmd] `test -f .gitattributes && grep -qx '\* text=auto eol=lf' .gitattributes`
- [assert] `git ls-files --eol | grep -c 'w/crlf'` outputs `0`
- [cmd] `cmp .githooks/pre-commit skills/mstack-run/hooks/pre-commit`
- [cmd] `cmp .githooks/pre-push skills/mstack-run/hooks/pre-push`
- [assert] `git ls-files -s skills/mstack-run/scripts/repo-smoke.sh` outputs
  `100755`
- [cmd] `grep -q 'seam-check-smoke' skills/mstack-run/scripts/repo-smoke.sh`
- [assert] `grep -c 'script-mode-smoke' .githooks/pre-commit` outputs `0`
- [assert] `grep -c 'MSTACK_WSL_SMOKE_LIMIT=300' skills/mstack-run/hooks/pre-commit` outputs `1`
- [assert] `d=$(mktemp -d); for t in bash dirname basename cat; do ln -s "$(command -v $t)" "$d/$t"; done; PATH="$d" bash skills/mstack-run/scripts/repo-smoke.sh; echo "rc=$?"`
  outputs `jq` on the refusal line and `rc=1`
- [cmd] `bash skills/mstack-run/scripts/review-gate-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/pick-next-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/hook-chain-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/seam-check-smoke.sh`
- [assert] `bash skills/mstack-run/scripts/waiver-smoke.sh` outputs
  `L3:` and `when jq is missing` on its L3 ok line, covering all eight
  jq-guarded suites
- [cmd] `bash skills/mstack-run/scripts/repo-smoke.sh`
- [cmd] `bash bin/mstack-hook-isolation-smoke`
- [manual] In Windows Git Bash on the Windows checkout: review-gate-smoke,
  pick-next-smoke, and hook-chain-smoke pass; install-paths-smoke passes, or
  fails with the named symlink line when native symlinks are not permitted.
- [manual] In WSL with jq installed: `repo-smoke.sh` passes against a fresh
  clone and against `/mnt/c/.../mstack`.
- [manual] From Git Bash, a commit that stages a `.sh` file runs the suite in
  WSL on a snapshot and is accepted without `MSTACK_SKIP_SMOKE` within 300 s
  (record total and per-suite times); afterward no `mktemp` snapshot
  directory from the run is left under WSL `/tmp`. With `wsl.exe` hidden
  from PATH, the same commit is refused with the one-line WSL message.
- [manual] Concurrency safety: two back-to-back `repo-smoke.sh` runs in WSL
  both pass with identical per-suite ok/FAILED results, and with one suite
  temporarily made to `exit 1`, the runner exits nonzero and prints that
  suite's FAILED block (restore afterward).
- [manual] From Git Bash, with `MSTACK_WSL_SMOKE_LIMIT` temporarily edited to
  `5` in `.githooks/pre-commit` only, the same commit is refused with the
  limit line (naming 5 s), no WSL suite process is left running
  (`wsl.exe -e pgrep -f repo-smoke` prints nothing), and the snapshot
  directory is gone; restore with
  `git checkout .githooks/pre-commit`.
- [manual] Maintainer, after merge: `MSTACK_LINK_MODE=copy ./setup` on
  Windows, then `file ~/.claude/skills/mstack-run/scripts/install-paths.sh`
  reports no CRLF.

<!--
## Implementation Notes

Appended automatically by mstack-run on completion. Do not write this
section manually — it is generated from the subagent's result block.

Contains: summary of what was implemented, files changed (modified vs
created), and the implementation commit hash with message.
-->

## Implementation Notes

Fixed all SC2337 sites without suppressions and resolved all three independent review findings: the WSL snapshot preserves staged script modes, the hook-chain fixture exercises the no-install fallback, and foreground workers receive terminal interrupts. The normalized throwaway clone had 0 `w/crlf` files; its real Git Bash hook accepted the commit in 74 s with all 20 suites passing, and the missing-WSL, bad-mode, and 5 s timeout probes were refused as expected, with no leftover snapshot or runner. The approved design uses a WSL-native snapshot and up to eight workers; other deviations were disabling MSYS argument conversion for WSL paths, allowing a verified Windows junction, preserving uncommitted files during LF normalization, and updating stale picker and hook fixtures. `gitleaks` was unavailable and the existing hook skipped only that scan; the maintainer-only post-merge setup was not run, the source checkout remains uncommitted, and final evidence and review are in `.mstack/evidence/plan-101/summary.md` and `.mstack/reviews/plan-101.json`.

**Files changed:**

- `.gitattributes` (modified)
- `.githooks/pre-commit` (modified)
- `.githooks/pre-push` (modified)
- `AGENTS.md` (modified)
- `CHANGELOG.md` (modified)
- `bin/mstack-codex-smoke` (modified)
- `bin/mstack-hook-isolation-smoke` (modified)
- `bin/mstack-install-agents` (modified)
- `bin/mstack-setup-smoke` (modified)
- `bin/mstack-update-check` (modified)
- `bin/mstack-update-check-smoke.sh` (modified)
- `docs/rules/development-commands-detail.md` (modified)
- `setup` (modified)
- `skills/mstack-handoff/scripts/codex-threads-smoke.sh` (modified)
- `skills/mstack-run/hooks/pre-commit` (modified)
- `skills/mstack-run/hooks/pre-push` (modified)
- `skills/mstack-run/scripts/amendment-repass-smoke.sh` (modified)
- `skills/mstack-run/scripts/amendment-repass.sh` (modified)
- `skills/mstack-run/scripts/brief-content-smoke.sh` (modified)
- `skills/mstack-run/scripts/config.sh` (modified)
- `skills/mstack-run/scripts/fixture-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/fixture-lint.sh` (modified)
- `skills/mstack-run/scripts/fixtures/waiver/fixture.sh` (modified)
- `skills/mstack-run/scripts/handoff.sh` (modified)
- `skills/mstack-run/scripts/health-check.sh` (modified)
- `skills/mstack-run/scripts/health-reach-smoke.sh` (modified)
- `skills/mstack-run/scripts/health-reach.sh` (modified)
- `skills/mstack-run/scripts/health-score-smoke.sh` (modified)
- `skills/mstack-run/scripts/hook-chain-smoke.sh` (modified)
- `skills/mstack-run/scripts/hook-env-smoke.sh` (modified)
- `skills/mstack-run/scripts/init.sh` (modified)
- `skills/mstack-run/scripts/install-paths-smoke.sh` (modified)
- `skills/mstack-run/scripts/install-paths.sh` (modified)
- `skills/mstack-run/scripts/lib.sh` (modified)
- `skills/mstack-run/scripts/paperclip.sh` (modified)
- `skills/mstack-run/scripts/paperclip_lifecycle.sh` (modified)
- `skills/mstack-run/scripts/pick-next-smoke.sh` (modified)
- `skills/mstack-run/scripts/pick-next.sh` (modified)
- `skills/mstack-run/scripts/premise-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/premise-lint.sh` (modified)
- `skills/mstack-run/scripts/result-gate-smoke.sh` (modified)
- `skills/mstack-run/scripts/result-gate.sh` (modified)
- `skills/mstack-run/scripts/review-gate-smoke.sh` (modified)
- `skills/mstack-run/scripts/review-gate.sh` (modified)
- `skills/mstack-run/scripts/rule-toggle-smoke.sh` (modified)
- `skills/mstack-run/scripts/seam-check-smoke.sh` (modified)
- `skills/mstack-run/scripts/seam-check.sh` (modified)
- `skills/mstack-run/scripts/simplifier-brief-smoke.sh` (modified)
- `skills/mstack-run/scripts/verify-lint-smoke.sh` (modified)
- `skills/mstack-run/scripts/verify-lint.sh` (modified)
- `skills/mstack-run/scripts/waiver-smoke.sh` (modified)
- `skills/mstack-run/scripts/waiver.sh` (modified)
- `skills/mstack-run/scripts/wrapup-ending-smoke.sh` (modified)
- `docs/plans/101-make-the-pre-commit-smoke-suite-pass-on-windows-and-wsl-and-add.md` (modified)
- `skills/mstack-run/scripts/repo-smoke.sh` (created)

**Commit:** `09b194f` — `fix(mstack-run): run the pre-commit smoke suite on Windows through a WSL snapshot`

**Delegated run (real Git Bash commit of `09b194f`):** 168 s wall, all 20 suites passed. Per suite: waiver 82 s, health-score 51 s, result-gate 40 s, plan-ref 39 s, review-gate 35 s, fixture-lint 26 s, premise-lint 25 s, pick-next 20 s, install-paths 16 s, amendment-repass 13 s, hook-chain 11 s, verify-lint 9 s, health-reach 6 s, rule-toggle 5 s, hook-env 3 s, wrapup-scan 2 s, brief-content 2 s, script-mode, wrapup-ending and seam-check under 1 s each.
