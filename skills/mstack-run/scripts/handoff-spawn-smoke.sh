#!/usr/bin/env bash
# Smoke test for handoff.sh spawn role carry-forward, cctrl failure surfacing,
# and the restore subcommand. Uses a fake `cctrl` on PATH: no real session is
# ever started or closed.
#
# Usage: bash skills/mstack-run/scripts/handoff-spawn-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HANDOFF="$SCRIPT_DIR/handoff.sh"

command -v jq >/dev/null 2>&1 || { echo "[handoff-spawn-smoke] jq required" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/handoff-spawn-smoke-XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PASSED=0
fail() { echo "[handoff-spawn-smoke] FAIL: $*" >&2; exit 1; }
ok() { PASSED=$((PASSED + 1)); echo "[handoff-spawn-smoke] ok: $*"; }
has() { case "$1" in *"$2"*) ;; *) fail "$3 (missing '$2' in: $1)" ;; esac; }
lacks() { case "$1" in *"$2"*) fail "$3 (unexpected '$2' in: $1)" ;; *) ;; esac; }

# --- fake cctrl ---------------------------------------------------------------
BIN="$TMP/bin"
FAKE="$TMP/fake"
mkdir -p "$BIN" "$FAKE"
cat > "$BIN/cctrl" <<'SH'
#!/usr/bin/env bash
d="$FAKE_CCTRL_DIR"
case "$1 ${2:-}" in
  "session current") cat "$d/current.json" ;;
  "peer ls")
    [ -e "$d/peer_fail" ] && { echo "peer ls broke" >&2; exit 1; }
    cat "$d/peers.json" ;;
  "session ls") cat "$d/sessions.json" ;;
  "start "*)
    shift
    printf '%s\n' "$*" >> "$d/start.log"
    rc="$(cat "$d/start_rc" 2>/dev/null || echo 0)"
    [ -s "$d/start_stderr" ] && cat "$d/start_stderr" >&2
    echo "fake start stdout"
    if [ "$rc" -eq 0 ]; then
      n="$(wc -l < "$d/start.log" | tr -d ' ')"
      jq --arg n "TMUX--ms--new-$n" '. + [{name: $n}]' "$d/sessions.json" > "$d/s.tmp"
      mv "$d/s.tmp" "$d/sessions.json"
    fi
    exit "$rc" ;;
  *) echo "fake cctrl: unexpected $*" >&2; exit 64 ;;
esac
SH
chmod +x "$BIN/cctrl"

# --- fixture repo -----------------------------------------------------------
REPO="$TMP/repo"
mkdir -p "$REPO/.mstack/handoffs"
git -C "$REPO" init -q
printf '# Comet handoff\n' > "$REPO/.mstack/handoffs/2026-12-07-handoff-01-comet-orch.md"

SESSION="TMUX--ms--orch-comet--2"

setup_case() {
  # $1 = role JSON for the derived row (e.g. '"role":"orchestrator","orch_kind":"repo"')
  local role_json="$1"
  rm -f "$FAKE/start.log" "$FAKE/start_rc" "$FAKE/start_stderr" "$FAKE/peer_fail"
  printf '[{"name":"%s"}]\n' "$SESSION" > "$FAKE/sessions.json"
  printf '{"session":"%s","target":"@comet","agent":"claude","cwd":"%s","managed":true,"can_close_self":true}\n' \
    "$SESSION" "$REPO" > "$FAKE/current.json"
  # A manual row without a role for the same session must be ignored.
  printf '{"peers":[{"name":"manual","session":"%s","agent":"claude"},{"name":"%s","session":"%s","agent":"claude",%s},{"name":"other","session":"TMUX--ms--other","role":"orchestrator","orch_kind":"fleet"}]}\n' \
    "$SESSION" "$SESSION" "$SESSION" "$role_json" > "$FAKE/peers.json"
}

run_spawn() {
  local rc=0
  OUT="$(cd "$REPO" && PATH="$BIN:$PATH" FAKE_CCTRL_DIR="$FAKE" \
    CCTRL_SESSION_NAME="$SESSION" CCTRL_SESSION_TARGET="@comet" CCTRL_AGENT=claude \
    bash "$HANDOFF" spawn comet-orch "$@" 2>&1)" || rc=$?
  RC="$rc"
  ARGS="$(cat "$FAKE/start.log" 2>/dev/null || true)"
}

# 1. repo orchestrator
setup_case '"role":"orchestrator","orch_kind":"repo"'
run_spawn
[ "$RC" -eq 0 ] || fail "repo spawn exited $RC: $OUT"
has "$OUT" "spawn_role=orchestrator:repo" "repo role reported"
has "$OUT" "spawn_ok=true" "repo spawn ok"
has "$ARGS" "--orch-kind repo" "repo kind passed"
has "$ARGS" "--agent claude" "agent passed"
has "$ARGS" "--no-input" "no-input passed"
has "$ARGS" "@comet -d" "target and detach passed"
lacks "$ARGS" "--succeeds" "repo successor has no --succeeds"
ok "repo orchestrator -> --orch-kind repo"

# 2. fleet manager
setup_case '"role":"orchestrator","orch_kind":"fleet"'
run_spawn
[ "$RC" -eq 0 ] || fail "fleet spawn exited $RC: $OUT"
has "$OUT" "spawn_role=orchestrator:fleet" "fleet role reported"
has "$ARGS" "--orch-kind fleet --succeeds $SESSION" "fleet successor flags"
ok "fleet manager -> --orch-kind fleet --succeeds"

# 3. worker
setup_case '"role":"worker","orch_kind":null'
run_spawn
[ "$RC" -eq 0 ] || fail "worker spawn exited $RC: $OUT"
has "$OUT" "spawn_role=worker" "worker role reported"
has "$ARGS" "--role worker" "worker role passed explicitly"
lacks "$ARGS" "--orch-kind" "worker has no kind"
lacks "$ARGS" "--succeeds" "worker has no succeeds"
ok "worker -> --role worker"

# 4. peer lookup failure
setup_case '"role":"orchestrator","orch_kind":"repo"'
touch "$FAKE/peer_fail"
run_spawn
[ "$RC" -eq 0 ] || fail "unknown-role spawn exited $RC: $OUT"
has "$OUT" "spawn_role=unknown" "unknown role reported"
has "$OUT" "spawn_role_note=role could not be determined" "unknown role is not silent"
has "$OUT" "cctrl/target shortcut decides the role" "unknown role note names who decides"
lacks "$ARGS" "--orch-kind" "unknown role passes no kind"
lacks "$ARGS" "--role" "unknown role passes no role flag"
ok "peer lookup failure -> plain launch, visible note"

# 5. orchestrator with unknown kind: no kind invented
setup_case '"role":"orchestrator","orch_kind":null'
run_spawn
has "$OUT" "spawn_role=orchestrator:" "kindless orchestrator reported"
has "$ARGS" "--role orchestrator" "role passed without kind"
lacks "$ARGS" "--orch-kind" "no kind guessed"
ok "kindless orchestrator -> --role orchestrator, no guessed kind"

# 6. start exits 78: stop, ask, never retry
setup_case '"role":"orchestrator","orch_kind":null'
echo 78 > "$FAKE/start_rc"
printf 'cctrl: needs-user-decision: orchestrator-kind\nchoose repo or fleet\n' > "$FAKE/start_stderr"
run_spawn
[ "$RC" -ne 0 ] || fail "exit-78 spawn reported success"
has "$OUT" "spawn_ok=false" "78 not ok"
has "$OUT" "cctrl_exit=78" "78 exit surfaced"
has "$OUT" "reason=needs-user-decision: orchestrator-kind" "78 reason"
has "$OUT" "handoff.sh spawn comet-orch --orch-kind <chosen>" "78 action names the script redo"
has "$OUT" "cctrl_stderr=choose repo or fleet" "78 stderr surfaced"
[ "$(printf '%s\n' "$ARGS" | grep -c .)" -eq 1 ] || fail "start retried after 78: $ARGS"
ok "exit 78 -> needs-user-decision, start called once"

# 7. start exits 1 with stderr
setup_case '"role":"worker"'
echo 1 > "$FAKE/start_rc"
printf 'boom: low memory\n' > "$FAKE/start_stderr"
run_spawn
[ "$RC" -ne 0 ] || fail "failed start reported success"
has "$OUT" "cctrl_exit=1" "exit 1 surfaced"
has "$OUT" "cctrl_stderr=boom: low memory" "stderr surfaced"
lacks "$OUT" "needs-user-decision" "plain failure not mislabelled"
ok "start failure -> exit code and stderr surfaced"

# 7b. --orch-kind override: forces orchestrator over a detected worker
setup_case '"role":"worker"'
run_spawn --orch-kind repo
[ "$RC" -eq 0 ] || fail "override repo exited $RC: $OUT"
has "$OUT" "spawn_role=orchestrator:repo" "override repo role"
has "$OUT" "spawn_role_source=override" "override source reported"
has "$ARGS" "--orch-kind repo" "override repo kind passed"
lacks "$ARGS" "--role worker" "override replaces detected worker"
lacks "$ARGS" "--succeeds" "override repo has no succeeds"
# Kindless orchestrator (the exit-78 case) + override fleet: cctrl does not
# list this session as a live fleet manager, so --succeeds <self> would be
# refused with exit 65. Must be --orch-kind fleet WITHOUT --succeeds.
setup_case '"role":"orchestrator","orch_kind":null'
run_spawn --orch-kind fleet
[ "$RC" -eq 0 ] || fail "override fleet exited $RC: $OUT"
has "$ARGS" "--orch-kind fleet" "override fleet kind passed"
lacks "$ARGS" "--succeeds" "kindless orchestrator override fleet has no --succeeds"
has "$OUT" "spawn_role_detected=orchestrator:" "override reports detected role"
# A detected fleet manager keeps --succeeds even when the override is given.
setup_case '"role":"orchestrator","orch_kind":"fleet"'
run_spawn --orch-kind=fleet
[ "$RC" -eq 0 ] || fail "override fleet on detected fleet exited $RC: $OUT"
has "$ARGS" "--orch-kind fleet --succeeds $SESSION" "detected fleet keeps --succeeds"
ok "--orch-kind override (repo; fleet without --succeeds unless detected fleet)"

# 7c. invalid --orch-kind is rejected before cctrl start
setup_case '"role":"worker"'
run_spawn --orch-kind manager
[ "$RC" -ne 0 ] || fail "invalid --orch-kind accepted"
has "$OUT" "invalid --orch-kind" "invalid kind message"
[ ! -e "$FAKE/start.log" ] || fail "cctrl start called for invalid kind: $ARGS"
setup_case '"role":"worker"'
run_spawn --orch-kind=
[ "$RC" -ne 0 ] || fail "empty --orch-kind= accepted"
has "$OUT" "invalid --orch-kind" "empty kind rejected as invalid"
[ ! -e "$FAKE/start.log" ] || fail "cctrl start called for empty kind: $ARGS"
setup_case '"role":"worker"'
run_spawn --orch-kind repo --orch-kind fleet
[ "$RC" -ne 0 ] || fail "repeated --orch-kind accepted"
has "$OUT" "given more than once" "repeated kind is a usage error"
[ ! -e "$FAKE/start.log" ] || fail "cctrl start called for repeated kind: $ARGS"
ok "invalid, empty and repeated --orch-kind rejected without cctrl start"

# 8. restore
H="$REPO/.mstack/handoffs"
out="$(cd "$REPO" && bash "$HANDOFF" resume comet-orch)"
[ ! -e "$H/2026-12-07-handoff-01-comet-orch.md" ] || fail "resume did not consume"
rc=0; (cd "$REPO" && bash "$HANDOFF" restore nope >/dev/null 2>&1) || rc=$?
[ "$rc" -eq 2 ] || fail "restore of unknown summary exited $rc, want 2"
out="$(cd "$REPO" && bash "$HANDOFF" restore comet-orch)" || fail "restore failed"
has "$out" "restored=" "restore reports path"
[ "$(cat "$H/2026-12-07-handoff-01-comet-orch.md")" = "# Comet handoff" ] || fail "restored content wrong"
[ -z "$(find "$H/consumed" -type f)" ] || fail "consumed copy left behind"
# Consume again, put a fresh active one in place, and restore must refuse.
(cd "$REPO" && bash "$HANDOFF" resume comet-orch >/dev/null)
printf '# Newer\n' > "$H/2026-12-07-handoff-02-comet-orch.md"
rc=0; (cd "$REPO" && bash "$HANDOFF" restore comet-orch >/dev/null 2>&1) || rc=$?
[ "$rc" -eq 3 ] || fail "restore over active exited $rc, want 3"
[ "$(cat "$H/2026-12-07-handoff-02-comet-orch.md")" = "# Newer" ] || fail "active checkpoint changed"
[ -n "$(find "$H/consumed" -type f)" ] || fail "refused restore lost the consumed copy"
# Two active copies (ambiguous resolve, exit 3) must also refuse.
printf '# Newer two\n' > "$H/2026-12-08-handoff-01-comet-orch.md"
rc=0; (cd "$REPO" && bash "$HANDOFF" restore comet-orch >/dev/null 2>&1) || rc=$?
[ "$rc" -eq 3 ] || fail "restore with two active copies exited $rc, want 3"
[ "$(find "$H" -maxdepth 1 -name '*comet-orch.md' | grep -c .)" -eq 2 ] || fail "ambiguous restore changed active set"
[ -n "$(find "$H/consumed" -type f)" ] || fail "ambiguous refusal lost the consumed copy"
ok "restore moves consumed checkpoint back; refuses over one or two active copies"

echo "[handoff-spawn-smoke] all $PASSED cases passed"
