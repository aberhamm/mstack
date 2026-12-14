#!/usr/bin/env bash
# Smoke test for pick-next.sh — the backlog selector every mstack run flows
# through (plan 057).
#
# WHY THIS EXISTS. pick-next.sh is ~469 lines of enforcement-critical bash that
# had ZERO coverage while every other gate script had a suite. It produced three
# Tier-1 audit findings (plans 054/055/056) precisely because nothing pinned its
# behavior: the exit-code contract, `blocked-by` parsing, priority ordering, and
# the scope/goal filters were enforced by nobody.
#
# THIS IS A CHARACTERIZATION SUITE, and that is deliberate (plan 057's backlog
# amendment of 2026-07-31 reordered it to land BEFORE 054/055). It pins what the
# picker does TODAY, including behavior that is known-wrong. Plan 055 rewrites
# the picker's internals — including a recursive `cycle_dfs` port whose silent
# failure mode is a missed cycle, i.e. a picker that never terminates. Without a
# net underneath it, that rewrite is unverifiable.
#
# Cases that pin a KNOWN DEFECT are marked `CHARACTERIZATION`. They assert
# today's behavior so the rewrite that fixes them must come here and flip the
# assertion deliberately, in the open, instead of changing the picker silently.
# Do NOT "fix" a CHARACTERIZATION case by loosening it; either the defect is
# fixed (flip the assertion) or it is not (leave it pinned).
#
# Exit codes are asserted against the sourced lib.sh CONSTANTS, never bare
# numbers, so a renumbering fails loudly here rather than drifting.
#
# Every case builds its own throwaway git repo under mktemp; the suite asserts
# it is not operating on the mstack checkout before it writes a single fixture,
# because a picker suite that scribbled in docs/plans/ would be worse than none.
#
# Usage: bash skills/mstack-run/scripts/pick-next-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PN="$SCRIPT_DIR/pick-next.sh"
# shellcheck source=skills/mstack-run/scripts/lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

CLEAN=()
cleanup() { [ "${#CLEAN[@]}" -gt 0 ] && rm -rf "${CLEAN[@]}"; return 0; }
trap cleanup EXIT
# One suite root, created and registered HERE in the parent shell. new_repo runs
# inside $(...) — a subshell — so anything it appends to CLEAN is lost when the
# subshell exits; registering per-fixture dirs there leaked one dir per case.
# Every fixture repo and temp file lives under SUITE_TMP, so one rm covers all.
SUITE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/pick-next-smoke-XXXXXX")" \
  || { echo "[pick-next-smoke] FAIL: mktemp failed" >&2; exit 1; }
SUITE_TMP="$(cd "$SUITE_TMP" && pwd -P)"
CLEAN+=("$SUITE_TMP")
PASSED=0
fail() { echo "[pick-next-smoke] FAIL: $*" >&2; exit 1; }
ok()   { PASSED=$((PASSED + 1)); echo "[pick-next-smoke] ok: $*"; }

[ -f "$PN" ] || fail "pick-next.sh not found at $PN"

# The checkout we must never touch.
MSTACK_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null || true)"

# --- Harness ----------------------------------------------------------------

# new_repo: a fresh git repo with an empty docs/plans/. Echoes Git's root in
# Bash's physical path form, matching the shared repo_root resolver even when
# Windows Git and Bash spell the temporary directory differently.
new_repo() {
  local t
  # Under SUITE_TMP (not itself a repo), so the fixture is its own toplevel.
  t="$(mktemp -d "$SUITE_TMP/repo-XXXXXX")" || fail "mktemp failed"
  mkdir -p "$t/docs/plans"
  ( cd "$t" && git init -q && git config user.email s@e.com && git config user.name s ) \
    || fail "git init failed in $t"
  # Fixture guard: if this ever resolves to the mstack checkout, abort before
  # writing anything.
  local top
  top="$(git -C "$t" rev-parse --show-toplevel 2>/dev/null)" || fail "fixture root is unreadable"
  top="$(cd "$top" && pwd -P)" || fail "fixture root cannot be canonicalized"
  [ "$top" -ef "$t" ] || fail "fixture repo toplevel is '$top', expected '$t'"
  [ -n "$MSTACK_ROOT" ] && [ "$top" -ef "$MSTACK_ROOT" ] \
    && fail "REFUSING to run: fixture resolved to the mstack checkout ($top)"
  printf '%s\n' "$top"
}

# plan <repo> <filename>  — body on stdin.
plan() { cat > "$1/docs/plans/$2"; }

# run_pick <repo> [args...] — sets OUT (stdout), ERR (stderr), RC (exit code).
OUT="" ERR="" RC=0
run_pick() {
  local repo="$1"; shift
  local errf
  errf="$(mktemp "$SUITE_TMP/err-XXXXXX")" || fail "mktemp failed"
  OUT="$( cd "$repo" && bash "$PN" "$@" 2>"$errf" )" && RC=0 || RC=$?
  ERR="$(cat "$errf")"
  rm -f "$errf"
}

# --- 1. exit 0: a pending, unblocked plan is picked and its PATH is stdout ---
# The path is the whole product: mstack-run reads stdout and opens that file.
R="$(new_repo)"
plan "$R" 001-done.md <<'P'
---
id: 001
title: already finished
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 002-next.md <<'P'
---
id: 002
title: the one to pick
status: pending
blocked-by: [001]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "expected EXIT_PLAN_FOUND ($EXIT_PLAN_FOUND) for an unblocked plan, got $RC (stderr: $ERR)"
[ "$OUT" = "$R/docs/plans/002-next.md" ] || fail "stdout must be the chosen plan's path, got '$OUT'"
ok "a pending plan whose deps are done is picked, exit $EXIT_PLAN_FOUND, path on stdout"

# --- 2. exit 10: nothing to pick -------------------------------------------
R="$(new_repo)"
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_DONE" ] || fail "empty docs/plans must exit EXIT_ALL_DONE ($EXIT_ALL_DONE), got $RC"
[ -z "$OUT" ] || fail "exit $EXIT_ALL_DONE must print no path, got '$OUT'"
[ "$ERR" = "all plans done" ] || fail "an empty backlog must say 'all plans done', got '$ERR'"
ok "an empty backlog exits EXIT_ALL_DONE ($EXIT_ALL_DONE) with empty stdout"

R="$(new_repo)"
plan "$R" 001-a.md <<'P'
---
id: 001
title: a
status: done
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_DONE" ] || fail "an all-done backlog must exit EXIT_ALL_DONE, got $RC"
[ "$ERR" = "all plans done" ] || fail "an all-done backlog must say 'all plans done', got '$ERR'"
ok "a backlog where every plan is done exits EXIT_ALL_DONE ($EXIT_ALL_DONE)"

# --- 3. exit 11: a scoped id with no plan file ------------------------------
R="$(new_repo)"
plan "$R" 050-a.md <<'P'
---
id: 050
title: a
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R" 999
[ "$RC" -eq "$EXIT_SCOPED_NOT_FOUND" ] || fail "a scoped id with no file must exit EXIT_SCOPED_NOT_FOUND ($EXIT_SCOPED_NOT_FOUND), got $RC"
grep -q '999' <<< "$ERR" || fail "the diagnostic must name the missing id: $ERR"
ok "a scoped id that matches no plan exits EXIT_SCOPED_NOT_FOUND ($EXIT_SCOPED_NOT_FOUND) and names it"

# --- 4. exit 12 (scoped): blocked by an out-of-scope dep --------------------
# The distinction that matters to the runner: "your scope cannot progress"
# is not "you are finished". Conflating them makes a stuck run look successful.
R="$(new_repo)"
plan "$R" 060-dep.md <<'P'
---
id: 060
title: the dependency, left out of scope
status: pending
blocked-by: []
needs-review: none
---
P
plan "$R" 061-b.md <<'P'
---
id: 061
title: scoped but blocked
status: pending
blocked-by: [060]
needs-review: none
---
P
run_pick "$R" 061
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "an out-of-scope dep must exit EXIT_ALL_BLOCKED ($EXIT_ALL_BLOCKED), got $RC"
grep -q '60' <<< "$ERR" || fail "the diagnostic must name the blocking dep: $ERR"
[ -z "$OUT" ] || fail "exit $EXIT_ALL_BLOCKED must print no path, got '$OUT'"
ok "a scoped plan blocked by an out-of-scope dep exits EXIT_ALL_BLOCKED ($EXIT_ALL_BLOCKED)"

# --- 5. exit 12 (unscoped): nothing pickable is not "all plans done" -------
# Same repo shape, no scope filter: the backlog cannot progress (061 is blocked,
# 060 is review-gated). Reporting that as "all plans done" would end a stuck
# run as a success, so the picker exits 12 with a count line and one line per
# plan naming why it cannot run, in bucket order.
R="$(new_repo)"
plan "$R" 060-gated.md <<'P'
---
id: 060
title: review-gated, cannot be picked
status: pending
blocked-by: []
needs-review: eng
---
P
plan "$R" 061-blocked.md <<'P'
---
id: 061
title: blocked on the gated plan
status: pending
blocked-by: [060]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] \
  || fail "an unscoped dep-blocked + review-gated backlog must exit EXIT_ALL_BLOCKED ($EXIT_ALL_BLOCKED), got $RC (stderr: $ERR)"
[ -z "$OUT" ] || fail "exit $EXIT_ALL_BLOCKED must print no path, got '$OUT'"
expected="nothing to pick: 1 dependency-blocked, 1 review-gated, 0 status-blocked, 0 retry-capped
  061: blocked on the gated plan - waits on 060: review-gated, cannot be picked (pending)
  060: review-gated, cannot be picked - needs-review: eng"
[ "$ERR" = "$expected" ] || fail "unexpected all-blocked diagnosis:
$ERR"
ok "an unscoped, dep-blocked + review-gated backlog exits EXIT_ALL_BLOCKED ($EXIT_ALL_BLOCKED) with counts and one line per plan"

# --- 6. exit 13: a 2-node dependency cycle ---------------------------------
# The one that must never regress silently: a missed cycle is a picker that
# never terminates.
R="$(new_repo)"
plan "$R" 020-a.md <<'P'
---
id: 020
title: a
status: pending
blocked-by: [021]
needs-review: none
---
P
plan "$R" 021-b.md <<'P'
---
id: 021
title: b
status: pending
blocked-by: [020]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_CYCLE" ] || fail "a 2-node cycle must exit EXIT_CYCLE ($EXIT_CYCLE), got $RC (stderr: $ERR)"
grep -qi 'cycle' <<< "$ERR" || fail "the diagnostic must say it found a cycle: $ERR"
grep -q '20' <<< "$ERR" || fail "the diagnostic must name the nodes on the cycle: $ERR"
ok "a 2-node dependency cycle exits EXIT_CYCLE ($EXIT_CYCLE) and names the nodes"

# --- 7. exit 14: duplicate (goal, id) --------------------------------------
R="$(new_repo)"
plan "$R" 030-a.md <<'P'
---
id: 030
title: a
status: pending
blocked-by: []
goal: g
needs-review: none
---
P
plan "$R" 030-b.md <<'P'
---
id: 030
title: b
status: pending
blocked-by: []
goal: g
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_DUPLICATE_IDS" ] || fail "a duplicate (goal,id) must exit EXIT_DUPLICATE_IDS ($EXIT_DUPLICATE_IDS), got $RC"
grep -q '030-a.md' <<< "$ERR" || fail "the diagnostic must name both colliding files: $ERR"
grep -q '030-b.md' <<< "$ERR" || fail "the diagnostic must name both colliding files: $ERR"
ok "two plans sharing a (goal,id) exit EXIT_DUPLICATE_IDS ($EXIT_DUPLICATE_IDS) and name both files"

# Positive control: identity is (goal, id), so the same id under DIFFERENT
# goals is legal. Without this, case 7 would also pass if the picker rejected
# every repeated id outright.
R="$(new_repo)"
plan "$R" 030-a.md <<'P'
---
id: 030
title: a
status: pending
blocked-by: []
goal: g1
needs-review: none
---
P
plan "$R" 030-b.md <<'P'
---
id: 030
title: b
status: pending
blocked-by: []
goal: g2
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "the same id under different goals is NOT a duplicate, got $RC (stderr: $ERR)"
ok "the same id under two different goals is not a duplicate (identity is (goal,id))"

# --- 8. exit 15: --goal names a slug no plan declares -----------------------
R="$(new_repo)"
plan "$R" 040-a.md <<'P'
---
id: 040
title: a
status: pending
blocked-by: []
goal: known
needs-review: none
---
P
run_pick "$R" --goal nosuchgoal
[ "$RC" -eq "$EXIT_GOAL_NOT_FOUND" ] || fail "an undeclared goal must exit EXIT_GOAL_NOT_FOUND ($EXIT_GOAL_NOT_FOUND), got $RC"
grep -q 'nosuchgoal' <<< "$ERR" || fail "the diagnostic must name the goal: $ERR"
ok "--goal with a slug no plan declares exits EXIT_GOAL_NOT_FOUND ($EXIT_GOAL_NOT_FOUND)"

# --- 9. blocked-by parsing: bare, zero-padded, and cross-goal --------------
# A dep that silently fails to resolve does not error — it just makes the plan
# permanently unpickable, which reads exactly like "not ready yet".
R="$(new_repo)"
plan "$R" 001-done.md <<'P'
---
id: 1
title: done with an unpadded id
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 002-padded.md <<'P'
---
id: 002
title: depends on 001, zero-padded both ways
status: pending
blocked-by: [001]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "a zero-padded dep must match an unpadded done id, got $RC (stderr: $ERR)"
[ "$OUT" = "$R/docs/plans/002-padded.md" ] || fail "expected 002 to be pickable, got '$OUT'"
ok "blocked-by [001] resolves against a done plan whose id: is 1 (zero-padding normalizes both sides)"

R="$(new_repo)"
plan "$R" 080-auth.md <<'P'
---
id: 080
title: auth dep, another goal
status: done
goal: auth
blocked-by: []
needs-review: none
---
P
plan "$R" 081-x.md <<'P'
---
id: 081
title: cross-goal dependent
status: pending
goal: main
blocked-by: [auth:080]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "a satisfied cross-goal dep must not block, got $RC (stderr: $ERR)"
[ "$OUT" = "$R/docs/plans/081-x.md" ] || fail "expected 081 to be picked, got '$OUT'"
ok "blocked-by [auth:080] resolves cross-goal against a done plan in goal 'auth'"

# Negative half: the goal qualifier is load-bearing. An UNMET cross-goal dep
# must keep the plan blocked, or the case above passes for the wrong reason.
plan "$R" 082-y.md <<'P'
---
id: 082
title: unmet cross-goal dependent
status: pending
goal: main
blocked-by: [auth:999]
needs-review: none
---
P
run_pick "$R" 082
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "an unmet cross-goal dep must block, got $RC (stderr: $ERR)"
grep -q 'auth|999' <<< "$ERR" || fail "the diagnostic must name the unmet cross-goal dep: $ERR"
ok "an unmet cross-goal dep (auth:999) leaves the plan blocked (EXIT_ALL_BLOCKED)"

# --- 10. Quoted dependency tokens fail loudly -------------------------------
R="$(new_repo)"
plan "$R" 001-done.md <<'P'
---
id: 001
title: done
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 005-quoted.md <<'P'
---
id: 005
title: dep written with quotes
status: pending
blocked-by: ["001"]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -ne 0 ] || fail "a quoted dependency token must fail loudly"
grep -q '005-quoted.md' <<< "$ERR" || fail "the diagnostic must name the offending plan: $ERR"
ok "blocked-by with a quoted token fails loudly and names the plan"

# --- 11. Garbage dependency tokens fail loudly ------------------------------
R="$(new_repo)"
plan "$R" 010-garbage.md <<'P'
---
id: 010
title: garbage dep token
status: pending
blocked-by: [nonsense-token]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -ne 0 ] || fail "an unparseable dependency token must fail loudly"
grep -q '010-garbage.md' <<< "$ERR" || fail "the diagnostic must name the offending plan: $ERR"
ok "an unparseable dependency token fails loudly"

# --- 12. Dependency tokens are data, never shell ----------------------------
R="$(new_repo)"
cat > "$R/docs/plans/011-inject.md" <<PINJ
---
id: 011
title: injection payload in blocked-by
status: pending
blocked-by: [\$(id>PWNED)]
needs-review: none
---
PINJ
[ -e "$R/PWNED" ] && fail "fixture is dirty: PWNED existed before the run"
run_pick "$R"
[ "$RC" -ne 0 ] || fail "an injection-shaped dependency token must fail"
[ ! -e "$R/PWNED" ] || fail "blocked-by executed a shell payload"
ok "blocked-by rejects injection-shaped data without side effects"

# --- 13. Priority: lower priority: beats lower id: -------------------------
R="$(new_repo)"
plan "$R" 100-low-id.md <<'P'
---
id: 100
title: lower id, no priority (defaults to id 100)
status: pending
blocked-by: []
needs-review: none
---
P
plan "$R" 200-high-id.md <<'P'
---
id: 200
title: higher id but explicit priority 1
status: pending
blocked-by: []
priority: 1
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "expected a pick, got $RC (stderr: $ERR)"
[ "$OUT" = "$R/docs/plans/200-high-id.md" ] \
  || fail "priority 1 must beat an id-defaulted 100, got '$OUT'"
ok "an explicit lower priority: beats a lower id:"

# Absent priority defaults to the id, so among two priority-less plans the
# lower id wins.
R="$(new_repo)"
plan "$R" 100-a.md <<'P'
---
id: 100
title: lower id
status: pending
blocked-by: []
needs-review: none
---
P
plan "$R" 200-b.md <<'P'
---
id: 200
title: higher id
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$OUT" = "$R/docs/plans/100-a.md" ] || fail "absent priority must default to id (lower id wins), got '$OUT'"
ok "an absent priority: defaults to id:, so the lower id wins"

# --- 14. Non-numeric priorities fail loudly ---------------------------------
R="$(new_repo)"
plan "$R" 011-badpri.md <<'P'
---
id: 011
title: non-numeric priority
status: pending
blocked-by: []
priority: high
needs-review: none
---
P
plan "$R" 012-goodpri.md <<'P'
---
id: 012
title: numeric priority
status: pending
blocked-by: []
priority: 5
needs-review: none
---
P
run_pick "$R"
[ "$RC" -ne 0 ] || fail "a non-numeric priority must fail loudly"
grep -q '011-badpri.md' <<< "$ERR" || fail "the diagnostic must name the offending plan: $ERR"
ok "a non-numeric priority fails loudly and names the plan"

# --- 15. Filters: needs-review gates a plan out ----------------------------
R="$(new_repo)"
plan "$R" 070-gated.md <<'P'
---
id: 070
title: awaiting eng review
status: pending
blocked-by: []
needs-review: eng
---
P
plan "$R" 071-open.md <<'P'
---
id: 071
title: reviewed
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$OUT" = "$R/docs/plans/071-open.md" ] \
  || fail "a needs-review: eng plan must be skipped even though its id is lower, got '$OUT'"
ok "a plan with needs-review: eng is skipped in favour of a reviewed one"

# The skip leaves a note so an operator can tell "gated" from "absent".
[ "$RC" -eq "$EXIT_PLAN_FOUND" ] || fail "expected a pick, got $RC (stderr: $ERR)"
[ "$ERR" = "070: awaiting eng review - skipped, needs-review: eng" ] \
  || fail "the review skip must leave exactly one note naming the gated plan, got '$ERR'"
ok "the review-gated skip writes one stderr note naming the gated plan"

# A gated plan outside the scope is not considered, so it earns no note.
run_pick "$R" 071
[ "$OUT" = "$R/docs/plans/071-open.md" ] || fail "a scope of 071 must pick 071, got '$OUT' (rc $RC)"
[ -z "$ERR" ] || fail "a gated plan outside the scope must print no skip note, got '$ERR'"
ok "a gated plan outside the scope prints no skip note"

# --- 15b. exit 12: a failed dependency is named, not reported as done ------
R="$(new_repo)"
plan "$R" 001-root.md <<'P'
---
id: 001
title: root
status: failed
blocked-by: []
needs-review: none
---
P
plan "$R" 002-dependent.md <<'P'
---
id: 002
title: dependent
status: pending
blocked-by: [001]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "a plan behind a failed dependency must exit EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
expected="nothing to pick: 1 dependency-blocked, 0 review-gated, 0 status-blocked, 0 retry-capped
  002: dependent - waits on 001: root (failed)"
[ "$ERR" = "$expected" ] || fail "unexpected failed-dependency diagnosis:
$ERR"
ok "a plan behind a failed dependency exits EXIT_ALL_BLOCKED and names the failed plan"

# A dependency no plan file carries is named by its goal-qualified id; an empty
# goal omits the qualifier.
plan "$R" 003-orphan.md <<'P'
---
id: 003
title: orphan
status: pending
goal: main
blocked-by: [auth:999]
needs-review: none
---
P
plan "$R" 004-orphan-bare.md <<'P'
---
id: 004
title: bare orphan
status: pending
blocked-by: [998]
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "missing dependencies must exit EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
grep -Fxq '  003: orphan - waits on auth:999 (no such plan)' <<< "$ERR" \
  || fail "a missing cross-goal dependency must read 'waits on auth:999 (no such plan)': $ERR"
grep -Fxq '  004: bare orphan - waits on 998 (no such plan)' <<< "$ERR" \
  || fail "a missing dependency with no goal must read 'waits on 998 (no such plan)': $ERR"
ok "a dependency with no plan file is named as <goal>:<id> (no such plan), goal omitted when empty"

# --- 15c. exit 12: held statuses are status-blocked ------------------------
R="$(new_repo)"
plan "$R" 001-done.md <<'P'
---
id: 001
title: finished
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 002-held.md <<'P'
---
id: 002
title: held
status: blocked
blocked-by: []
needs-review: none
---
P
plan "$R" 003-crashed.md <<'P'
---
id: 003
title: left running
status: in-progress
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "blocked + in-progress plans must exit EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
expected="nothing to pick: 0 dependency-blocked, 0 review-gated, 2 status-blocked, 0 retry-capped
  002: held - status: blocked
  003: left running - status: in-progress"
[ "$ERR" = "$expected" ] || fail "unexpected held-status diagnosis:
$ERR"
ok "blocked and in-progress plans beside done ones exit EXIT_ALL_BLOCKED as status-blocked"

# --- 15d. a plan both gated and dependency-blocked counts once -------------
R="$(new_repo)"
plan "$R" 001-dep.md <<'P'
---
id: 001
title: unfinished dependency
status: blocked
blocked-by: []
needs-review: none
---
P
plan "$R" 002-both.md <<'P'
---
id: 002
title: gated and waiting
status: pending
blocked-by: [001]
needs-review: eng
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "expected EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
expected="nothing to pick: 0 dependency-blocked, 1 review-gated, 1 status-blocked, 0 retry-capped
  002: gated and waiting - needs-review: eng
  001: unfinished dependency - status: blocked"
[ "$ERR" = "$expected" ] || fail "a gated, dependency-blocked plan must count as review-gated only:
$ERR"
ok "a plan that is both review-gated and dependency-blocked counts once, as review-gated"

# --- 15e. terminal statuses never count as blocked -------------------------
# The control that keeps skipped (and failed) plans out of the diagnosis:
# without it, counting `skipped` as blocked would pass every other case.
R="$(new_repo)"
plan "$R" 001-skipped.md <<'P'
---
id: 001
title: skipped
status: skipped
blocked-by: []
needs-review: none
---
P
plan "$R" 002-done.md <<'P'
---
id: 002
title: done
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 003-failed.md <<'P'
---
id: 003
title: failed
status: failed
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_DONE" ] || fail "a skipped/done/failed backlog must exit EXIT_ALL_DONE, got $RC (stderr: $ERR)"
[ "$ERR" = "all plans done" ] || fail "expected 'all plans done', got '$ERR'"
ok "a backlog of skipped, done and failed plans still exits EXIT_ALL_DONE"

# --- 15f. scoped: a held plan is blocked, a terminal scope is done ---------
R="$(new_repo)"
plan "$R" 001-held.md <<'P'
---
id: 001
title: held by a readiness gate
status: blocked
blocked-by: []
needs-review: none
---
P
plan "$R" 002-finished.md <<'P'
---
id: 002
title: finished
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 003-gave-up.md <<'P'
---
id: 003
title: gave up
status: skipped
blocked-by: []
needs-review: none
---
P
run_pick "$R" 1
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "a scope whose only plan is blocked must exit EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
expected="nothing to pick: 0 dependency-blocked, 0 review-gated, 1 status-blocked, 0 retry-capped
  001: held by a readiness gate - status: blocked"
[ "$ERR" = "$expected" ] || fail "unexpected scoped diagnosis:
$ERR"
ok "a scoped run whose only plan is status: blocked exits EXIT_ALL_BLOCKED, not all scoped plans done"

run_pick "$R" 2,3
[ "$RC" -eq "$EXIT_ALL_DONE" ] || fail "a scope of done and skipped plans must exit EXIT_ALL_DONE, got $RC (stderr: $ERR)"
[ "$ERR" = "all scoped plans done" ] || fail "expected 'all scoped plans done', got '$ERR'"
ok "a scope of done and skipped plans still exits EXIT_ALL_DONE with 'all scoped plans done'"

# --- 15g. --goal classifies only plans in that goal ------------------------
R="$(new_repo)"
plan "$R" 001-mine.md <<'P'
---
id: 001
title: mine
status: done
goal: mine
blocked-by: []
needs-review: none
---
P
plan "$R" 002-theirs.md <<'P'
---
id: 002
title: theirs, gated
status: pending
goal: theirs
blocked-by: []
needs-review: eng
---
P
run_pick "$R" --goal mine
[ "$RC" -eq "$EXIT_ALL_DONE" ] || fail "a gated plan in another goal must not block --goal mine, got $RC (stderr: $ERR)"
[ "$ERR" = "all plans done" ] || fail "expected 'all plans done', got '$ERR'"
ok "--goal ignores a gated plan in another goal"

plan "$R" 003-mine-open.md <<'P'
---
id: 003
title: mine, open
status: pending
goal: mine
blocked-by: []
needs-review: none
---
P
run_pick "$R" --goal mine
[ "$OUT" = "$R/docs/plans/003-mine-open.md" ] || fail "--goal mine must pick 003, got '$OUT' (rc $RC)"
[ -z "$ERR" ] || fail "a gated plan in another goal must print no skip note, got '$ERR'"
ok "a gated plan in another goal prints no skip note"

# --- 16. Filters: a numeric scope selects only in-scope plans --------------
R="$(new_repo)"
plan "$R" 060-a.md <<'P'
---
id: 060
title: a
status: pending
blocked-by: []
needs-review: none
---
P
plan "$R" 061-b.md <<'P'
---
id: 061
title: b
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R" 061
[ "$OUT" = "$R/docs/plans/061-b.md" ] \
  || fail "a scope of 061 must select 061 even though 060 sorts first, got '$OUT'"
ok "a numeric scope filter selects only the in-scope plan"

run_pick "$R" 061,060
[ "$OUT" = "$R/docs/plans/060-a.md" ] || fail "a multi-id scope must still apply the ordering rules, got '$OUT'"
ok "a CSV scope keeps normal priority/id ordering within the scope"

run_pick "$R" 0061
[ "$OUT" = "$R/docs/plans/061-b.md" ] || fail "a zero-padded scope token must match, got '$OUT'"
ok "a zero-padded scope token (0061) matches plan 061"

# --- 17. Filters: --goal selects only the matching goal --------------------
R="$(new_repo)"
plan "$R" 040-known.md <<'P'
---
id: 040
title: in goal known
status: pending
blocked-by: []
goal: known
needs-review: none
---
P
plan "$R" 041-other.md <<'P'
---
id: 041
title: in goal other, and it would win on priority
status: pending
blocked-by: []
goal: other
priority: 1
needs-review: none
---
P
run_pick "$R" --goal known
[ "$OUT" = "$R/docs/plans/040-known.md" ] \
  || fail "--goal known must select 040 even though 041 has a better priority, got '$OUT'"
ok "--goal selects only plans declaring that goal, ignoring better-priority plans elsewhere"

# Control: without the filter the better priority wins, proving the case above
# was decided by the goal filter and not by ordering.
run_pick "$R"
[ "$OUT" = "$R/docs/plans/041-other.md" ] || fail "unfiltered, priority 1 should win, got '$OUT'"
ok "unfiltered, the same repo picks the priority-1 plan (the goal filter was what decided the previous case)"

# --- 18. plans-dir resolution: an empty docs/plans/ shadows plans/ ---------
# `[ -d docs/plans ] || PLANS_DIR=plans` tests for EXISTENCE, not content, so a
# leftover empty docs/plans/ hides a fully populated plans/ and the backlog
# reports itself done. Pinned as a repro. (Plan 056, which would have made the
# resolution content-aware, is `status: skipped`, so this is current-and-staying
# behavior until someone deliberately revisits it.)
R="$(new_repo)"
mkdir -p "$R/plans"
cat > "$R/plans/090-a.md" <<'P'
---
id: 090
title: in the legacy plans/ dir
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$RC" -eq "$EXIT_ALL_DONE" ] \
  || fail "CHARACTERIZATION drift: empty docs/plans/ no longer shadows plans/ (exit $RC) — plan 056 was skipped, so this change was not planned; re-derive."
ok "CHARACTERIZATION: an empty docs/plans/ shadows a populated plans/ and reports EXIT_ALL_DONE (plan 056, skipped)"

# Control: with no docs/plans/ at all, the legacy plans/ dir IS used — so the
# case above is about the shadowing, not about plans/ being unsupported.
R="$(new_repo)"
rmdir "$R/docs/plans" "$R/docs"
mkdir -p "$R/plans"
cat > "$R/plans/090-a.md" <<'P'
---
id: 090
title: in the legacy plans/ dir
status: pending
blocked-by: []
needs-review: none
---
P
run_pick "$R"
[ "$OUT" = "$R/plans/090-a.md" ] || fail "with no docs/plans/, the legacy plans/ dir must be used, got '$OUT' (rc $RC)"
ok "with no docs/plans/ present, the legacy plans/ directory is used"

# --- 19. done plans in archive/ still satisfy dependencies -----------------
# Completed plans are archived out of docs/plans/; if the picker stopped seeing
# them, every dependent plan in the backlog would deadlock at once.
R="$(new_repo)"
mkdir -p "$R/docs/plans/archive"
cat > "$R/docs/plans/archive/001-archived.md" <<'P'
---
id: 001
title: archived and done
status: done
blocked-by: []
needs-review: none
---
P
plan "$R" 002-dependent.md <<'P'
---
id: 002
title: depends on the archived plan
status: pending
blocked-by: [001]
needs-review: none
---
P
run_pick "$R"
[ "$OUT" = "$R/docs/plans/002-dependent.md" ] \
  || fail "a dep satisfied by an ARCHIVED done plan must unblock, got '$OUT' (rc $RC, stderr: $ERR)"
ok "a done plan in docs/plans/archive/ satisfies a dependency"

# --- 20. attempts cap: a pending plan at retry_cap is never picked (plan 074) -
# Step 7b writes `failed` at the cap, so a plan only sits `pending` at or over
# it after a hand edit; the picker is the backstop that stops it looping. With
# no config the cap is 3.
R="$(new_repo)"
plan "$R" 070-capped.md <<'P'
---
id: 070
title: already failed three times
status: pending
blocked-by: []
needs-review: none
attempts: 3
---
P
plan "$R" 071-retry.md <<'P'
---
id: 071
title: failed twice, one attempt left
status: pending
blocked-by: []
needs-review: none
attempts: 2
---
P
run_pick "$R"
[ "$OUT" = "$R/docs/plans/071-retry.md" ] \
  || fail "the plan below the cap (attempts: 2) must win over the lower-id capped plan, got '$OUT' (rc $RC, stderr: $ERR)"
ok "a pending plan with attempts at retry_cap is skipped; one below the cap is still picked"

rm "$R/docs/plans/071-retry.md"
run_pick "$R"
[ -z "$OUT" ] || fail "with only a capped plan the picker must print no path, got '$OUT'"
[ "$RC" -eq "$EXIT_ALL_BLOCKED" ] || fail "with only a capped plan the picker must exit EXIT_ALL_BLOCKED, got $RC (stderr: $ERR)"
expected="nothing to pick: 0 dependency-blocked, 0 review-gated, 0 status-blocked, 1 retry-capped
  070: already failed three times - attempts: 3, cap 3"
[ "$ERR" = "$expected" ] || fail "unexpected retry-capped diagnosis:
$ERR"
ok "with only a capped pending plan the picker exits EXIT_ALL_BLOCKED and names the cap"

echo "[pick-next-smoke] all $PASSED checks passed"
