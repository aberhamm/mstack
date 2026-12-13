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
in the runner's environment. Inside `git commit` on Windows the suite has
measured two to three times slower than the same snapshot run started
directly (232 s versus 84 s, and one commit hit the 300 s deadline). A retry
of a timed-out commit has passed; time a direct run before treating a timeout
as a real regression.

**Do not run `./setup` merely to sync the hook** (or for any routine purpose).
From a development checkout it now links into the configured Skillshare source,
not `dirname(repo)`, but it also refreshes hooks and may run `skillshare sync`.
Use `cp` for a hook-only refresh.
