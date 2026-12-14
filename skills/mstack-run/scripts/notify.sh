#!/usr/bin/env bash
# notify.sh — send one stuck-state notification (plan 073).
#
# Usage: notify.sh <failed|blocked|anomaly|bail|clear> <message>
#
# Reads notify.tool and notify.on through config.sh. Unconfigured, or an event
# not in notify.on: prints nothing, exits 0. An `mcp__` tool: prints
# `NOTIFY_MCP:<tool>` and the line for the agent to send. Any other tool is a
# shell command run with the line appended as ONE final argument ($1 of the
# command, never shell text, so quotes, `$` and backticks stay literal).
#
# A notification never stops the caller: a failing or timed-out command prints
# one diagnostic to stderr and exits 0, with no retry. Only an unknown event
# name fails, so a misspelled call site is caught rather than dropped.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=skills/mstack-run/scripts/lib.sh disable=SC1091  # resolved at runtime; lib.sh ships alongside
source "$SCRIPT_DIR/lib.sh"

usage() { die "usage: notify.sh <failed|blocked|anomaly|bail|clear> <message>"; }

[ "$#" -eq 2 ] || usage
event="$1"
message="$2"
case "$event" in
  failed|blocked|anomaly|bail|clear) ;;
  *) usage ;;
esac

tool="$(bash "$SCRIPT_DIR/config.sh" get notify.tool 2>/dev/null)" || exit 0
[ -n "$tool" ] || exit 0
on="$(bash "$SCRIPT_DIR/config.sh" get notify.on 2>/dev/null)" || exit 0
case ",$on," in
  *",$event,"*) ;;
  *) exit 0 ;;
esac

line="[mstack] $event: $message"

case "$tool" in
  mcp__*)
    printf 'NOTIFY_MCP:%s\n%s\n' "$tool" "$line"
    exit 0 ;;
esac

set -- sh -c "$tool \"\$1\"" mstack-notify "$line"
# Bounded where GNU timeout exists (Git Bash, Linux); stock macOS has none.
# Probe --version, not command -v: a Windows-launched MSYS bash can resolve
# System32\timeout.exe, which rejects the flag.
if timeout --version >/dev/null 2>&1; then
  set -- timeout 30 "$@"
fi
rc=0
"$@" </dev/null >&2 || rc=$?
if [ "$rc" -ne 0 ]; then
  info "[mstack] notify: $event notification failed (rc $rc); continuing"
fi
exit 0
