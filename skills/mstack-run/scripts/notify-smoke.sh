#!/usr/bin/env bash
# notify-smoke.sh — stuck-state notifications and the config keys behind them
# (plan 073).
#
# WHAT IS UNDER TEST. `notify.sh <event> <message>` decides, from
# `notify.tool` and `notify.on`, whether to run the operator's command, hand
# the line to an MCP tool through the agent, or do nothing. The decision and
# the escaping live in the script so they are tested here rather than left as
# prose at a dozen SKILL.md call sites.
#
# The two invariants that matter most:
# - The message reaches the command as ONE argument, byte for byte. Plan
#   titles already contain double quotes, and a title or reason can contain
#   `$` or a backtick; splicing the message into shell text would break the
#   call or expand it.
# - A notification never stops the loop: unconfigured, filtered, failing and
#   MCP paths all exit 0. Only a misspelled event name fails, so a typo at a
#   call site is caught instead of silently dropped.
#
# Case 6 is the control for case 5 (a notify.sh that ignored notify.on would
# pass 4, 5, 7 and 8). Case 10 is the control for the `jq --arg` change in
# `config.sh set` (passing every value as a string would pass case 3 and store
# "false" and "30").
#
# Usage: bash skills/mstack-run/scripts/notify-smoke.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/config.sh"
NOTIFY="$SCRIPT_DIR/notify.sh"

CLEAN=()
cleanup() { [ "${#CLEAN[@]}" -gt 0 ] && rm -rf "${CLEAN[@]}"; }
trap cleanup EXIT
PASSED=0
fail() { echo "[notify-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[notify-smoke] ok: $*"; }

command -v jq >/dev/null 2>&1 \
  || fail "jq not found. NOTHING WAS VERIFIED."

TMP="$(mktemp -d "${TMPDIR:-/tmp}/notify-smoke-XXXXXX")"
CLEAN+=("$TMP")

# Each case gets a fresh repo so no config leaks between cases. REPO, CFG and
# MARKER point at the current one.
REPO="" CFG="" MARKER=""
new_repo() {
  REPO="$TMP/$1"
  mkdir -p "$REPO"
  git -C "$REPO" init -q
  CFG="$REPO/.mstack/config.json"
  MARKER="$REPO/marker"
  # The configured shell tool: appends its argument count and first argument
  # to the marker, so a second run or a split message is visible.
  cat > "$REPO/record.sh" <<'EOF'
{ printf 'argc=%s\n' "$#"; printf '%s\n' "$1"; } >> "$(dirname "$0")/marker"
EOF
}
# Probes run from inside the fixture repo so config.sh resolves its config
# there and never in the real checkout.
cfg()    { ( cd "$REPO" && bash "$CONFIG" "$@" ); }
notify() { ( cd "$REPO" && bash "$NOTIFY" "$@" ); }
cfg_rc() { ( cd "$REPO" && bash "$CONFIG" "$@" >/dev/null 2>&1; echo $? ); }

# --- 1. Defaults -------------------------------------------------------------
new_repo defaults
out="$(cfg get notify.on 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ "$out" = "failed,blocked,anomaly,bail,clear" ] \
  || fail "get notify.on must default to the five events (rc $rc, got: $out)"
out="$(cfg get notify.tool 2>&1)"; rc=$?
[ "$rc" -eq 2 ] && [ -z "$out" ] \
  || fail "get notify.tool must be unconfigured, rc 2 and no output (rc $rc, got: $out)"
ok "notify.on defaults to every event and notify.tool is unconfigured"

# --- 2. notify.on validation -------------------------------------------------
new_repo validate
cfg init >/dev/null || fail "config.sh init failed"
before="$(cat "$CFG")"
for bad in bogus 'failed,,clear' 'failed,' 'none,failed'; do
  [ "$(cfg_rc set notify.on "$bad")" -ne 0 ] || fail "set notify.on '$bad' must be rejected"
  [ "$(cat "$CFG")" = "$before" ] || fail "a rejected notify.on '$bad' must leave config.json unchanged"
done
[ "$(cfg_rc set notify.on failed,clear)" -eq 0 ] || fail "set notify.on failed,clear must be accepted"
[ "$(cfg get notify.on)" = "failed,clear" ] || fail "notify.on failed,clear must round-trip"
[ "$(cfg_rc set notify.on none)" -eq 0 ] || fail "set notify.on none must be accepted"
ok "notify.on accepts event lists and none, rejects anything else without writing"

# --- 3. A command containing double quotes can be stored ---------------------
new_repo quotes
value='osascript -e "display notification"'
out="$(cfg set notify.tool "$value" 2>&1)" || fail "set notify.tool with double quotes failed: $out"
[ "$(cfg get notify.tool)" = "$value" ] \
  || fail "get notify.tool must print the value verbatim, got: $(cfg get notify.tool)"
ok "notify.tool stores a command containing double quotes verbatim"

# --- 4. Unconfigured: nothing happens ----------------------------------------
new_repo unconfigured
out="$(notify failed msg 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] \
  || fail "unconfigured notify.sh must print nothing and exit 0 (rc $rc, got: $out)"
ok "an unconfigured notify.tool sends nothing"

# --- 5. Shell tool receives the line as one argument, unexpanded ------------
new_repo shell
cfg set notify.tool "sh '$REPO/record.sh'" >/dev/null || fail "set notify.tool failed"
# shellcheck disable=SC2016  # the $HOME and backtick are the payload
msg='012: Fix "quoted" title, $HOME and `whoami` stay literal'
out="$(notify failed "$msg" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "a successful shell notification must be silent, exit 0 (rc $rc, got: $out)"
[ -f "$MARKER" ] || fail "the shell tool did not run"
expected="$(printf 'argc=1\n[mstack] failed: %s' "$msg")"
[ "$(cat "$MARKER")" = "$expected" ] \
  || fail "the tool must run once with the line as one unexpanded argument, got: $(cat "$MARKER")"
ok "a shell notify.tool runs once with the message as a single literal argument"

# --- 6. notify.on filters events (control for 5) -----------------------------
cfg set notify.on failed >/dev/null || fail "set notify.on failed failed"
rm -f "$MARKER"
out="$(notify clear msg 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && [ ! -e "$MARKER" ] \
  || fail "an event outside notify.on must run nothing (rc $rc, got: $out)"
cfg set notify.on none >/dev/null || fail "set notify.on none failed"
out="$(notify failed msg 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && [ ! -e "$MARKER" ] \
  || fail "notify.on none must run nothing (rc $rc, got: $out)"
ok "notify.on filters events, and none silences every event"

# --- 7. A failing tool is reported once and never fails the caller -----------
new_repo failing
cfg set notify.tool false >/dev/null || fail "set notify.tool false failed"
out="$(notify failed msg 2>&1 >/dev/null)"; rc=$?
[ "$rc" -eq 0 ] || fail "a failing notify.tool must not fail notify.sh (rc $rc)"
[ "$out" = "[mstack] notify: failed notification failed (rc 1); continuing" ] \
  || fail "a failing notify.tool must print the one-line diagnostic, got: $out"
ok "a failing notify.tool prints one diagnostic and exits 0"

# --- 8. MCP tool: the agent is told what to call, nothing runs ---------------
new_repo mcp
cfg set notify.tool mcp__x__send >/dev/null || fail "set notify.tool mcp__x__send failed"
out="$(notify blocked '012: Title — blocked (incomplete spec)' 2>/dev/null)"; rc=$?
[ "$rc" -eq 0 ] || fail "an MCP notify.tool must exit 0 (rc $rc)"
[ "$out" = "$(printf 'NOTIFY_MCP:mcp__x__send\n[mstack] blocked: 012: Title — blocked (incomplete spec)')" ] \
  || fail "an MCP notify.tool must print NOTIFY_MCP:<tool> then the line, got: $out"
[ ! -e "$MARKER" ] || fail "an MCP notify.tool must run nothing"
ok "an mcp__ notify.tool prints the tool and the line for the agent"

# --- 9. A misspelled event fails loudly --------------------------------------
[ "$( (cd "$REPO" && bash "$NOTIFY" frobnicate msg >/dev/null 2>&1); echo $?)" -ne 0 ] \
  || fail "an unknown event must exit nonzero"
ok "an unknown event name exits nonzero"

# --- 10. Booleans and numbers keep their JSON types (control for 3) ----------
new_repo types
cfg set commit.trailer false >/dev/null || fail "set commit.trailer false failed"
cfg set health.weights.test 30 >/dev/null || fail "set health.weights.test 30 failed"
jq -e '.commit.trailer == false and .health.weights.test == 30' "$CFG" >/dev/null \
  || fail "set must store false as a boolean and 30 as a number, got: $(jq -c '[.commit.trailer, .health.weights.test]' "$CFG")"
ok "config.sh set keeps booleans and numbers typed"

echo "[notify-smoke] all $PASSED checks passed"
