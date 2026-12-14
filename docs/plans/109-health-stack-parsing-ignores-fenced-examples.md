---
id: 109
title: health stack parsing ignores fenced examples
status: pending
blocked-by: []
priority:
goal: health-stack-parsing-ignores-fenced-examples
allows-migrations: false
needs-review: eng
review-required: eng
created: 2026-12-13
reviewed: false
qa: automated
---

## Plain-English Summary

A repo tells mstack's health gate which checks to run, or that it has none,
in a `## Health Stack` section of `AGENTS.md` or `CLAUDE.md`. The scripts that
read that section don't know about Markdown code blocks, so an example that
appears inside a fenced block counts as the real thing. mstack's own
`AGENTS.md` documents the "no tools" escape hatch with exactly such an example
(`AGENTS.md:148-152`). The effect: in any shell where `shellcheck` is not on
PATH (omp's built-in `bash` on this laptop is one), the health gate finds no
tools, reads the example as the repo declaring it has none, and returns
`VERDICT:NONE-DECLARED`, a passing verdict, without running anything. The
outcome: only lines outside fenced code count as health-stack configuration,
so documenting the format can never change what the gate does.

**What changes in the code:** one shared reader in `lib.sh` returns the lines
of a guidance file's real `## Health Stack` section, skipping fenced code. The
"no tools" check, the per-category command lookup in `health-check.sh`, and
the "section already present" test in `init.sh` all use it instead of their
own fence-blind `awk`/`grep`.

## Requirements

Measured 2026-12-13.

| Case | Command | Result today |
|---|---|---|
| mstack checkout, omp built-in `bash` (no `shellcheck` on PATH) | `PLAN_ID=073 bash skills/mstack-run/scripts/health-check.sh run` | `VERDICT:NONE-DECLARED`, `COMPOSITE:n/a`, rc 0 |
| same checkout, Git Bash (`shellcheck` found) | same | `VERDICT:PASS`, `COMPOSITE:7.0` |
| fixture: `AGENTS.md` holds only a fenced block with `## Health Stack` / `- none: example`; `shellcheck` removed from PATH | `health-check.sh run` | `warn: … repo declares '- none:' …`, `VERDICT:NONE-DECLARED`, rc 0 |
| fixture: `AGENTS.md` holds only a fenced block with `## Health Stack` / `- test: echo EXAMPLE-RAN; exit 1` | `health-check.sh detect` | `test:echo EXAMPLE-RAN; exit 1` (the example would be run as the test command) |

Three readers share the flaw:

- `guidance_declares_none` (`health-check.sh:174-186`): fail-open, the
  first row above.
- `configured_cmd` (`health-check.sh:148-165`): runs an example command as a
  real one (fourth row).
- `init.sh:66` greps `## Health Stack` anywhere in the file, so a fenced
  example (or a `### Health Stack` heading) makes it skip appending the real
  section and report "already has Health Stack section".

Acceptance criteria:

- [ ] A `## Health Stack` heading counts only outside fenced code. Entries
  count only when they are outside fenced code and inside a real section.
- [ ] A fence opens on a line starting with up to 3 spaces then ```` ``` ````
  or `~~~` (an info string may follow), and closes on a line made only of the
  same character, at least as long as the opening run (CommonMark's rule). An
  unclosed fence runs to end of file, so nothing after it counts.
- [ ] CRLF guidance files behave the same as LF.
- [ ] Real, unfenced sections keep working exactly as today, including
  `- none:` and per-category commands, and the existing fixtures in
  `waiver/fixture.sh` and the health smokes keep passing unchanged.
- [ ] In the mstack checkout with `shellcheck` absent from PATH, `run`
  returns `VERDICT:NO-TOOLS` (exit 31), not `NONE-DECLARED`.
- [ ] `init.sh` appends a real section to a guidance file whose only
  `## Health Stack` heading is fenced.
- [ ] No new per-line or per-category process launches beyond today's: one
  awk per guidance file per reader call, as now (Git Bash launch cost).

## Design

One fence-aware reader in `lib.sh`, next to `guidance_files`:

```bash
# health_stack_lines <file> [--heading]: print the lines of the file's real
# `## Health Stack` section (heading and fenced code excluded). With
# --heading, print `yes` when a real heading exists, even if the section is
# empty. Prints nothing when the file has no such heading outside fenced code.
health_stack_lines() {
  awk -v heading="${2:-}" '
    { sub(/\r$/, "") }
    fence == "" {
      if (match($0, /^ {0,3}(```+|~~~+)/)) {
        fence = substr($0, RSTART, RLENGTH); sub(/^ +/, "", fence); next
      }
    }
    fence != "" {
      t = $0; sub(/^ {0,3}/, "", t); sub(/[ \t]+$/, "", t)
      c = substr(fence, 1, 1)
      run = t; gsub("[^" c "]", "", run)
      if (substr(t, 1, 1) == c && run == t && length(t) >= length(fence)) fence = ""
      next
    }
    /^## Health Stack[ \t]*$/ {
      if (heading == "--heading") { print "yes"; exit }
      in_section = 1; next
    }
    /^## / && in_section { exit }
    in_section { print }
  ' "$1"
}
```

The closing test: after stripping up to 3 leading spaces and trailing
whitespace, the line is made only of the opening fence character and is at
least as long as the opening run. An info string after the opening fence
(```` ```markdown ````) is allowed; anything after a closing run keeps the
fence open, as in CommonMark.

- `guidance_declares_none` pipes `health_stack_lines "$doc"` into the
  existing `/^- *none:/` test.
- `configured_cmd` pipes `health_stack_lines "$doc"` into the existing
  `^- *<cat>:` extraction.
- `init.sh:66` replaces the `grep -q` with
  `[ -n "$(health_stack_lines "$guidance_file" --heading)" ]`. One fence
  parser, no second copy.
- `health-check.sh` and `init.sh` (line 7) already source `lib.sh`.
- The heading match tightens from prefix (`/^## Health Stack/`) to the whole
  line, so `## Health Stack Notes` no longer opens the section. This is a
  deliberate narrowing; note it in the CHANGELOG.

**Files expected to change:**

- `skills/mstack-run/scripts/lib.sh` (new `health_stack_lines`)
- `skills/mstack-run/scripts/health-check.sh` (`configured_cmd`,
  `guidance_declares_none`)
- `skills/mstack-run/scripts/init.sh` (heading test)
- `skills/mstack-run/scripts/health-score-smoke.sh` (fence cases)
- `skills/mstack-run/scripts/install-paths-smoke.sh` (init case)
- `CHANGELOG.md`

**Out of scope:** indented (4-space) code blocks and HTML comments, which are
still read; rewording mstack's own `AGENTS.md` example (it is the regression
fixture for this bug and stays as is); any change to how `.mstack/config.json`
or `HEALTH_COMMAND_*` are read.

## Tasks

1. Write the fixture cases first in `health-score-smoke.sh` (it has the
   fixture repo and `write_config` helpers) and run them against today's
   scripts; record the failing output in the evidence directory:
   - fenced `- none:` only, `shellcheck` stripped from PATH: expect
     `VERDICT:NO-TOOLS`, rc 31;
   - fenced `- test: …` only: `detect` must not print a `test:` line;
   - fenced example followed by a real section with `- test: true`: `detect`
     prints `test:true`;
   - `~~~` fence and a 4-backtick fence containing a 3-backtick line;
   - unclosed fence before a real-looking section: nothing read;
   - CRLF copy of the real-section fixture: same result as LF;
   - `## Health Stack Notes` heading: not a section.
2. Add `health_stack_lines` (and the heading check) to `lib.sh`.
3. Switch `guidance_declares_none`, `configured_cmd` and `init.sh` to it.
4. Add an `init.sh` case to `install-paths-smoke.sh` (the suite that runs
   `init.sh`): a guidance file whose only `## Health Stack` is fenced gets
   the real section appended, and a file with a real section is left alone.
5. `CHANGELOG.md`: one line under Unreleased, Fixed.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/health-score-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/rule-toggle-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/install-paths-smoke.sh`
- [cmd] `test "$(grep -c 'health_stack_lines' skills/mstack-run/scripts/health-check.sh)" -ge 2`
- [cmd] `! grep -n 'grep -q "## Health Stack"' skills/mstack-run/scripts/init.sh`
- [cmd] `test "$(grep -c '/\^## Health Stack/' skills/mstack-run/scripts/health-check.sh)" = 0`
- [assert] `env PATH="$(command -v shellcheck >/dev/null && printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$(dirname "$(command -v shellcheck)")" | paste -sd: - || printf '%s' "$PATH")" PLAN_ID=109 bash skills/mstack-run/scripts/health-check.sh run 2>/dev/null | grep -x 'VERDICT:NO-TOOLS'` (mstack's own guidance, `shellcheck` hidden: the fenced `- none:` example must not count)
- [manual] From omp's built-in `bash` in the mstack checkout (the shell where
  it fails today), `PLAN_ID=109 bash skills/mstack-run/scripts/health-check.sh run`
  prints `VERDICT:NO-TOOLS` and exits 31; from Git Bash it still prints
  `VERDICT:PASS`.
- [manual] Run `waiver-smoke.sh` under WSL (it stops early under Git Bash at
  its existing `file:///tmp` shallow clone).
