#!/usr/bin/env bash
set -uo pipefail

usage() {
  echo "usage: repo-smoke.sh [--metadata]" >&2
  exit 2
}

RUN_METADATA=false
case "${1:-}" in
  "") ;;
  --metadata) RUN_METADATA=true ;;
  *) usage ;;
esac
[ "$#" -le 1 ] || usage

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
case "${WSL_DISTRO_NAME:-}" in
  "") ENVIRONMENT="$(uname -s)" ;;
  *) ENVIRONMENT="WSL (${WSL_DISTRO_NAME})" ;;
esac

missing=()
type -P jq >/dev/null 2>&1 || missing+=(jq)
if [ "$RUN_METADATA" = true ]; then
  type -P ruby >/dev/null 2>&1 || missing+=(ruby)
fi
if [ "${#missing[@]}" -ne 0 ]; then
  printf 'mstack smoke: %s missing from %s; install it or bypass deliberately with MSTACK_SKIP_SMOKE=1.\n' \
    "${missing[*]}" "$ENVIRONMENT" >&2
  exit 1
fi

if [ "$RUN_METADATA" = true ]; then
  ruby "$ROOT/bin/mstack-metadata-check" || exit 1
fi

suites=(
  script-mode-smoke review-gate-smoke verify-lint-smoke health-reach-smoke
  health-score-smoke wrapup-scan-smoke plan-ref-smoke hook-chain-smoke
  hook-env-smoke pick-next-smoke premise-lint-smoke rule-toggle-smoke
  fixture-lint-smoke brief-content-smoke amendment-repass-smoke
  wrapup-ending-smoke handoff-spawn-smoke install-paths-smoke result-gate-smoke
  waiver-smoke seam-check-smoke prune-smoke status-smoke notify-smoke
  failure-class-smoke checkpoint-smoke
)

# Keep suites with shared writes here, after the isolated batch. The current
# suites write only to private fixtures; script-mode only reads the repo.
serial_suites=()

workers=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN) || exit 1
(( workers <= 8 )) || workers=8
log_dir=$(mktemp -d "${TMPDIR:-/tmp}/mstack-smoke-XXXXXX") || exit 1
trap 'rm -rf -- "$log_dir"' EXIT

run_suite() {
  local suite="$1" started=$SECONDS result=ok
  if ! (
    while IFS= read -r git_variable; do
      unset "$git_variable"
    done < <(git rev-parse --local-env-vars)
    export GIT_ALLOW_PROTOCOL=file
    bash "$SCRIPT_DIR/$suite.sh"
  ) >"$log_dir/$suite.log" 2>&1; then
    result=FAILED
    : >"$log_dir/$suite.failed"
  fi
  printf 'mstack smoke: %s %s (%s s)\n' "$suite" "$result" "$((SECONDS - started))"
}

# xargs bounds the batch without Bash background jobs inheriting ignored
# interrupt signals. It keeps the workers in the caller's process group.
export -f run_suite
export SCRIPT_DIR log_dir
{
  for suite in "${suites[@]}"; do
    [ -f "$SCRIPT_DIR/$suite.sh" ] && printf '%s\0' "$suite"
  done
  # A fixture may omit every suite. Use an empty sentinel so BSD xargs and
  # GNU xargs agree without GNU-only -r behavior.
  printf '\0'
} | xargs -0 -n 1 -P "$workers" bash -uo pipefail -c "[ -z \"\$1\" ] || run_suite \"\$1\"" _ || exit 1

for suite in "${serial_suites[@]+"${serial_suites[@]}"}"; do
  [ -f "$SCRIPT_DIR/$suite.sh" ] || continue
  run_suite "$suite"
done

failed=0
for suite in "${suites[@]}" "${serial_suites[@]+"${serial_suites[@]}"}"; do
  [ -f "$log_dir/$suite.failed" ] || continue
  echo "mstack pre-commit: $suite.sh FAILED" >&2
  tail -15 "$log_dir/$suite.log" >&2
  failed=1
done

if [ "$failed" -ne 0 ]; then
  echo >&2
  echo "Commit refused: mstack smoke suite failed. Fix it, or bypass with" >&2
  echo "MSTACK_SKIP_SMOKE=1 git commit ... (or --no-verify)." >&2
  exit 1
fi

echo "mstack smoke: all suites passed"
