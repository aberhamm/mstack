---
id: 109
title: health stack parsing ignores fenced examples
status: pending
blocked-by: []
priority:
goal: health-stack-parsing-ignores-fenced-examples
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-12-13
reviewed: true
qa: automated
reviews:
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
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
  same character, at least as long as the opening run, indented at most 3
  spaces (CommonMark's rule). A backtick run with another backtick later on
  the same line is inline code, not a fence. An unclosed fence runs to end of
  file, so nothing after it counts.
- [ ] The reader works under gawk, mawk, BWK awk and busybox awk: no `{m,n}`
  interval expressions (mawk 1.3.4 20240123 panics on
  `^ {0,3}(```+|~~~+)`; older mawk lacks intervals entirely).
- [ ] CRLF guidance files behave the same as LF.
- [ ] Real, unfenced sections keep working exactly as today, including
  `- none:` and per-category commands, and the existing fixtures in
  `waiver/fixture.sh` and the health smokes keep passing unchanged.
- [ ] mstack's own `AGENTS.md` and `CLAUDE.md`, copied into a repo with no
  `*.sh` files (so nothing is auto-detected), make `run` return
  `VERDICT:NO-TOOLS` (exit 31), not `NONE-DECLARED`.
- [ ] `init.sh` appends a real section to a guidance file whose only
  `## Health Stack` heading is fenced.
- [ ] No new per-line or per-category process launches beyond today's: one
  awk per guidance file per reader call, as now (Git Bash launch cost). The
  readers match the section's lines in bash, not with a second awk.

## Design

One fence-aware reader in `lib.sh`, next to `guidance_files`:

```bash
# health_stack_lines <file> [--heading]: print the lines of the file's real
# `## Health Stack` section (heading and fenced code excluded). With
# --heading, print `yes` when a real heading exists, even if the section is
# empty. Prints nothing when the file has no such heading outside fenced code.
health_stack_lines() {
  awk -v heading="${2:-}" '
    function indent(s) { match(s, /^ */); return RLENGTH }
    { sub(/\r$/, "") }
    fence == "" && indent($0) <= 3 && match($0, /^ *(```+|~~~+)/) {
      f = substr($0, RSTART, RLENGTH); sub(/^ +/, "", f)
      if (substr(f, 1, 1) != "`" || index(substr($0, RSTART + RLENGTH), "`") == 0) { fence = f; next }
    }
    fence != "" {
      if (indent($0) <= 3) {
        t = $0; sub(/^ +/, "", t); sub(/[ \t]+$/, "", t)
        c = substr(fence, 1, 1); run = t; gsub("[^" c "]", "", run)
        if (t != "" && run == t && length(t) >= length(fence)) fence = ""
      }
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

The closing test: on a line indented at most 3 spaces, after stripping the
indent and trailing whitespace, the line is made only of the opening fence
character and is at least as long as the opening run. An info string after
the opening fence (```` ```markdown ````) is allowed, except that a backtick
run followed later by another backtick is inline code and opens nothing.
Anything after a closing run keeps the fence open, as in CommonMark. The
indent is measured with `match(s, /^ */)` and compared in awk, because mawk
1.3.4 panics on an interval inside a group and older mawk has no intervals.
This version was run against 15 fence fixtures under Git Bash gawk 5.0.0,
WSL gawk, original-awk 2023-11-27, busybox 1.36.1 awk and mawk 1.3.4
20240123 (all correct).

- `guidance_declares_none` captures `section="$(health_stack_lines "$doc")"`
  and tests `re=$'(^|\n)- *none:'; [[ $section =~ $re ]]`. No second awk.
- `configured_cmd` reads `health_stack_lines "$doc"` line by line and, at the
  first line matching `[[ $line =~ ^-\ *$cat:\ *(.*)$ ]]`, prints
  `${BASH_REMATCH[1]}` and returns if it is non-empty, otherwise `break`s to
  the next guidance file (today's first-match-per-file, skip-empty behavior).
  No second awk. (`-   test:   npm test -- --ci` gives `npm test -- --ci`;
  `- test:` with no value in `AGENTS.md` falls through to `CLAUDE.md`.)
- In `guidance_declares_none`, `- none:` with no value still counts and
  `text - none: inline` does not.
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
   - fenced `- none:` only (the fixture has no `*.sh`, so leave PATH alone
     and keep jq): expect `VERDICT:NO-TOOLS`, rc 31;
   - fenced `- test: …` only: `detect` must not print a `test:` line;
   - fenced example followed by a real section with `- test: true`: `detect`
     prints `test:true`;
   - `~~~` fence and a 4-backtick fence containing a 3-backtick line;
   - unclosed fence before a real-looking section: nothing read;
   - CRLF copy of the real-section fixture: same result as LF;
   - `## Health Stack Notes` heading: not a section;
   - a line starting with inline code (```` ```inline``` text ````) before a
     real section: `- lint:` after it is still read;
   - a real section containing a fence with `## Other` and `- none: X`
     inside: the section does not end there, `none` does not count, and a
     `- test:` after the closing fence is read;
   - a closing fence indented 1-3 spaces closes the block;
   - a closing run followed by text (```` ``` trailing ````) keeps the block
     open;
   - ```` ``` ```` indented 4 spaces is not a fence;
   - an empty real section: `health_stack_lines <file> --heading` prints
     `yes`;
   - `- test:` with no value in `AGENTS.md` and `- test: true` in `CLAUDE.md`:
     `detect` prints `test:true`.
2. Add `health_stack_lines` (and the heading check) to `lib.sh`.
3. Switch `guidance_declares_none`, `configured_cmd` and `init.sh` to it.
4. Add an `init.sh` case to `install-paths-smoke.sh` (the suite that runs
   `init.sh`). `init.sh` appends only when `detect` prints something
   (`init.sh:68-69`), so the fixture repo needs a marker that is always
   detected, such as `: > go.mod` (gives `test:go test ./...`). Call
   `bootstrap --with-agent-docs` (the existing call at
   `install-paths-smoke.sh:165` omits the flag). Assert: a guidance file
   whose only `## Health Stack` is fenced gets a real section appended, and
   that section does not contain the fenced example's command; a file with a
   real section is left alone.
5. `CHANGELOG.md`: one line under Unreleased, Fixed.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/health-score-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/rule-toggle-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/install-paths-smoke.sh`
- [cmd] `test "$(grep -c 'health_stack_lines' skills/mstack-run/scripts/health-check.sh)" -ge 2`
- [cmd] `! grep -n 'grep -q "## Health Stack"' skills/mstack-run/scripts/init.sh`
- [cmd] `test "$(grep -c '/\^## Health Stack/' skills/mstack-run/scripts/health-check.sh)" = 0`
- [cmd] `s="$PWD/skills/mstack-run/scripts/health-check.sh"; d=$(mktemp -d) && git -C "$d" init -q && cp AGENTS.md CLAUDE.md "$d/" && (cd "$d" && bash "$s" run 2>/dev/null) | grep -x 'VERDICT:NO-TOOLS'` (mstack's own guidance in a repo with no `*.sh` files, so nothing is auto-detected and PATH is untouched: the fenced `- none:` example must not count)
- [manual] From omp's built-in `bash` in the mstack checkout (the shell where
  it fails today), `PLAN_ID=109 bash skills/mstack-run/scripts/health-check.sh run`
  prints `VERDICT:NO-TOOLS` and exits 31; from Git Bash it still prints
  `VERDICT:PASS`.
- [manual] Run `waiver-smoke.sh` under WSL (it stops early under Git Bash at
  its existing `file:///tmp` shallow clone).
- [manual] Under WSL, run the Task 1 fence fixtures with `awk` pointing at
  `mawk` (`d=$(mktemp -d); ln -s "$(command -v mawk)" "$d/awk";
  PATH="$d:$PATH" bash skills/mstack-run/scripts/health-score-smoke.sh`).

## Eng Review (2026-12-13)

First pass (Claude Opus 5.5, plan-eng-review): changes required. The
diagnosis was confirmed by reproducing all three effects. Six findings, all
applied in this revision:

1. The reader's `^ {0,3}(```+|~~~+)` panics mawk 1.3.4 (Debian/Ubuntu default
   awk); replaced with an interval-free version tested under five awks, plus
   an acceptance line and a WSL mawk check.
2. The `[assert]` hid `shellcheck`'s directory, which also holds `jq` on the
   Windows laptop, so it failed after the fix; it now copies the guidance
   into a repo with no `*.sh` files. Task 1's first fixture likewise leaves
   PATH alone.
3. Piping the reader into a second awk broke the one-awk criterion; the
   readers now match lines in bash.
4. A line starting with inline code opened a fence that never closed; the
   reader now treats a backtick run with a later backtick as inline code.
5. Task 1 gained five fixtures the design depends on.
6. Task 4 names the always-detected marker, the `--with-agent-docs` flag and
   the "fenced command not appended" assertion.

Second pass (Claude Opus 5.5, plan-eng-review): approved with changes. All
six first-pass fixes confirmed: the reader gave byte-identical output on 22
fence fixtures under Git Bash gawk 5.0.0, WSL gawk 5.2.1, mawk 1.3.4 and
original-awk; the patched copy passed `health-score-smoke.sh`,
`result-gate-smoke.sh`, `waiver-smoke.sh` (WSL mawk) and the `init.sh`
end-to-end case. Two findings, both applied in this revision:

1. (P2) The revised `configured_cmd` returned at the first match even when
   empty, so `- test:` with no value in `AGENTS.md` hid `CLAUDE.md`'s
   command, breaking "real sections keep working exactly as today"
   (reproduced). It now skips an empty value to the next file; Task 1 gained
   the fixture.
2. (P3) The NO-TOOLS check passes on grep's exit status and has a `|` inside
   its command, so it is a `[cmd]`, not an `[assert]`.

Verdict: approved.
