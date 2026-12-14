<!-- Moved verbatim from AGENTS.md (progressive disclosure). AGENTS.md keeps the must-know rules and links here. -->

The metadata check uses Ruby's standard YAML library (development only).
It checks parsed description lengths, names, and portable tool-list encoding.
Installer fixtures do not establish live IDE or model compatibility; record
the OS, client version, and actual execution evidence before promoting a host.

`pick-next.sh` exits with code `10` when all plans are done; that is expected
for an empty backlog.

**A new script must be committed executable** (`100755`). An agent's Write tool
does not set the bit, and a helper that lacks it is silently unresolvable to any
consumer that probes with `[ -x ]` — `script-mode-smoke.sh` exists because that
shipped once and went unnoticed. When adding a script:
`chmod +x <path> && git update-index --chmod=+x <path>`.

**The suites also run automatically at commit time in THIS repo.** The
`pre-commit` hook runs the registered suites whenever the staged set touches an executable
surface (`skills/**/*.sh`, `skills/mstack-run/hooks/`, `bin/`, `setup`) and
refuses the commit on failure; a prose/doc/plan-only commit skips them and pays
nothing. This is a **dev guard, not shipped product** — it is gated on the
checkout actually containing `skills/mstack-run/scripts/`, so a consumer repo
that receives the same hook skips it entirely.

Edit the hook at its SHIPPED SOURCE, `skills/mstack-run/hooks/pre-commit`, then
copy it to `.githooks/pre-commit`. The tracked `.githooks/` copy is refreshed
from that source by `mstack-init`/`setup` on every run, so an edit made only in
`.githooks/` is silently clobbered later. Two honest limits: the suites exercise
the working tree rather than the staged content (a partially-staged commit can
pass while the committed subset would not), and `--no-verify` /
`MSTACK_SKIP_SMOKE=1` bypass it. Same deterrent-not-proof posture as the rest of
plan 038.

Run fixture suites from hooks only in a child environment with Git's
`git rev-parse --local-env-vars` unset. Hooks export repository/index paths;
changing directory to a temporary fixture does not isolate Git while those
variables remain set. `bin/mstack-hook-isolation-smoke` exercises an actual
detached-worktree commit and verifies the primary repo's metadata is unchanged.

`jq` is required by the canonical smoke runner:

```bash
bash skills/mstack-run/scripts/repo-smoke.sh
```

The runner owns the suite registry. Independent suites run in parallel (up to
eight workers); suites with shared writes run afterward, one at a time.
The hook invokes the runner natively on Unix. From Git Bash, the hook takes a
temporary WSL-native snapshot of the checkout's working tree and runs the suite
there. The 300 s deadline includes the copy, and the hook removes the snapshot
even on timeout. Metadata changes add `--metadata`, which also requires Ruby
in the runner's environment.

On the Windows laptop, `bash skills/mstack-run/scripts/fork-bench.sh 20`
measured these average **per-launch** costs, in milliseconds. The WSL run
used the same command in a copy under WSL `/tmp`, not `/mnt/c`.

| Operation | Git Bash | WSL |
| --- | ---: | ---: |
| Bash `x=$(true)` | 54.600 | 0.850 |
| `/usr/bin/true` | 126.500 | 1.550 |
| `awk` over one plan | 223.800 | 3.150 |
| `git rev-parse HEAD` | 170.850 | 3.650 |

`time bash skills/mstack-run/scripts/review-gate.sh required 047` in Git
Bash fell from **47.005 s to 2.952 s** after replacing the per-plan lookups
with one `awk` run per lookup. The builtin substitution and external
`true` comparisons rule out plan parsing and Git work as explanations for
the per-launch gap. The extra cost is on the Windows/MSYS process-launch
path; the cause within that path was not determined. The measurements do
not distinguish MSYS fork emulation from endpoint inspection. No confirmed
antivirus exclusion was available for comparison, and none was created.

Reading plan frontmatter in one pass per command also reduced dashboard,
picker, and review-audit times. These Git Bash wall times are one run each,
from the mstack checkout (108 plan files, active and archived), with the
scripts from `9223bdb` (before) and from plan 107 (after). The secondary
columns are the same commands against a committed five-plan fixture (four
done, one ready):

| Command | Before | After | Fixture before | Fixture after |
| --- | ---: | ---: | ---: | ---: |
| `status.sh dashboard` | 281.743 s | 46.728 s | 48.036 s | 14.078 s |
| `pick-next.sh` | 123.721 s | 1.468 s | 12.431 s | 2.871 s |
| `review-gate.sh audit` | 69.236 s | 6.283 s | 10.904 s | 6.483 s |

`status-smoke.sh` checks that both external command launches and shell forks
stay constant from 5 to 60 plans, holding the set of open review gates fixed.

The hook timings measured a different path. `time wsl.exe -e true` took
**0.605 s**. In WSL, with `root` set to the Windows checkout under `/mnt/c`
and `snap` set to a fresh directory under `/tmp`, the phases were:

| Phase (seconds) | Command (`time` around each) |
| --- | --- |
| Clone (37.998) | `git clone -q --no-checkout --no-hardlinks -c core.hooksPath=/dev/null -- "$root" "$snap"` |
| Index copy (0.186) | `git -C "$root" ls-files -s -z \| git -C "$snap" update-index -z --index-info` |
| Working-tree copy (5.064) | From `$root`: `git ls-files -z --deduplicate -co --exclude-standard \| while IFS= read -r -d '' path; do if [[ -e "$path" \|\| -L "$path" ]]; then printf '%s\0' "$path"; fi; done \| tar --create --no-recursion --null --files-from=- \| tar --extract --directory="$snap"` |
| Direct smoke (89.232, all suites passed) | From `$snap`: `bash skills/mstack-run/scripts/repo-smoke.sh` |

The separately timed phases total **133.085 s**, led by the direct suite
and the clone. They were measured before the lookup optimization. They show
the cost of preparing the WSL snapshot, but do not explain an entire earlier
232 s hook run or the reported 300 s timeout. Compare against a fresh hook
measurement, not the Git Bash per-launch figures above.

Hook wall time inside `git commit` (plan 105's implementation commit, after
the lookup optimization, `time git commit`): **81.4 s**, all suites passed.

The Windows hook now streams a Git pack on stdin instead of cloning across
`/mnt/c`. In a fresh baseline measurement, warm WSL startup took **0.402 s**,
the old clone **30.614 s**, the index copy **0.065 s**, and the working-tree
copy **5.306 s**. An instrumented run of the replacement took **5.042 s** to
build the pack, **0.803 s** to load it, and **132.537 s** to run the suites.
A separate direct invocation of the uninstrumented hook with a staged shell
change took **270.151 s** and passed all suites. The measurements came from
separate runs under differing machine load, so the phase times do not add
up to the wall time.

**Do not run `./setup` merely to sync the hook** (or for any routine purpose).
From a development checkout it now links into the configured Skillshare source,
not `dirname(repo)`, but it also refreshes hooks and may run `skillshare sync`.
Use `cp` for a hook-only refresh.
