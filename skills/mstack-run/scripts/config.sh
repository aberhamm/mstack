#!/usr/bin/env bash
# mstack config manager. Read/write .mstack/config.json.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=skills/mstack-run/scripts/lib.sh disable=SC1091  # resolved at runtime; lib.sh ships alongside
source "$SCRIPT_DIR/lib.sh"

CONFIG_FILE="$(repo_root)/.mstack/config.json"

DEFAULT_CONFIG='{
  "health": {
    "commands": {},
    "weights": {
      "typecheck": 20,
      "lint": 15,
      "test": 25,
      "e2e": 20,
      "deadcode": 10,
      "shell": 10
    }
  },
  "review": {
    "provider": "auto",
    "question_batch_size": 3
  },
  "rules": {},
  "commit": {
    "conventional": true,
    "trailer": true
  },
  "notify": {
    "tool": "",
    "on": "failed,blocked,anomaly,bail,clear"
  },
  "retry": {
    "max_attempts": 3
  },
  "ignored_paths": []
}'

cmd_init() {
  if [ -f "$CONFIG_FILE" ]; then
    echo "$CONFIG_FILE"
    return 0
  fi
  ensure_mstack_dir
  printf '%s\n' "$DEFAULT_CONFIG" > "$CONFIG_FILE"
  echo "$CONFIG_FILE"
}

cmd_get() {
  local path="${1:-}"
  [ -n "$path" ] || die "usage: config.sh get <dotpath>"
  local val=""
  if [ -f "$CONFIG_FILE" ]; then
    val="$(json_get "$CONFIG_FILE" "$path" 2>/dev/null || true)"
  fi
  if [ -z "$val" ]; then
    # Fall back to defaults
    local tmpfile
    tmpfile="$(mktemp)"
    printf '%s\n' "$DEFAULT_CONFIG" > "$tmpfile"
    val="$(json_get "$tmpfile" "$path" 2>/dev/null || true)"
    rm -f "$tmpfile"
  fi
  [ -n "$val" ] && echo "$val" || exit 2
}

# Emit the complete health configuration as NUL-delimited
# category/command/weight triples. Health checking reads all twelve values on
# every run; serving them in one process avoids repeatedly starting Bash, Git,
# and jq (especially expensive under Git Bash on Windows). A malformed config
# fails the whole snapshot so callers can fail closed rather than mixing file
# values with defaults.
cmd_health_snapshot() {
  local input="$CONFIG_FILE"
  if [ ! -f "$input" ]; then
    input="-"
  fi

  if ! has_jq; then
    # Preserve the existing degraded json_get behavior for detection. Missing
    # weights remain unreadable and the run gate refuses to score them.
    local category command weight
    for category in typecheck lint test e2e deadcode shell; do
      command="$(cmd_get "health.commands.$category" 2>/dev/null)" || command=""
      weight="$(cmd_get "health.weights.$category" 2>/dev/null)" || weight=""
      printf '%s\0%s\0%s\0' "$category" "$command" "$weight"
    done
    return 0
  fi

  if [ "$input" = "-" ]; then
    printf '%s\n' "$DEFAULT_CONFIG"
  else
    cat "$input"
  fi | jq -rj --argjson defaults "$DEFAULT_CONFIG" '
    def categories: ["typecheck", "lint", "test", "e2e", "deadcode", "shell"];
    (.health | if . == null then {} else . end) as $health
    | if ($health | type) != "object" then
        error("health must be an object")
      else
        .
      end
    | ($health.commands | if . == null then {} else . end) as $commands
    | ($health.weights | if . == null then {} else . end) as $weights
    | if ($commands | type) != "object" or ($weights | type) != "object" then
        error("health commands and weights must be objects")
      else
        .
      end
    | categories[] as $category
    | ($commands[$category] | if . == null then "" else . end) as $command
    | ($weights[$category] | if . == null then $defaults.health.weights[$category] else . end) as $weight
    | if ($command | type) != "string" then
        error("health command must be a string")
      else
        $category, "\u0000", $command, "\u0000", ($weight | tostring), "\u0000"
      end
  '
}

cmd_set() {
  local path="${1:-}" value="${2:-}"
  [ -n "$path" ] || die "usage: config.sh set <dotpath> <value>"
  [ -n "$value" ] || die "usage: config.sh set <dotpath> <value>"

  # Validate known keys
  case "$path" in
    review.provider)
      case "$value" in
        auto|codex|gemini|claude-only) ;;
        *) die "review.provider must be auto, codex, gemini, or claude-only" ;;
      esac ;;
    review.question_batch_size)
      case "$value" in
        1|2|3) ;;
        *) die "review.question_batch_size must be 1, 2, or 3" ;;
      esac ;;
    health.weights.*)
      case "$value" in
        ''|*[!0-9]*) die "weight must be a number" ;;
      esac ;;
    commit.conventional|commit.trailer)
      case "$value" in
        true|false) ;;
        *) die "$path must be true or false" ;;
      esac ;;
    # Plan-stage rule toggles (plan 088). Boolean only, and the key list is
    # CLOSED: a misspelled key is a rule the user believes they configured and
    # did not, so it is rejected here rather than written and silently ignored.
    # rule_enabled() fails open, which means a typo would otherwise be
    # indistinguishable from leaving the rule on.
    rules.citation_or_finding|rules.tui_fixture|rules.premise_brief|rules.amendment_repass)
      case "$value" in
        true|false) ;;
        *) die "$path must be true or false" ;;
      esac ;;
    rules.*)
      die "unknown rule key: $path (known: rules.citation_or_finding, rules.tui_fixture, rules.premise_brief, rules.amendment_repass)" ;;
    # Stuck-state notification filter (plan 073): `none`, or a comma list of
    # events with no empty items. notify.tool is free-form.
    notify.on)
      if [ "$value" != none ]; then
        local rest="$value," item
        while [ -n "$rest" ]; do
          item="${rest%%,*}"
          rest="${rest#*,}"
          case "$item" in
            failed|blocked|anomaly|bail|clear) ;;
            *) die "notify.on must be none or a comma-separated list of: failed, blocked, anomaly, bail, clear" ;;
          esac
        done
      fi ;;
    # Failed-attempt cap for retryable failures (plan 074). retry_cap falls
    # back to 3 on a bad value; set refuses to write one.
    retry.max_attempts)
      case "$value" in
        ''|*[!0-9]*) die "retry.max_attempts must be a positive integer" ;;
      esac
      [ "$((10#$value))" -gt 0 ] || die "retry.max_attempts must be a positive integer"
      value="$((10#$value))" ;;
  esac

  [ -f "$CONFIG_FILE" ] || cmd_init > /dev/null

  if has_jq; then
    local jq_path
    jq_path=".$path"
    # Detect value type
    case "$value" in
      true|false) jq "$jq_path = $value" "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" ;;
      ''|*[!0-9]*) jq --arg v "$value" "$jq_path = \$v" "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" ;;
      *) jq "$jq_path = $value" "$CONFIG_FILE" > "${CONFIG_FILE}.tmp" ;;
    esac
    mv "${CONFIG_FILE}.tmp" "$CONFIG_FILE"
  else
    warn "jq not available — config.sh set requires jq for reliable JSON editing"
    return 1
  fi
  echo "set $path = $value"
}

cmd_show() {
  if [ -f "$CONFIG_FILE" ]; then
    if has_jq; then
      jq '.' "$CONFIG_FILE"
    else
      cat "$CONFIG_FILE"
    fi
  else
    info "no config file — showing defaults"
    printf '%s\n' "$DEFAULT_CONFIG"
  fi
}

cmd_reset() {
  ensure_mstack_dir
  printf '%s\n' "$DEFAULT_CONFIG" > "$CONFIG_FILE"
  echo "config reset to defaults"
}

case "${1:-show}" in
  init)  cmd_init ;;
  get)   cmd_get "${2:-}" ;;
  health-snapshot) cmd_health_snapshot ;;
  set)   cmd_set "${2:-}" "${3:-}" ;;
  show)  cmd_show ;;
  reset) cmd_reset ;;
  paperclip)
    command -v python3 >/dev/null 2>&1 || die "Paperclip configuration requires python3"
    if [[ "${2:-status}" == configure ]]; then
      python3 "$SCRIPT_DIR/paperclip_config.py" configure --repo "$(repo_root)" "${@:3}"
    else
      python3 "$SCRIPT_DIR/paperclip_onboarding.py" "${2:-status}" --repo "$(repo_root)" "${@:3}"
    fi ;;
  *)     die "usage: config.sh {init|get|set|show|reset|health-snapshot|paperclip}" ;;
esac
