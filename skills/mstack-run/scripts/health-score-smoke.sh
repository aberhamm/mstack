#!/usr/bin/env bash
# Smoke test for health-check.sh scoring (plan 065).
#
# THE INVARIANT UNDER TEST: every category the gate DETECTS and RUNS must reach
# the composite, and the weights it scores against must be the weights the
# config advertises. A category that runs but is not scored is worse than one
# that never ran: the gate reports a number, the number looks fine, and the
# failing suite is invisible.
#
# Central fixture: the audit-reproduced defect. `cmd_detect` emitted `e2e`,
# `cmd_run` executed it, and then the score-assignment `case` had no `e2e)`
# branch — so a failing Playwright suite next to one passing lint produced
# `VERDICT:PASS COMPOSITE:10.0`. Meanwhile `config.sh` DEFAULT_CONFIG shipped
# `"e2e": 20`, advertising a weight nothing consumed, and health-check.sh
# carried a SECOND, divergent weight set as `|| echo N` literals
# (25/20/30/15/10, no e2e) that would silently score a repo against different
# numbers than its own config declared.
#
# Case 1 is that exact escape and is the case that must fail before the fix
# exists. Case 3 is its mirror and the one that keeps the fix honest: a repo
# with NO e2e framework must not be dragged down by an e2e weight it never
# used. Fixing the first by always charging the weight would be a regression
# for every non-e2e repo, and nothing else in the suite would notice.
#
# jq is required: the fixture writes 3-level config paths, and the assertions
# read the persisted history JSON.
#
# Usage: bash skills/mstack-run/scripts/health-score-smoke.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HC="$SCRIPT_DIR/health-check.sh"
# shellcheck source=skills/mstack-run/scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

CLEAN=()
cleanup() { [ "${#CLEAN[@]}" -gt 0 ] && rm -rf "${CLEAN[@]}"; }
trap cleanup EXIT
PASSED=0
fail() { echo "[health-score-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[health-score-smoke] ok: $*"; }

[ -f "$HC" ] || fail "health-check.sh does not exist"

# jq is required to build the fixture config and read persisted history. A
# missing dependency must fail rather than turn a green suite into no evidence.
command -v jq >/dev/null 2>&1 \
  || fail "jq not found. NOTHING WAS VERIFIED."

TMP="$(mktemp -d "${TMPDIR:-/tmp}/health-score-smoke-XXXXXX")"
CLEAN+=("$TMP")

# --- Fixture repo -----------------------------------------------------------
# Deliberately EMPTY of anything auto-detectable: no tsconfig.json, no
# package.json, no pyproject.toml, no `tests/`, no `*.sh`. Every category that
# runs in this fixture is one the config explicitly asked for, so a composite
# can be predicted exactly instead of depending on what happens to be installed
# on the machine running the suite.
mkdir -p "$TMP/.mstack"
( cd "$TMP" && git init -q && git config user.email s@e.com && git config user.name s )

# Build .mstack/config.json from a jq spec. Commands are author-written shell
# evaluated by the gate, which is exactly how a real repo configures them.
# jq, never string interpolation: quotes in commands must remain valid JSON.
# The gate's snapshot read is fail-closed, and the category assertions below
# prove these values were consumed rather than replaced with defaults.
DEFAULT_WEIGHTS='{"typecheck":20,"lint":15,"test":25,"e2e":20,"deadcode":10,"shell":10}'
WEIGHTS="$DEFAULT_WEIGHTS"

write_config() {
  # args: cat=command ... ; weights come from $WEIGHTS. Encode the complete
  # fixture in one jq process: process startup dominates execution under Git
  # Bash on Windows, so one jq per field would obscure the gate's own cost.
  jq -n --argjson w "$WEIGHTS" --args '
    ($ARGS.positional
      | map(capture("^(?<key>[^=]+)=(?<value>.*)$"))
      | map({key: .key, value: .value})
      | from_entries) as $commands
    | {health:{commands:$commands, weights:$w}}
  ' "$@" > "$TMP/.mstack/config.json" \
    || fail "could not write fixture config"
  # The following detect/run assertion consumes this file through the same
  # health-snapshot path as production; avoid a separate config.sh process per
  # field, which would recreate the Windows process-startup regression this
  # suite guards against.
}

# Commands, as literal shell. `true` scores lint 10 (exit 0, empty output).
PASS_CMD='true'
E2E_FAIL='sh -c "echo 0 pass 5 fail; exit 1"'      # score 0  (0% passing)
E2E_PART='sh -c "echo 9 pass 1 fail; exit 1"'      # score 4  (90% passing)

run_hc()  { ( cd "$TMP" && bash "$HC" run 2>/dev/null ); }
field()   { printf '%s\n' "$1" | grep "^$2:" | head -1 | cut -d: -f2-; }
# COMPOSITE as a scaled integer (9.4 -> 94) so assertions can use ranges
# instead of pinning a value that integer-division rounding owns.
scaled()  { local c; c="$(field "$1" COMPOSITE)"; echo $(( ${c%.*} * 10 + ${c#*.} )); }

# Guard the fixture itself. If this machine has some tool that auto-detects
# into an extra category, every composite below is measuring something other
# than what it claims, and a wrong-for-the-right-reason pass is the failure
# mode this whole file exists to prevent.
assert_detected() {
  local want="$1" got
  got="$( cd "$TMP" && bash "$HC" detect | cut -d: -f1 | sort | tr '\n' ' ' )"
  got="${got% }"
  [ "$got" = "$want" ] || fail "fixture drift: expected detected categories '$want', got '$got'"
}

# --- 1. THE REAL ESCAPE: a failing e2e suite must not yield PASS -----------
# Pre-fix this printed VERDICT:PASS COMPOSITE:10.0 FAILURES:e2e — the failure
# was named in a field nothing read, and the verdict said ship it.
write_config "lint=$PASS_CMD" "e2e=$E2E_FAIL"
assert_detected "e2e lint"
out="$(run_hc)"
[ "$(field "$out" VERDICT)" = "FAIL" ] \
  || fail "a failing e2e suite must FAIL the gate, got: $out"
[ "$(field "$out" E2E)" = "0" ] \
  || fail "a 0%-passing e2e suite must score 0, got E2E:$(field "$out" E2E)"
grep -q 'FAILURES:.*e2e' <<< "$out" \
  || fail "e2e must appear in FAILURES: $out"
ok "a failing e2e suite scores 0 and forces VERDICT:FAIL (composite $(field "$out" COMPOSITE))"

# The composite must actually MOVE. Asserting only the verdict would pass on an
# implementation that hard-codes FAIL whenever e2e is present.
[ "$(scaled "$out")" -lt 70 ] \
  || fail "the failing e2e must drag the composite below 7.0, got $(field "$out" COMPOSITE)"
ok "the failing e2e is weighted into the composite, not just flagged"

# --- 2. Positive control: same repo, passing e2e ---------------------------
# Without this, case 1 is satisfiable by an implementation that fails any repo
# with an e2e category at all.
write_config "lint=$PASS_CMD" "e2e=$PASS_CMD"
out="$(run_hc)"
[ "$(field "$out" VERDICT)" = "PASS" ] || fail "a passing e2e suite must PASS: $out"
[ "$(field "$out" E2E)" = "10" ] || fail "a clean e2e run must score 10: $out"
[ "$(scaled "$out")" -ge 95 ] || fail "two perfect categories must score ~10.0, got $(field "$out" COMPOSITE)"
ok "a passing e2e scores 10 and the gate PASSes ($(field "$out" COMPOSITE))"

# --- 3. NO e2e detected must not skew the score ----------------------------
# The mirror of case 1, and the reason the fix is redistribution rather than
# "always charge the e2e weight". A repo with no Playwright and no Cypress
# must be scored over the categories it HAS. If a SKIPPED e2e were charged its
# 20 into active_weight while contributing 0 to the numerator, these two
# perfect categories would land at 6.6 instead of ~9.9 — a permanent, silent
# ceiling on every repo without browser tests.
write_config "lint=$PASS_CMD" "test=$PASS_CMD"
assert_detected "lint test"
out="$(run_hc)"
[ "$(field "$out" E2E)" = "SKIPPED" ] \
  || fail "with no e2e tool the category must be SKIPPED, got E2E:$(field "$out" E2E)"
[ "$(field "$out" VERDICT)" = "PASS" ] || fail "no-e2e repo with clean tools must PASS: $out"
[ "$(scaled "$out")" -ge 95 ] \
  || fail "an undetected e2e must not consume weight; expected ~10.0, got $(field "$out" COMPOSITE)"
ok "an undetected e2e is SKIPPED and its weight is redistributed ($(field "$out" COMPOSITE))"

# --- 4. An e2e-ONLY repo produces a normal structured result ---------------
# Pre-fix this repo detected a tool (so it cleared the NO-TOOLS gate), then
# reached active_weight=0 and died bare — no VERDICT line at all, which is
# precisely the crashed-gate state plan 043 forbids, because a worker facing it
# has nothing to parse and starts improvising.
write_config "e2e=$E2E_FAIL"
assert_detected "e2e"
out="$(run_hc)"
grep -q '^VERDICT:' <<< "$out" \
  || fail "an e2e-only repo must still emit a VERDICT line, got: $out"
[ "$(field "$out" VERDICT)" = "FAIL" ] || fail "e2e-only failing repo must FAIL: $out"
grep -qi 'no tools ran successfully' <<< "$out" \
  && fail "the bare die must be gone: $out"
ok "an e2e-only repo emits a structured VERDICT instead of dying bare"

write_config "e2e=$PASS_CMD"
out="$(run_hc)"
[ "$(field "$out" VERDICT)" = "PASS" ] || fail "e2e-only passing repo must PASS: $out"
[ "$(scaled "$out")" -eq 100 ] || fail "a single perfect category must be 10.0, got $(field "$out" COMPOSITE)"
ok "an e2e-only passing repo scores 10.0 over the one active category"

# --- 5. Weights come from config, and ONLY from config ---------------------
# The single-source-of-truth claim, tested behaviorally rather than by grep.
# Same commands, same scores, different declared weights: the composite must
# move by exactly the declared amount. A surviving literal fallback set would
# make this pair identical.
WEIGHTS='{"typecheck":20,"lint":50,"test":25,"e2e":50,"deadcode":10,"shell":10}'
write_config "lint=$PASS_CMD" "e2e=$E2E_PART"   # lint 10, e2e 4
out="$(run_hc)"
[ "$(field "$out" E2E)" = "4" ] || fail "a 90%-passing e2e suite must score 4: $out"
[ "$(scaled "$out")" -eq 70 ] \
  || fail "lint 10 @50 + e2e 4 @50 must be 7.0, got $(field "$out" COMPOSITE)"
ok "declared weights 50/50 produce the predicted composite 7.0"

WEIGHTS='{"typecheck":20,"lint":90,"test":25,"e2e":10,"deadcode":10,"shell":10}'
write_config "lint=$PASS_CMD" "e2e=$E2E_PART"
out="$(run_hc)"
[ "$(scaled "$out")" -eq 94 ] \
  || fail "reweighting to 90/10 must yield 9.4, got $(field "$out" COMPOSITE)"
ok "reweighting the SAME scores to 90/10 moves the composite to 9.4"


# --- 6. Config that cannot be read fails CLOSED ----------------------------
# Fail closed, not fail different: scoring against an improvised weight set
# yields a number that looks exactly like a real one.
WEIGHTS='{"typecheck":20,"lint":"not-a-number","test":25,"e2e":20,"deadcode":10,"shell":10}'
write_config "lint=$PASS_CMD"
out="$(run_hc)"; rc="$?"
[ "$(field "$out" VERDICT)" = "FAIL" ] || fail "an unreadable weight must FAIL, not score: $out"
grep -q 'FAILURES:config-unreadable' <<< "$out" \
  || fail "the failure must be NAMED config-unreadable: $out"
[ "$rc" -eq "$EXIT_HEALTH_INTERNAL" ] \
  || fail "expected exit $EXIT_HEALTH_INTERNAL for an unreadable config, got $rc"
ok "a non-numeric weight fails closed with FAILURES:config-unreadable (exit $rc)"

# False is malformed configuration, not an absent value to replace with
# defaults. A partial snapshot must not execute even an earlier valid command.
for spec in \
  '{"health":false}' \
  '{"health":{"commands":{"typecheck":": > snapshot-command-ran","lint":false}}}' \
  '{"health":{"weights":false}}' \
  '{"health":{"commands":{"lint":"true"},"weights":{"lint":false}}}'; do
  printf '%s\n' "$spec" > "$TMP/.mstack/config.json"
  out="$(run_hc)"; rc="$?"
  [ "$(field "$out" VERDICT)" = "FAIL" ] && [ "$rc" -eq "$EXIT_HEALTH_INTERNAL" ] \
    || fail "malformed health configuration must fail closed: $out"
  [ ! -e "$TMP/snapshot-command-ran" ] \
    || fail "a command ran from an invalid partial health snapshot"
done
ok "malformed health sections, commands, and weights never default to passing"

# --- 7. The persisted history carries e2e ----------------------------------
# The history is what trend and regression detection read. An e2e score that
# reaches the verdict but not the history means REGRESSED can never see an e2e
# regression.
rm -f "$TMP/.mstack/health-history.jsonl"
WEIGHTS="$DEFAULT_WEIGHTS"
write_config "lint=$PASS_CMD" "e2e=$E2E_PART"
run_hc >/dev/null
last="$(tail -1 "$TMP/.mstack/health-history.jsonl")"
printf '%s' "$last" | jq -e 'has("e2e")' >/dev/null \
  || fail "history entry must carry an e2e field: $last"
[ "$(printf '%s' "$last" | jq -r '.e2e')" = "4" ] \
  || fail "history e2e must record the score, got: $last"
ok "a scored e2e is persisted to health-history.jsonl"

write_config "lint=$PASS_CMD"
run_hc >/dev/null
last="$(tail -1 "$TMP/.mstack/health-history.jsonl")"
[ "$(printf '%s' "$last" | jq -r '.e2e')" = "null" ] \
  || fail "an unrun e2e must persist as null, not 0 (0 is a real failing score): $last"
ok "an undetected e2e persists as null, never as a passing-looking 0"

# --- 8. A failing typecheck, test or e2e run never yields PASS (plan 064) ---
# Pre-fix, fixture A printed VERDICT:PASS COMPOSITE:8.6 TYPECHECK:7: a mypy
# error the scorer could not parse (it counts only tsc's `error TS`) scored 7,
# and nothing read FAILURES. The composite here is 7.2, above the bar, so only
# the hard-fail rule can turn it into FAIL.
TC_MYPY='sh -c "echo app.py:3: error: Incompatible return value type; exit 1"'
write_config "typecheck=$TC_MYPY" "test=$PASS_CMD"
assert_detected "test typecheck"
out="$(run_hc)"
[ "$(field "$out" TYPECHECK)" = "4" ] \
  || fail "a failing typecheck with no parsed diagnostic must score 4, got: $out"
[ "$(field "$out" VERDICT)" = "FAIL" ] \
  || fail "an unwaived failing typecheck must FAIL the gate, got: $out"
[ "$(scaled "$out")" -ge 70 ] \
  || fail "fixture A must keep a passing composite so only the hard-fail rule fails it, got: $out"
ok "a failing typecheck with unparsed output scores 4 and forces FAIL over composite $(field "$out" COMPOSITE)"

# Fixture B: a 99%-passing test suite scored 7 and passed at composite 8.0.
write_config "lint=$PASS_CMD" "test=sh -c \"echo 99 passed, 1 failed; exit 1\""
out="$(run_hc)"
[ "$(field "$out" TEST)" = "7" ] || fail "a 99%-passing test suite must keep its score of 7: $out"
[ "$(field "$out" VERDICT)" = "FAIL" ] || fail "an unwaived failing test suite must FAIL the gate: $out"
ok "a failing test suite above 95% passing still forces FAIL (composite $(field "$out" COMPOSITE))"

write_config "lint=$PASS_CMD" "e2e=sh -c \"echo 99 pass 1 fail; exit 1\""
out="$(run_hc)"
[ "$(field "$out" E2E)" = "7" ] || fail "a 99%-passing e2e suite must keep its score of 7: $out"
[ "$(field "$out" VERDICT)" = "FAIL" ] || fail "an unwaived failing e2e suite must FAIL the gate: $out"
ok "a failing e2e suite above 95% passing still forces FAIL (composite $(field "$out" COMPOSITE))"

# Fixture C, the control that keeps lint score-based: without it, the cases
# above are satisfiable by failing every nonzero exit. History is cleared so
# the drop from the previous run's composite cannot turn PASS into REGRESSED.
rm -f "$TMP/.mstack/health-history.jsonl"
write_config "lint=sh -c \"echo a.py:1:8: F401 os imported but unused; exit 1\"" "test=$PASS_CMD"
out="$(run_hc)"
[ "$(field "$out" LINT)" = "4" ] || fail "a failing lint with no parsed diagnostic must score 4: $out"
[ "$(field "$out" VERDICT)" = "PASS" ] || fail "a failing lint alone must follow the composite, not force FAIL: $out"
[ "$(scaled "$out")" -ge 70 ] && [ "$(scaled "$out")" -lt 80 ] \
  || fail "lint 4 @15 + test 10 @25 must land near 7.7, got $(field "$out" COMPOSITE)"
ok "a failing lint scores 4 and the verdict follows the composite ($(field "$out" COMPOSITE))"

# --- 9. Without jq the gate names jq-missing (plan 064) --------------------
# Every health.* key is three levels deep, so a jq-less run used to read the
# configured commands as empty and report NO-TOOLS or config-unreadable,
# pointing the operator at the wrong fix. Wrappers, not symlinks: Git Bash
# `ln -s` can copy the executable instead of linking it.
NOJQ="$TMP/nojq"; mkdir -p "$NOJQ"
for tool in bash dirname date mktemp rm awk cat grep head sed git tee tail tr cut find mkdir sort; do
  executable="$(command -v "$tool")" || fail "required fixture tool missing: $tool"
  # shellcheck disable=SC2016  # the wrapper forwards its own arguments
  printf '#!/bin/bash\nexec %q "$@"\n' "$executable" > "$NOJQ/$tool"
  chmod +x "$NOJQ/$tool" || fail "cannot make tool wrapper executable: $tool"
done
PATH="$NOJQ" command -v jq >/dev/null 2>&1 && fail "could not hide jq"
run_nojq() { ( cd "$1" && PATH="$NOJQ" bash "$HC" run 2>/dev/null ); }

# Fixture D: a configured command, jq hidden. The command would create the
# marker; it must never run.
write_config "test=: > ran-marker"
out="$(run_nojq "$TMP")"; rc="$?"
grep -q '^FAILURES:jq-missing$' <<< "$out" || fail "a jq-less run must name jq-missing: $out"
[ "$(field "$out" VERDICT)" = "FAIL" ] && [ "$(field "$out" COMPOSITE)" = "n/a" ] \
  || fail "jq-missing must print VERDICT:FAIL COMPOSITE:n/a: $out"
[ "$rc" -eq "$EXIT_HEALTH_INTERNAL" ] || fail "jq-missing must exit $EXIT_HEALTH_INTERNAL, got $rc"
[ ! -e "$TMP/ran-marker" ] || fail "a jq-less run must not execute any tool command"
ok "jq hidden: a configured repo fails with FAILURES:jq-missing (exit $rc) and runs nothing"

# Fixture E: an auto-detected tool, nothing configured. This used to report
# config-unreadable and advise `config.sh reset`.
printf '{}\n' > "$TMP/.mstack/config.json"
: > "$TMP/go.mod"
out="$(run_nojq "$TMP")"; rc="$?"
rm -f "$TMP/go.mod"
grep -q '^FAILURES:jq-missing$' <<< "$out" || fail "an auto-detected jq-less run must name jq-missing: $out"
[ "$rc" -eq "$EXIT_HEALTH_INTERNAL" ] || fail "jq-missing must exit $EXIT_HEALTH_INTERNAL, got $rc"
ok "jq hidden: an auto-detected repo fails with jq-missing, not config-unreadable"

# The `- none:` declaration needs no config, so it still holds without jq.
NONE="$TMP/none"; mkdir -p "$NONE"
( cd "$NONE" && git init -q && git config user.email s@e.com && git config user.name s \
  && printf '# Fixture\n\n## Health Stack\n\n- none: no automated health tools\n' > AGENTS.md \
  && git add AGENTS.md && git commit -q -m init ) || fail "could not build the none-declared fixture"
out="$(run_nojq "$NONE")"; rc="$?"
[ "$(field "$out" VERDICT)" = "NONE-DECLARED" ] && [ "$rc" -eq 0 ] \
  || fail "a declared-none repo must stay NONE-DECLARED without jq (rc $rc): $out"
ok "jq hidden: a repo declaring '- none:' still gives NONE-DECLARED, exit 0"

echo "[health-score-smoke] all $PASSED checks passed"
