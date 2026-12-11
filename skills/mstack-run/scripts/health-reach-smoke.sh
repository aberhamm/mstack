#!/usr/bin/env bash
# Smoke test for health-reach.sh (plan 047).
#
# THE INVARIANT UNDER TEST: if a plan declares it adds a test file, the
# configured health-gate command must actually execute that file. A gate that
# runs over the wrong files is not a gate that passed.
#
# This is written as an INVARIANT test, not a feature test, deliberately. The
# lesson it is modelled on: `review-gate.sh` shipped mode 100644 while consumers
# resolved it with `[ -x ]`, so plan-authored never ran once and nothing looked
# broken — the fail-safe branch was indistinguishable from the working one. What
# caught it was asserting the invariant ("every shipped script is 100755") and
# then PROVING the assertion could fail by deleting the fix. Same discipline
# here: case 1 reproduces the real escape and must fail before the fix exists.
#
# Central fixture: the observed live defect — a `.mstack/config.json` test
# command whose `-k` filter excludes `test_curl_cffi_impersonation_guard.py`
# entirely. The gate ran, went green, and covered none of the new code.
#
# pytest is frequently absent from PATH, so collection is driven through a stub
# that models `-k` selection. HONEST SCOPE: the stub exercises this script's
# parsing and diffing, NOT real pytest `-k` semantics. Real-runner behavior is
# the [manual] check in plan 047.
# The Jest, Go, and Vitest stubs also test parsing and status, not real-runner
# semantics. The Go and Vitest stubs require enumeration-only invocations.
#
# Usage: bash skills/mstack-run/scripts/health-reach-smoke.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HR="$SCRIPT_DIR/health-reach.sh"
# shellcheck source=skills/mstack-run/scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

CLEAN=()
cleanup() { [ "${#CLEAN[@]}" -gt 0 ] && rm -rf "${CLEAN[@]}"; }
trap cleanup EXIT
PASSED=0
fail() { echo "[health-reach-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[health-reach-smoke] ok: $*"; }

command -v jq >/dev/null 2>&1 \
  || fail "jq not found. NOTHING WAS VERIFIED."

[ -f "$HR" ] || fail "health-reach.sh does not exist yet — implement it (this is the expected pre-implementation failure)"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/health-reach-smoke-XXXXXX")"
CLEAN+=("$TMP")

# --- Fixture repo -----------------------------------------------------------
mkdir -p "$TMP/docs/plans" "$TMP/tests" "$TMP/.mstack" "$TMP/stub"
git -C "$TMP" init -q || fail 'could not initialize fixture repo'

# The test the plan adds, plus an unrelated one that the filter keeps.
cat > "$TMP/tests/test_curl_cffi_impersonation_guard.py" <<'PY'
def test_impersonation_guard():
    assert True
PY
cat > "$TMP/tests/test_unrelated.py" <<'PY'
def test_unrelated():
    assert True
PY

# A plan that DECLARES it adds the guard test.
cat > "$TMP/docs/plans/070-encrypt.md" <<'PLAN'
---
id: 070
title: guard curl_cffi impersonation
status: pending
blocked-by: []
needs-review: none
created: 2026-07-30
---

## Design

**Files expected to change:**

- `scraper/impersonation.py`: add the guard
- `tests/test_curl_cffi_impersonation_guard.py`: cover the guard

## Verification

Checks:
- [cmd] `pytest tests/test_curl_cffi_impersonation_guard.py`
PLAN

# Stub pytest: models `-k` selection over tests/*.py for --collect-only.
cat > "$TMP/stub/pytest" <<'STUBEOF'
#!/usr/bin/env bash
# --collect-only -q: print one id per test file, honoring a simple -k filter.
kexpr=""
prev=""
for a in "$@"; do
  [ "$prev" = "-k" ] && kexpr="$a"
  prev="$a"
done
case " $* " in *" --collect-only "*) ;; *) exit 0 ;; esac
if [ -n "${PYTEST_COLLECTION_RC:-}" ]; then
  exit "$PYTEST_COLLECTION_RC"
fi
for f in tests/test_*.py; do
  [ -e "$f" ] || continue
  base="$(basename "$f" .py)"
  if [ -n "$kexpr" ]; then
    # Support exactly `not <substr>` and `<substr>`, which is all the fixture needs.
    case "$kexpr" in
      "not "*) sub="${kexpr#not }"; case "$base" in *"$sub"*) continue ;; esac ;;
      *)       case "$base" in *"$kexpr"*) ;; *) continue ;; esac ;;
    esac
  fi
  echo "${f}::${base}"
done
exit 0
STUBEOF
chmod +x "$TMP/stub/pytest"

# Build the config with jq, never string interpolation. The commands under test
# CONTAIN double quotes (`-k "not impersonation"`); interpolating them produced
# invalid JSON, config.sh silently fell back to defaults, and the auto-detected
# `python -m pytest` was assessed instead of the fixture's command. Case 1 still
# "passed" — for entirely the wrong reason. Escaping is load-bearing here.
# Check the round-trip against health-reach's own gate-command line, without
# spawning config.sh a second time for each case.
set_test_cmd() {
  MSYS2_ARG_CONV_EXCL='*' jq -n --arg c "$1" '{health:{commands:{test:$c}}}' > "$TMP/.mstack/config.json" \
    || fail "could not write fixture command: $1"
  configured_cmd="$1"
}
run_hr() {
  local plan="${1:-docs/plans/070-encrypt.md}" out rc
  out="$( cd "$TMP" && PATH="$TMP/stub:$PATH" bash "$HR" reach "$plan" 2>&1 )"; rc=$?
  printf '%s\n' "$out"
  case "$plan" in
    docs/plans/071-notests.md) ;;
    *) grep -Fxq "  gate command: $configured_cmd" <<<"$out" || fail 'fixture config did not round-trip' ;;
  esac
  return "$rc"
}

# --- 1. THE REAL ESCAPE: -k filter excludes the declared test ---------------
# This is the case that shipped green in production. It must be caught, named,
# and blocking.
set_test_cmd 'pytest -k "not impersonation"'
out="$(run_hr)"; rc=$?
grep -q 'UNREACHABLE' <<<"$out" \
  || fail "the -k-excluded test must be UNREACHABLE: $out"
grep -q 'test_curl_cffi_impersonation_guard.py' <<<"$out" \
  || fail "the finding must NAME the excluded file: $out"
[ "$rc" -eq "$EXIT_HEALTH_UNREACHABLE" ] \
  || fail "expected exit $EXIT_HEALTH_UNREACHABLE for an unreachable test, got $rc"
ok "a -k filter excluding a declared test is UNREACHABLE and blocking (exit $rc)"

# The report must show the selector responsible, or the finding is unactionable.
grep -q 'not impersonation' <<<"$out" \
  || fail "the finding must show the excluding command/selector: $out"
ok "the finding names the selector that excludes it"

# --- 2. Positive control: no filter, same plan, same files ------------------
# Without this, case 1 could pass for the wrong reason (e.g. always UNREACHABLE).
set_test_cmd 'pytest'
out="$(run_hr)"; rc=$?
grep -q 'REACHABLE' <<<"$out" || fail "unfiltered command should be REACHABLE: $out"
grep -q 'UNREACHABLE' <<<"$out" && fail "unfiltered command must not report UNREACHABLE: $out"
[ "$rc" -eq 0 ] || fail "expected exit 0 when every declared test is reachable, got $rc"
ok "the same plan under an unfiltered command is REACHABLE (exit 0)"

# --- 3. A filter that excludes an UNRELATED test is not a finding -----------
# Only the files the plan DECLARES matter; a gate may legitimately skip others.
set_test_cmd 'pytest -k "not unrelated"'
run_hr >/dev/null || fail "excluding a test the plan does not declare must not block"
ok "excluding an undeclared test is not a finding"

# --- 4. UNKNOWN runner: never silently 'covered' ---------------------------
# Fail closed on knowledge, but do NOT block: blocking every non-pytest repo is
# how a check earns itself a permanent bypass (the verify-lint over-block
# lesson). Report loudly, exit 0.
set_test_cmd 'make test'
out="$(run_hr)"; rc=$?
grep -q 'UNKNOWN' <<<"$out" || fail "unrecognized runner must report UNKNOWN: $out"
grep -qi 'not verified' <<<"$out" \
  || fail "UNKNOWN must say it is NOT verified, never imply coverage: $out"
# NEGATIVE assertion, and it is the one with teeth. The positive check above was
# satisfiable by a SECOND 'not verified' line further down the same output, so
# rewording the primary UNKNOWN message to claim coverage passed the suite —
# verified by negative control. A test that cannot fail for the regression it
# targets is decoration. Assert the claim is ABSENT, not merely that a denial
# appears somewhere.
grep -qiE '(are|is) covered' <<<"$out" \
  && fail "UNKNOWN must never claim coverage: $out"
[ "$rc" -eq 0 ] || fail "UNKNOWN should report, not block"
ok "an unrecognized runner reports UNKNOWN and not-verified, without blocking"

# --- 5. A plan declaring no test files is not a finding --------------------
cat > "$TMP/docs/plans/071-notests.md" <<'PLAN'
---
id: 071
title: docs only
status: pending
blocked-by: []
needs-review: none
created: 2026-07-30
---

## Design

**Files expected to change:**

- `README.md`: reword the intro
PLAN
set_test_cmd 'pytest'
run_hr docs/plans/071-notests.md >/dev/null; rc=$?
[ "$rc" -eq 0 ] || fail "a plan declaring no test files must not block, got $rc"
ok "a plan that adds no tests is not a finding"

# --- 6. PENDING: declared but not yet created must NOT block ---------------
# This is the calibration that keeps the check usable. Yesterday's verify-lint
# shipped without it and reported all six freshly-written plans as BROKEN,
# because their checks assert on files the plans had not created yet. A check
# that fails every unimplemented plan gets bypassed, and a bypassed check
# covers nothing — the exact failure this file exists to prevent.
cat > "$TMP/docs/plans/072-future.md" <<'PLAN'
---
id: 072
title: adds a test that does not exist yet
status: pending
blocked-by: []
needs-review: none
created: 2026-07-30
---

## Design

**Files expected to change:**

- `tests/test_not_written_yet.py`: will cover the new path
PLAN
set_test_cmd 'pytest'
out="$(run_hr docs/plans/072-future.md)"; rc=$?
grep -q 'PENDING' <<<"$out" \
  || fail "a declared-but-uncreated test must be PENDING, not UNREACHABLE: $out"
grep -q 'UNREACHABLE' <<<"$out" \
  && fail "a file that does not exist yet must NOT be reported UNREACHABLE: $out"
[ "$rc" -eq 0 ] || fail "PENDING must not block (that over-block is what gets a check bypassed), got $rc"
ok "a declared-but-uncreated test is PENDING and does not block"

# --- 7. Failed collection is UNKNOWN, not a proven exclusion ---------------
cat > "$TMP/stub/jest" <<'STUBEOF'
#!/usr/bin/env bash
[[ " $* " == *' --listTests '* ]] || exit 99
exit 2
STUBEOF
chmod +x "$TMP/stub/jest"

check_unknown() {
  local label="$1" out rc
  out="$(run_hr "${2:-docs/plans/070-encrypt.md}")"; rc=$?
  if [ "$rc" -ne 0 ] || ! grep -q 'UNKNOWN' <<<"$out" ||
    ! grep -q 'NOT VERIFIED' <<<"$out" || grep -q 'UNREACHABLE' <<<"$out" ||
    grep -qiE '(are|is) covered' <<<"$out"; then
    printf '[health-reach-smoke] FAIL: %s must report UNKNOWN, NOT VERIFIED, exit 0 (got %s):\n%s\n' \
      "$label" "$rc" "$out" >&2
    return 1
  fi
  ok "$label reports UNKNOWN and does not block"
}

collection_failures=0
set_test_cmd 'pytest'
PYTEST_COLLECTION_RC=2 check_unknown 'pytest collection error' || collection_failures=1
set_test_cmd 'jest'
check_unknown 'jest collection error' || collection_failures=1
# An explicit nonexistent executable bypasses PATH, even if pytest is installed.
set_test_cmd './no-runner/pytest'
check_unknown 'missing pytest binary' || collection_failures=1

# Pytest exit 5 is a legitimate empty collection, not a collection error.
set_test_cmd 'pytest'
out="$(PYTEST_COLLECTION_RC=5 run_hr)"; rc=$?
grep -q 'UNREACHABLE' <<<"$out" && [ "$rc" -eq "$EXIT_HEALTH_UNREACHABLE" ] \
  || fail "pytest exit 5 must report UNREACHABLE and block (got $rc): $out"
ok 'pytest exit 5 is a valid empty collection'
[ "$collection_failures" -eq 0 ] || fail 'collection failure regressions'

# --- 8. Vitest list must preserve both file and test-name selectors ---------
cat > "$TMP/docs/plans/vitest.md" <<'PLAN'
**Files expected to change:**
- `tests/guard.test.ts`
PLAN
touch "$TMP/tests/guard.test.ts" "$TMP/tests/unrelated.test.ts"
cat > "$TMP/stub/vitest" <<'STUBEOF'
#!/usr/bin/env bash
[[ "$#" -eq 5 && "$1" = list && "$3" = -t && "$4" = 'guard name' && "$5" = --json ]] || exit 99
[ "${VITEST_COLLECTION_RC:-0}" -eq 0 ] || exit "$VITEST_COLLECTION_RC"
case "$2" in
  guard|unrelated) f="$2" ;;
  empty) echo '[]'; exit 0 ;;
  malformed) echo 'not a list'; exit 0 ;;
  *) exit 99 ;;
esac
root="$PWD"
if [[ "$OSTYPE" == msys* ]]; then root="$(pwd -W)"; fi
printf '[{"name":"guard name","file":"%s/tests/%s.test.ts"}]\n' "$root" "$f"
STUBEOF
chmod +x "$TMP/stub/vitest"

check_reach() {
  local plan="$1" path="$2" status="$3" expected="$4" out rc
  out="$(run_hr "$plan")"; rc=$?
  grep -qFx "  $status $path" <<<"$out" && [ "$rc" -eq "$expected" ] \
    || fail "$status expected for $path (exit $expected, got $rc): $out"
  ok "$status $path (exit $rc)"
}

vitest_plan=docs/plans/vitest.md
set_test_cmd 'vitest unrelated -t "guard name"'
check_reach "$vitest_plan" tests/guard.test.ts UNREACHABLE "$EXIT_HEALTH_UNREACHABLE"
set_test_cmd 'vitest watch guard -t "guard name"'
check_reach "$vitest_plan" tests/guard.test.ts REACHABLE 0
VITEST_COLLECTION_RC=2 check_unknown 'Vitest collection error' "$vitest_plan" || exit 1
set_test_cmd 'vitest run malformed -t "guard name"'
check_unknown 'malformed Vitest output' "$vitest_plan" || exit 1
set_test_cmd 'vitest run empty -t "guard name"'
check_reach "$vitest_plan" tests/guard.test.ts UNREACHABLE "$EXIT_HEALTH_UNREACHABLE"
set_test_cmd 'vitest list guard -t "guard name"'
check_unknown 'Vitest list-only gate command never runs tests' "$vitest_plan" || exit 1

# --- 9. Go attributes names only to an unambiguous test file ----------------
cat > "$TMP/docs/plans/go.md" <<'PLAN'
**Files expected to change:**
- `guard/guard_test.go`
PLAN
mkdir -p "$TMP/guard" "$TMP/other"
touch "$TMP/guard/guard_test.go" "$TMP/other/other_test.go"
cat > "$TMP/stub/go" <<'STUBEOF'
#!/usr/bin/env bash
case "$*" in
  'env GOFLAGS') exit 0 ;;
  'list -json ./guard'|'list -json ./other')
    pkg="${3#./}"; root="$PWD"
    if [[ "$OSTYPE" == msys* ]]; then root="$(pwd -W)"; fi
    tests="\"${pkg}_test.go\""
    if [ "${GO_COLLECTION_AMBIGUOUS:-0}" -eq 1 ]; then tests="$tests,\"second_test.go\""; fi
    printf '{"ImportPath":"example.org/%s","Dir":"%s/%s","TestGoFiles":[%s]}\n' "$pkg" "$root" "$pkg" "$tests" ;;
  'test -list . -json ./guard'|'test -list . -json ./other')
    [ "${GO_COLLECTION_RC:-0}" -eq 0 ] || exit "$GO_COLLECTION_RC"
    pkg="${5#./}"
    printf '{"Action":"start","Package":"example.org/%s"}\n' "$pkg"
    printf '{"Action":"output","Package":"example.org/%s","Output":"TestGuard\\n"}\n' "$pkg"
    printf '{"Action":"pass","Package":"example.org/%s"}\n' "$pkg" ;;
  *) exit 99 ;;
esac
STUBEOF
chmod +x "$TMP/stub/go"

go_plan=docs/plans/go.md
# The unrelated package lists the same test name, but not the declared file.
set_test_cmd 'go test ./other'
check_reach "$go_plan" guard/guard_test.go UNREACHABLE "$EXIT_HEALTH_UNREACHABLE"
set_test_cmd 'go test ./guard'
check_reach "$go_plan" guard/guard_test.go REACHABLE 0
GO_COLLECTION_RC=2 check_unknown 'Go collection error' "$go_plan" || exit 1
GO_COLLECTION_AMBIGUOUS=1 check_unknown 'Go name cannot be mapped to one file' "$go_plan" || exit 1
set_test_cmd 'go test -run Never ./guard'
check_unknown 'Go -run cannot be inferred from -list' "$go_plan" || exit 1

echo "[health-reach-smoke] all $PASSED checks passed"
