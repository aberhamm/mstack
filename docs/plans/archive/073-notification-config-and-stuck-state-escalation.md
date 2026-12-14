---
id: 073
title: Notification config and stuck-state escalation
status: done
blocked-by: []
priority: 31
goal: audit-remediation-roadmap
allows-migrations: false
needs-review: none
review-required: eng
created: 2026-07-30
qa: automated
reviews:
  - type=eng verdict=approved date=2026-07-30 by=mstack-plan-doctor
  - type=eng verdict=approved date=2026-12-13 by=plan-eng-review
---

## Plain-English Summary

An autonomous `/mstack-run` loop is meant to run while the operator is away.
Today the only notification it can send is the one nobody needs: "backlog
clear" at the end, and even that fires only if a notification MCP tool
happens to be in the skill's `allowed-tools`, which ships as `Bash Read
Write Edit Glob Grep Agent`, so in practice it never fires. When a plan
fails, a plan is blocked on a review or an incomplete spec, the loop bails
at startup, the picker stops on an error, or the scoped run trips an
anomaly, nothing tells the operator. The loop just stops, or keeps going
around a plan that needs a human, and the operator finds out when they come
back. The outcome: the operator configures one notification command once,
and every stuck state sends a one-line message naming the plan, the reason
and the command that fixes it. An unconfigured repo behaves exactly as
today, and a broken notification command never stops or slows the loop
beyond a bounded wait.

**What changes in the code:** `config.sh` gains a `notify` section
(`notify.tool`, `notify.on`) in `DEFAULT_CONFIG`, validates `notify.on` in
`cmd_set`, and writes string values through `jq --arg` so a command
containing quotes can be stored. A new `skills/mstack-run/scripts/notify.sh
<event> <message>` reads that config and either runs the shell command with
the message as one argument or tells the agent which MCP tool to call. A
new section in `skills/mstack-run/SKILL.md` states the rule once, and each
stuck-state site (Step 1 bails, Step 2 picker errors, the four blocked
gates, Step 7b, the Step 7c2 anomaly, the Step 8 completion notification)
calls `notify.sh`. `skills/mstack-config/SKILL.md` documents the keys.

## Requirements

Who hits it: every operator who leaves an mstack-run goal loop unattended.
Measured 2026-12-13 in a throwaway clone of this repository (HEAD
`57bcf7a`), Git Bash, jq present, run inside a fresh `git init` repo with
no `.mstack/config.json`:

| Probe | Today |
|---|---|
| `config.sh get notify.on` | no output, rc 2 |
| `config.sh get notify.tool` | no output, rc 2 |
| `config.sh set notify.on bogus` | `set notify.on = bogus`, rc 0 (no validation) |
| `config.sh set notify.tool 'osascript -e "display notification"'` | `jq: error: syntax error, unexpected IDENT ... .notify.tool = "osascript -e "display notification""`, rc 3 |
| `skills/mstack-run/scripts/notify.sh` | does not exist |

The `set` failure is a general `cmd_set` defect: string values are spliced
into the jq program as `"$value"`, so any value holding a double quote is a
jq syntax error. A notification command is the first config value likely to
contain one.

The original design built the shell call as `<command> "<message>"` in the
agent's Bash command. Plan titles contain double quotes today (`Scope plan
execution by ID instead of "all pending"`, `Never emit a bare plan ID ...
"ID: Title"`), and titles and reasons can contain `$` or backticks, so that
composition breaks or expands the message. The message is therefore passed
through `notify.sh` as a single positional argument, using the single-quoted
heredoc idiom the Paperclip section already uses for free text.

Where the loop stops or parks a plan without telling anyone (current
`skills/mstack-run/SKILL.md`):

- Step 1 "Bail checks" (not on the default branch, linked checkout) and the
  "Enforcement-hook guard" bail.
- Step 2 picker exits 11, 12, 13, 14, 21 and any unexpected code: each
  prints `[mstack] ERROR: $PICKER_STDERR` and exits.
- Blocked gates, each of which prints a block line naming its remediation
  command: Step 3b readiness (`Run /mstack-plan-doctor ${PLAN_ID} to fix.`),
  "JIT seam re-validation", the "Approved-but-uncommitted gate", and the
  Step 7a review gate (`blocked (review gate open: <type>)`).
- Step 7b failure commit (prints `[mstack] └─ FAILED: <reason>`).
- Step 7c2 anomaly (`handoff.sh write-anomaly` prints `[mstack] ANOMALY:
  <type> — <reason>` and `To resume: resume from handoff anomaly-<type>`).
- Step 8 "Completion notification", the only notifier, gated on a tool being
  in `allowed-tools`.

Acceptance criteria:

- [ ] `config.sh get notify.on` in a repo with no config prints
      `failed,blocked,anomaly,bail,clear`, rc 0.
- [ ] `config.sh get notify.tool` in a repo with no config prints nothing
      and exits 2 (unconfigured).
- [ ] `config.sh set notify.on <value>` accepts a comma-separated list drawn
      from `failed`, `blocked`, `anomaly`, `bail`, `clear`, or the single
      word `none`; any other value, including an empty list item, dies
      nonzero and leaves `config.json` unchanged.
- [ ] `config.sh set notify.tool 'osascript -e "display notification"'`
      succeeds, and `config.sh get notify.tool` prints the value verbatim.
- [ ] `config.sh set` still writes `true`/`false` as JSON booleans and
      digit-only values as numbers (`commit.trailer false` stores `false`,
      `health.weights.test 30` stores `30`, not strings).
- [ ] `notify.sh <event> <message>` with `notify.tool` unset prints nothing,
      runs nothing and exits 0.
- [ ] `notify.sh <event> <message>` with `<event>` not in `notify.on` (or
      `notify.on` set to `none`) prints nothing, runs nothing and exits 0.
- [ ] With a shell `notify.tool`, `notify.sh` runs it once with
      `[mstack] <event>: <message>` appended as a single final argument;
      a message containing `"`, `$HOME` and a backtick arrives byte for byte,
      unexpanded.
- [ ] A shell `notify.tool` that exits nonzero (or exceeds 30 seconds where
      a `timeout` command exists) makes `notify.sh` print one
      `[mstack] notify: <event> notification failed (rc N); continuing`
      line to stderr and exit 0. No retry.
- [ ] With an `mcp__`-prefixed `notify.tool`, `notify.sh` runs nothing,
      prints `NOTIFY_MCP:<tool>` and then the exact
      `[mstack] <event>: <message>` line on stdout, and exits 0.
- [ ] An event name outside the five makes `notify.sh` exit nonzero with a
      usage line (a typo at a call site is caught by its own smoke case,
      not silently dropped).
- [ ] `skills/mstack-run/SKILL.md` calls `notify.sh` at each site in the
      Design table with the event shown there, and the Step 8 completion
      notification no longer mentions `allowed-tools`.
- [ ] Each message carries the plan as `NNN: Title` when the site has a plan
      in hand, the reason, and the remediation command the site already
      prints; Step 7b's message adds the recovery step from "Recovery from a
      failed iteration's commit".
- [ ] When `notify.sh` prints `NOTIFY_MCP:`, SKILL.md tells the agent to call
      that tool with the printed line if the harness exposes it, and
      otherwise print one diagnostic line and continue; an MCP error never
      fails, blocks or retries the iteration.
- [ ] `skills/mstack-config/SKILL.md` documents `notify.tool` (both forms,
      the final-argument contract, the harness permission an MCP tool needs
      for unattended runs) and `notify.on` (values, default, `none`).
- [ ] `CHANGELOG.md` records the feature under Unreleased, Added.

## Design

**Config.** `DEFAULT_CONFIG` gains
`"notify": { "tool": "", "on": "failed,blocked,anomaly,bail,clear" }`.
Both keys are two levels deep; mstack-run's harness preflight already
requires jq, so `json_get` reads them with jq. An empty `tool` reads as
empty, `cmd_get` falls back to the default (also empty) and exits 2, which
`notify.sh` treats as unconfigured. In `cmd_set`:

- a `notify.on` case: split on commas; every item must be one of the five
  events, or the whole value must be `none`; otherwise `die` listing the
  allowed values. Validation runs before `cmd_init`, so a rejected value
  writes nothing (matches the existing cases).
- `notify.tool`: free-form, no validation.
- the string branch of the type switch becomes
  `jq --arg v "$value" "$jq_path = \$v"`; the boolean and number branches
  are unchanged.

To turn notifications off, `set notify.on none`; `set` refuses an empty
value, so clearing `notify.tool` means editing `config.json` or `reset`.

**`notify.sh <event> <message>`.** New script beside `config.sh`, sourcing
`lib.sh` for `die`/`warn`:

1. `<event>` must be `failed|blocked|anomaly|bail|clear`, else usage `die`.
2. `tool="$(bash "$SCRIPT_DIR/config.sh" get notify.tool)"`; rc nonzero or
   empty → exit 0 silently.
3. `on="$(bash "$SCRIPT_DIR/config.sh" get notify.on)"`; `<event>` not an
   item of the comma list → exit 0 silently.
4. `line="[mstack] $event: $message"`.
5. `tool` starts with `mcp__` → print `NOTIFY_MCP:$tool` and `$line`, exit 0.
6. Otherwise run `sh -c "$tool \"\$1\"" mstack-notify "$line"`, stdin from
   `/dev/null`, stdout and stderr to stderr, prefixed with `timeout 30` when
   `command -v timeout` succeeds (Git Bash and Linux have it; stock macOS
   does not, and there the call is unbounded). The message reaches the
   command as `$1`, never as shell text, so quotes, `$` and backticks are
   inert. Nonzero rc → the one-line stderr diagnostic, exit 0.

The script decides; the agent only acts on `NOTIFY_MCP:`. That keeps the
gating and the escaping testable in a smoke suite and identical under
Claude Code and Codex. The shell form needs no harness permission beyond
Bash; the MCP form needs the tool allowed in the harness's own permission
settings for an unattended run (the skill's `allowed-tools` does not grant
MCP tools and is not edited).

**SKILL.md: one rule, many call sites.** A new `## Stuck-state
notifications` section, placed after "Optional Paperclip lifecycle
reporting", states: the call form (the message read from a single-quoted
heredoc into a variable, then `bash "$SKILL_DIR/scripts/notify.sh" <event>
"$MSTACK_NOTIFY_MESSAGE"`, as the Paperclip section does for free text);
the message content (the line the site already prints, which carries
`${PLAN_ID}: <title>`, the reason and the remediation command; no new
wording at blocked sites); the `NOTIFY_MCP:` handling; and the never-fail
rule (a notification never changes the outcome, the commit, the checkpoint
or the Step 8 signal, and is never retried). Each site then gets one
sentence or one code line referring to that section:

| Site in `skills/mstack-run/SKILL.md` | Event | Message |
|---|---|---|
| Step 1 "Bail checks": not on default branch, linked checkout | `bail` | the `BAIL:` line |
| Step 1 "Enforcement-hook guard" bail | `bail` | the `[mstack] BAIL:` block |
| Step 2 picker `case`: exit 12 | `blocked` | `$PICKER_STDERR` |
| Step 2 picker `case`: exits 11, 13, 14, 21, `*` | `bail` | `$PICKER_STDERR` or the unexpected-code line |
| Step 3b readiness block | `blocked` | its printed block line |
| "JIT seam re-validation" block | `blocked` | its printed block line |
| "Approved-but-uncommitted gate" block | `blocked` | its printed block line |
| Step 7a review-gate-open block | `blocked` | its printed block line |
| Step 7b, after the failure commit | `failed` | `${PLAN_ID}: <title> — failed (<failed-reason>). To retry, set status: pending in <plan path> and re-run.` |
| Step 7c2, after `handoff.sh write-anomaly`, before `exit 1` | `anomaly` | `${PLAN_ID}: <title>`, the ANOMALY line and its `To resume:` line |
| Step 8 "Completion notification" | `clear` | `mstack-run: backlog clear. N plans done this session. Run /mstack-changelog to see what shipped.` (unchanged text) |

Deliberately not notified:

- The Step 1 "not a git repo" bail: there is no repo, so no config.
- The harness preflight `MSTACK_EXECUTION_UNSUPPORTED` stop: it runs before
  jq is confirmed and before any plan state, in a session the operator just
  started.
- The dependency-skip path (`[mstack] └─ SKIPPED: blocked by failed plan`):
  the root failure already sent `failed`; one more message per dependent
  would repeat it down the chain.
- mstack-investigate's exhaustion STOP. It runs inside the delegated worker
  and "Return[s] verdict `FAILED` to the worker"; the parent's Step 7b then
  sends `failed` with the failure reason. A second notifier there would
  double-send in the loop, and a standalone investigate run is attended.
  The original criterion for it is dropped.

**Tests.** A new `skills/mstack-run/scripts/notify-smoke.sh`, each case in a
fresh `git init` temp repo, the configured shell tool writing its arguments
to a marker file inside that repo:

1. Defaults: `get notify.on` prints the five events; `get notify.tool`
   exits 2. Written first; fails today (rc 2).
2. `set notify.on bogus` and `set notify.on failed,,clear` exit nonzero and
   leave `config.json` byte-identical; `set notify.on failed,clear` and
   `set notify.on none` succeed.
3. `set notify.tool 'osascript -e "display notification"'` succeeds and
   `get` returns it verbatim (fails today, jq rc 3).
4. Unconfigured: `notify.sh failed msg` prints nothing, exits 0.
5. Shell tool: the marker holds exactly `[mstack] failed: ` plus a message
   containing `"`, `$HOME` and a backtick.
6. Event filtered by `notify.on failed`: `notify.sh clear msg` runs nothing.
   `notify.on none`: `notify.sh failed msg` runs nothing.
7. Tool `false`: exit 0 and the `notification failed (rc 1)` stderr line.
8. Tool `mcp__x__send`: stdout is `NOTIFY_MCP:mcp__x__send` then the
   `[mstack] blocked: ...` line; no marker.
9. `notify.sh frobnicate msg` exits nonzero.
10. `set commit.trailer false` and `set health.weights.test 30`, then
    `jq -e '.commit.trailer == false and .health.weights.test == 30'`
    on `config.json` succeeds.

Case 6 is the control for case 5: a `notify.sh` that ignores `notify.on`
passes 4, 5, 7 and 8. Case 10 is the control for the `--arg` change: a
`--arg` applied to every value passes case 3 and stores `"false"` and
`"30"`. `rule-toggle-smoke.sh` cannot catch that, because `rule_enabled`
compares the string `false` and accepts either type.

**Files expected to change:**

- `skills/mstack-run/scripts/config.sh`: `DEFAULT_CONFIG` `notify` section;
  `cmd_set` `notify.on` validation and the `--arg` string branch.
- `skills/mstack-run/scripts/notify.sh`: new.
- `skills/mstack-run/scripts/notify-smoke.sh`: new.
- `skills/mstack-run/SKILL.md`: the `## Stuck-state notifications`
  section and the call sites in the Design table; the Step 2 exit-code
  table and the Step 8 "Completion notification" paragraph.
- `skills/mstack-config/SKILL.md`: the validation list under "Available
  commands", the "Default config" block, and a `notify.tool` / `notify.on`
  entry under "Config schema reference".
- `CHANGELOG.md`: Unreleased, Added.

**Out of scope:**

- Any MCP server, dependency, or edit to the skill's `allowed-tools`.
- Retry, queueing, batching or digests of notifications.
- Per-step progress notifications, and notifying on review-gate changes
  beyond the blocked outcome.
- Changing the wording of any existing block, fail, bail or anomaly line.
- mstack-investigate (see Design).
- How the picker tells all-blocked from all-done (plan 054), and how Step 7b
  classifies failures (plan 074); see Eng Review for the hand-off.
- jq-less reads (mstack-run requires jq at preflight).

Testing approach: unit-only

## Tasks

1. Write `notify-smoke.sh` cases 1 and 3; run them against the unchanged
   `config.sh` and record the failure in Implementation Notes.
2. `config.sh`: `notify` in `DEFAULT_CONFIG`, `notify.on` validation, the
   `jq --arg` string branch. Cases 1-3 pass; `rule-toggle-smoke.sh` passes.
3. Write `notify.sh` and smoke cases 4-10. Set both new scripts executable
   in the index (`git update-index --chmod=+x`) so `script-mode-smoke.sh`
   passes.
4. `skills/mstack-run/SKILL.md`: add `## Stuck-state notifications`; wire
   each site in the Design table; rewrite the Step 8 "Completion
   notification" paragraph to `notify.sh clear`.
5. `skills/mstack-config/SKILL.md` and `CHANGELOG.md`.
6. Run Verification from Git Bash.

## Verification

Checks:

- [cmd] `bash skills/mstack-run/scripts/notify-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/rule-toggle-smoke.sh`
- [cmd] `bash skills/mstack-run/scripts/script-mode-smoke.sh`
- [cmd] `bash -n skills/mstack-run/scripts/config.sh && bash -n skills/mstack-run/scripts/notify.sh && bash -n skills/mstack-run/scripts/notify-smoke.sh`
- [cmd] `shellcheck skills/mstack-run/scripts/config.sh skills/mstack-run/scripts/notify.sh skills/mstack-run/scripts/notify-smoke.sh`
- [assert] `grep -oE 'notify\.sh" (failed|blocked|anomaly|bail|clear)' skills/mstack-run/SKILL.md | sort -u | wc -l` output is 5
- [cmd] `! grep -q 'allowed-tools above' skills/mstack-run/SKILL.md`
- [cmd] `grep -q 'notify.tool' skills/mstack-config/SKILL.md && grep -q 'notify.on' skills/mstack-config/SKILL.md`

Failing today (observed 2026-12-13, clone at `57bcf7a`, Git Bash): case 1's
`config.sh get notify.on` prints nothing, rc 2; case 3's `set notify.tool
'osascript -e "display notification"'` fails with a jq compile error, rc 3.

## Eng Review (2026-12-13)

### Decision ledger

No decisions needed: every finding had one clear fix.

Corrections applied (native outside review, no `codex` on this machine;
probes ran in a throwaway clone under Git Bash):

- The plan had no Plain-English Summary and cited `mstack-run/SKILL.md` by
  July line numbers that no longer match (Step 8 clear block, bail branch,
  anomaly line); rewritten to the readiness format with sites named by
  step and heading (High).
- The `allowed-tools` commented MCP example the design kept "as the hint"
  is gone: frontmatter is now `allowed-tools: Bash Read Write Edit Glob
  Grep Agent`. The hint moves to mstack-config's docs as a harness
  permission note (Medium).
- Shell composition `<command> "<message>"` in the agent's Bash call breaks
  on plan titles that already contain double quotes and expands `$` and
  backticks. The message now goes through `notify.sh` as `$1` (High).
- `config.sh set notify.tool` with any double quote fails today with a jq
  compile error (probed, rc 3), so a realistic notification command could
  not be configured. `cmd_set`'s string branch moves to `jq --arg` (High).
- Gating and dispatch were prose at five sites with no test, and the
  verification was a grep count plus a `[manual]` step. They move into
  `notify.sh` with a smoke suite whose first cases fail today (High).
- The mstack-investigate exhaustion notification would double-send:
  investigate runs inside the worker and returns `FAILED`, and Step 7b
  already fires `failed`. Dropped (Medium).
- Missing stuck states added: the Step 2 picker error exits (12 →
  `blocked`, the rest → `bail`), the JIT seam and approved-but-uncommitted
  blocks, and the hook-guard bail. The dependency-skip cascade is
  explicitly excluded to avoid one message per dependent (Medium).
- A failing notify command could hang the loop; the call is bounded by
  `timeout 30` where `timeout` exists (Git Bash has `/usr/bin/timeout`)
  (Low).
- `notify.on none` added so notifications can be turned off through `set`,
  which refuses empty values (Low).
- The jq-less note about plan 066 is removed: mstack-run's preflight exits
  without jq, and 066 is skipped (Low).

Dropped as already landed: nothing. `git log -S notify` on the skills shows
only the initial commit and plan approvals; the Step 8 clear notification
is unchanged since July apart from the lost `allowed-tools` hint.

Overlap:

- Plan 074 (failure taxonomy) rewrites Step 7b after this plan lands
  (priority 32, after 31). This plan owns the `notify.sh failed` call;
  074 owns which branch it sits on: keep it on the branch that writes
  terminal `status: failed` (including cap-reached), skip it on the
  retry-to-`pending` branch, and send `blocked` on the
  environment-`blocked` branch with 074's `blocked-reason:` as the message.
- Plan 054 (picker all-blocked vs all-done) owns the exit code; this plan
  maps exit 12 → `blocked` and exit 10 → `clear`. Until 054 lands, an
  unscoped fully blocked backlog still exits 10 and sends `clear`.
- Plan 075 (stranded-state self-heal) edits Step 1 and the
  `dependency failed` blocked-reason; no shared lines. Its auto-unblock
  writes are not notified.
- Plans 064, 068, 103, 045: no shared files or sections. 064 edits
  `lib.sh`'s two-level `json_get` awk path, which jq makes unreachable
  here.

Checked with no finding: `rule-toggle-smoke.sh` sets only `true`/`false`,
which take the boolean branch the `--arg` change leaves alone;
`handoff.sh write-anomaly` already prints the
resume command the anomaly message reuses; every blocked site already
prints `${PLAN_ID}: <title>` and its remediation command.

Approval readiness: PASS.

### What already exists

- `handoff.sh write-anomaly` prints the ANOMALY line and
  `To resume: resume from handoff anomaly-<type>`.
- The Paperclip section's single-quoted heredoc idiom for passing free text
  to a script without shell expansion.
- `plan_label` in `lib.sh` for `NNN: Title`.
- `rule-toggle-smoke.sh` case 9 exercises `config.sh set` on rule keys.

## Implementation Notes

`config.sh` gains a default `notify` section (`tool: ""`,
`on: failed,blocked,anomaly,bail,clear`), validates `notify.on` before
writing, and stores strings with `jq --arg`; before the fix,
`set notify.tool 'osascript -e "display notification"'` failed with a jq
syntax error and `get notify.on` returned rc 2. The new `notify.sh` is a
no-op when unconfigured or filtered, prints `NOTIFY_MCP:<tool>` for MCP
tools, and otherwise runs `sh -c "$tool \"\$1\""` with the message as one
argument, stdin closed and a 30 s limit, always exiting 0 except on an
unknown event. It probes `timeout --version` rather than `command -v
timeout`, because a Windows-launched `Git/usr/bin/bash.exe` resolves
`System32\timeout.exe`. mstack-run SKILL.md calls it at every Design-table
site; the linked-checkout bail notifies from the primary checkout (the
worktree's gitignored `.mstack/` has no `notify.tool`), and the Step 7c2
anomaly message takes its label from `plan_label`. `disable=SC1091`
directives were added to the `source lib.sh` lines so the plan's standalone
shellcheck check passes. Health gate PASS 7.0 (Git Bash); 8/8 verification
checks passed. The independent reviewer found two medium SKILL.md issues
(the bail and 7c2 messages above), fixed and probed before commit.

**Commit:** 446f21a - feat(notify): optional notifications for stuck plan states
