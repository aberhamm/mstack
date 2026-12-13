#!/usr/bin/env bash
# Measure average elapsed milliseconds for shell process launches.
set -euo pipefail

iterations=${1:-20}
case "$iterations" in
  *[!0-9]*|0*) printf 'usage: %s [positive iteration count]\n' "$0" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/../../.."
plan=docs/plans/archive/007-web-search-testing-recommendations.md
TIMEFORMAT=%R

bench() {
  local label=$1 elapsed i x
  shift
  elapsed=$({ time {
    for ((i=0; i<iterations; i++)); do
      case "$label" in
        substitution) x=$(true); : "$x" ;;
        *) "$@" >/dev/null || exit $? ;;
      esac
    done
  } 2>&3; } 3>&2 2>&1)
  awk -v label="$label" -v seconds="$elapsed" -v n="$iterations" \
    'BEGIN { printf "%s: %.3f ms/op\n", label, seconds * 1000 / n }'
}

bench substitution
bench /usr/bin/true /usr/bin/true
bench awk awk 'NR == 1 { print; exit }' "$plan"
bench 'git rev-parse HEAD' git rev-parse HEAD
