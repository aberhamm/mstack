#!/usr/bin/env bash
# Pick the next plan to work on.
#
# Outputs (stdout): path to the chosen plan file, or empty string if none.
# Selection rules:
#   - File must be in $PLANS_DIR (default: <repo-root>/plans).
#   - Frontmatter `status:` must be `pending`.
#   - All ids in `blocked-by:` must have `status: done` somewhere in $PLANS_DIR.
#   - Sort: lowest `priority:` first, then lowest `id:` as tiebreaker.
#   - `priority:` is optional; defaults to `id:` when absent.
#
# When nothing is picked (exit codes in lib.sh):
#   - 10: every plan considered is done, failed or skipped ("all plans done").
#   - 12: plans remain but none can run. stderr's first line counts them by
#     reason, then one line per plan names it and why. Scoped runs whose plans
#     wait on an out-of-scope dependency keep their own one-line message.
# On a pick, stderr notes each in-scope plan skipped for `needs-review`.
#
# Frontmatter is parsed leniently — single-line YAML scalars only.
# `blocked-by:` accepts inline list `[1, 2]` OR comma-separated `1, 2`.
# Anything fancier (multi-line lists, anchors) is unsupported by design.

set -euo pipefail

# Source shared library for exit code constants
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=skills/mstack-run/scripts/lib.sh
source "$SCRIPT_DIR/lib.sh"

REPO_ROOT="$(repo_root)"
# Convention: plans live in docs/plans/ (human-authored prose docs; the picker
# only considers files with YAML frontmatter declaring `status:`, so legacy
# plans without frontmatter are silently ignored).
PLANS_DIR="${PLANS_DIR:-$REPO_ROOT/docs/plans}"
[ -d "$PLANS_DIR" ] || PLANS_DIR="$REPO_ROOT/plans"

if [ ! -d "$PLANS_DIR" ]; then
  echo "all plans done" >&2
  exit "$EXIT_ALL_DONE"
fi

# Parse optional flags before positional arguments.
# Usage: pick-next.sh [--goal <slug>] [id1,id2,id3]
GOAL_FILTER=""
while [ $# -gt 0 ]; do
  case "$1" in
    --goal) GOAL_FILTER="$2"; shift 2 ;;
    *) break ;;
  esac
done
# --goal consumed; $1 is now the numeric scope CSV if any
SCOPE_FILTER="${1:-}"

# --- Name resolution pre-pass (plan 033) ---
# Scope tokens may be numeric IDs (existing fast path) or plan name/slug
# fragments resolved via resolve_plan_ref (plan 031, lib.sh). This runs
# BEFORE SCOPE_IDS_PADDED is built so a purely-numeric scope never touches
# this code path at all (SCOPE_FILTER is left completely untouched below) —
# regression-critical: a purely numeric scope must select the exact same
# file as before this change.
case "$SCOPE_FILTER" in
  *[!0-9,\ ]*)
    # Contains at least one char that isn't a digit, comma, or space: at
    # least one token is a name/slug, not a bare numeric id. Resolve each
    # non-numeric token; pass numeric tokens through untouched.
    _resolved_scope=""
    _scope_raw="${SCOPE_FILTER//,/ }"
    for _tok in $_scope_raw; do
      [ -n "$_tok" ] || continue
      case "$_tok" in
        *[!0-9]*)
          # Non-numeric token: resolve via resolve_plan_ref.
          _ref_out="" _ref_rc=0
          _ref_out="$(resolve_plan_ref "$_tok")" || _ref_rc=$?
          if [ "$_ref_rc" -eq "$EXIT_REF_AMBIGUOUS" ]; then
            # resolve_plan_ref already printed the candidate list to stderr.
            exit "$EXIT_REF_AMBIGUOUS"
          elif [ "$_ref_rc" -eq "$EXIT_REF_NOT_FOUND" ]; then
            echo "scoped name '$_tok' not found in plans/ or archive/" >&2
            exit "$EXIT_SCOPED_NOT_FOUND"
          elif [ "$_ref_rc" -ne 0 ]; then
            echo "scoped name '$_tok' failed to resolve (unexpected error, code $_ref_rc)" >&2
            exit "$EXIT_SCOPED_NOT_FOUND"
          fi
          _ref_id="${_ref_out%% *}"
          _ref_status="${_ref_out##* }"
          if [ "$_ref_status" = "archived" ]; then
            _ref_label="$(plan_label "$_ref_id" 2>/dev/null || echo "$_ref_id")"
            echo "scoped name '$_tok' matches only a completed plan: $_ref_label" >&2
            exit "$EXIT_SCOPED_NOT_FOUND"
          fi
          _resolved_scope="$_resolved_scope $_ref_id"
          ;;
        *)
          # Purely numeric token within a mixed scope: pass through as-is.
          _resolved_scope="$_resolved_scope $_tok"
          ;;
      esac
    done
    SCOPE_FILTER="$(echo "$_resolved_scope" | xargs | tr ' ' ',')"
    ;;
  *) ;;  # Empty or purely numeric (with commas/spaces): fast path, untouched.
esac

# Build a space-padded string for fast membership check: " 8 9 10 11 "
SCOPE_IDS_PADDED=""
if [ -n "$SCOPE_FILTER" ]; then
  # Normalize: replace commas with spaces, strip leading zeros for matching
  _scope_raw="${SCOPE_FILTER//,/ }"
  for _sid in $_scope_raw; do
    # Strip leading zeros for consistent matching (008 -> 8)
    _sid_num="$_sid"
    while [ "${_sid_num#0}" != "$_sid_num" ]; do _sid_num="${_sid_num#0}"; done
    _sid_num="${_sid_num:-0}"
    SCOPE_IDS_PADDED="$SCOPE_IDS_PADDED$_sid_num "
  done
  SCOPE_IDS_PADDED=" $SCOPE_IDS_PADDED"
fi

# Check scope membership for an already normalized bare ID.
in_scope() {
  [ -z "$SCOPE_FILTER" ] || [[ "$SCOPE_IDS_PADDED" == *" $1 "* ]]
}

# Parse blocked-by into goal-qualified tokens for DONE_IDS lookup. Write to
# the caller's parsed_deps; validate all non-done plans before selection.
parse_blocked_qualified() {
  local raw="$1" current_goal="$2" plan_file="$3"
  raw="${raw#[}"; raw="${raw%]}"
  raw="${raw//,/ }"
  local dep dep_goal dep_id
  local tokens=()
  IFS=$' \t' read -r -a tokens <<< "$raw"
  parsed_deps=""
  for dep in "${tokens[@]+"${tokens[@]}"}"; do
    if [[ "$dep" =~ ^[0-9]+$ ]]; then
      dep_goal="$current_goal"
      dep_id="$dep"
    elif [[ "$dep" =~ ^[a-zA-Z0-9_-]+:[0-9]+$ ]]; then
      dep_goal="${dep%%:*}"
      dep_id="${dep#*:}"
    else
      die "$plan_file: invalid blocked-by token '$dep'; use bare numeric IDs or goal:id (no quotes)"
    fi
    while [ "${dep_id#0}" != "$dep_id" ]; do dep_id="${dep_id#0}"; done
    parsed_deps="$parsed_deps${parsed_deps:+ }$dep_goal|${dep_id:-0}"
  done
}

files=()
while IFS= read -r f; do
  files+=("$f")
done < <({ find "$PLANS_DIR" -maxdepth 1 -type f -name '*.md' ! -name 'README.md'; [ ! -d "$PLANS_DIR/archive" ] || find "$PLANS_DIR/archive" -maxdepth 1 -type f -name '*.md' ! -name 'README.md'; } | sort)
recs="$(plan_records 'id status goal priority blocked-by needs-review attempts title' "${files[@]+"${files[@]}"}")" || exit "$?"

paths=() ids=() statuses=() goals=() priorities=() blocked_by=() reviews=() attempt_counts=() titles=() normalized=() deps_by_row=()
DONE_IDS=" "
n=0
while IFS=$'\037' read -r f id status goal priority blocked review attempts title; do
  [ -n "$id" ] || continue
  paths+=("$f"); ids+=("$id"); statuses+=("$status"); goals+=("$goal"); titles+=("$title")
  priorities+=("$priority"); blocked_by+=("$blocked"); reviews+=("$review")
  attempt_counts+=("$attempts")
  id_num="$id"
  while [ "${id_num#0}" != "$id_num" ]; do id_num="${id_num#0}"; done
  id_num="${id_num:-0}"
  normalized+=("$id_num")
  if [ "$status" = "done" ]; then DONE_IDS="$DONE_IDS$goal|$id_num "; fi
  n=$((n + 1))
done <<< "$recs"

# Validate identities in path order, then detect duplicate (goal, id) pairs
# with the same locale ordering used for the old diagnostic.
all_ids=""
for ((i = 0; i < n; i++)); do
  f="${paths[i]}"; id="${ids[i]}"; goal="${goals[i]}"
  [[ "$id" =~ ^[0-9]+$ ]] || die "$f: invalid id '$id'; use bare numeric IDs"
  [[ -z "$goal" || "$goal" =~ ^[a-zA-Z0-9_-]+$ ]] \
    || die "$f: invalid goal '$goal'; use letters, digits, underscores or hyphens"
  all_ids="$all_ids$goal|${normalized[i]}:$f"$'\n'
done
sorted_ids="$(sort <<< "$all_ids")"
prev_id="" prev_file=""
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  eid="${entry%%:*}"; efile="${entry#*:}"
  if [ "$eid" = "$prev_id" ]; then
    echo "duplicate plan ID $eid in: $prev_file, $efile" >&2
    exit "$EXIT_DUPLICATE_IDS"
  fi
  prev_id="$eid"; prev_file="$efile"
done <<< "$sorted_ids"

# Remember the first row per scoped argument in scope order. The same row
# decides the scoped failure report even when another goal uses the same ID.
scope_rows=()
if [ -n "$SCOPE_FILTER" ]; then
  for sid in ${SCOPE_FILTER//,/ }; do
    id_num="$sid"
    while [ "${id_num#0}" != "$id_num" ]; do id_num="${id_num#0}"; done
    id_num="${id_num:-0}"
    for ((i = 0; i < n; i++)); do
      [ "${normalized[i]}" != "$id_num" ] || break
    done
    if [ "$i" -eq "$n" ]; then
      echo "scoped ID $sid not found in plans/ or archive/" >&2
      exit "$EXIT_SCOPED_NOT_FOUND"
    fi
    scope_rows+=("$i")
  done
fi

# The indexed dependency list also serves selection and the scoped failure
# diagnostic. The flat map gives DFS a lookup by exact qualified identity.
DEPS_MAP=""
for ((i = 0; i < n; i++)); do
  parsed_deps=""
  if [ "${statuses[i]}" != "done" ]; then
    parse_blocked_qualified "${blocked_by[i]}" "${goals[i]}" "${paths[i]}"
    DEPS_MAP="$DEPS_MAP${goals[i]}|${normalized[i]}"$'\t'"$parsed_deps"$'\n'
  fi
  deps_by_row+=("$parsed_deps")
done

deps_for() {
  local key
  deps=""
  while IFS=$'\t' read -r key deps; do
    [ "$key" != "$1" ] || return 0
  done <<< "$DEPS_MAP"
}

cycle_dfs() {
  local node="$1" visited="$2" deps dep
  case " $visited " in
    *" $node "*) cycle="$visited $node"; return 0 ;;
  esac
  deps_for "$node"
  for dep in $deps; do
    case "$DONE_IDS" in *" $dep "*) continue ;; esac
    if cycle_dfs "$dep" "$visited $node"; then return 0; fi
  done
  return 1
}

for ((i = 0; i < n; i++)); do
  [ "${statuses[i]}" != "done" ] || continue
  in_scope "${normalized[i]}" || continue
  if cycle_dfs "${goals[i]}|${normalized[i]}" ""; then
    cycle="${cycle# }"
    echo "dependency cycle: ${cycle// / -> }" >&2
    exit "$EXIT_CYCLE"
  fi
done

# A plan that needs a review is skipped; the note naming it prints only when
# another plan is picked, so a no-pick's first stderr line stays its count.
# Attempts cap (plan 074): Step 7b writes `failed` at the cap, so a pending
# plan at or over it was hand-edited; skip it silently.
# Read lazily, once, so a backlog with no `attempts` never pays for config.sh.
RETRY_CAP=""
best_id="" best_pri="" best_path="" skip_notes=""
for ((i = 0; i < n; i++)); do
  [ "${statuses[i]}" = pending ] || continue
  id="${ids[i]}"; f="${paths[i]}"
  in_scope "${normalized[i]}" || continue
  [ -z "$GOAL_FILTER" ] || [ "${goals[i]}" = "$GOAL_FILTER" ] || continue
  needs_review="${reviews[i]}"
  if [ -n "$needs_review" ] && [ "$needs_review" != none ]; then
    format_plan_label label "$id" "${titles[i]}" "$f"
    skip_notes="$skip_notes$label - skipped, needs-review: $needs_review"$'\n'
    continue
  fi
  if [[ "${attempt_counts[i]}" =~ ^[0-9]+$ ]]; then
    [ -n "$RETRY_CAP" ] || RETRY_CAP="$(retry_cap)"
    [ "$((10#${attempt_counts[i]}))" -lt "$RETRY_CAP" ] || continue
  fi

  for dep in ${deps_by_row[i]}; do
    case "$DONE_IDS" in *" $dep "*) ;; *) continue 2 ;; esac
  done

  pri="${priorities[i]:-$id}"
  [[ "$pri" =~ ^[0-9]+$ ]] || die "$f: invalid priority '$pri'; use bare numeric IDs"
  if [ -z "$best_id" ] \
     || [ "$((10#$pri))" -lt "$((10#$best_pri))" ] \
     || { [ "$((10#$pri))" -eq "$((10#$best_pri))" ] && [ "$((10#$id))" -lt "$((10#$best_id))" ]; }; then
    best_id="$id"
    best_pri="$pri"
    best_path="$f"
  fi
done

if [ -n "$best_path" ]; then
  printf '%s' "$skip_notes" >&2
  echo "$best_path"
  exit "$EXIT_PLAN_FOUND"
fi

if [ -n "$GOAL_FILTER" ]; then
  goal_exists=false
  for goal in "${goals[@]+"${goals[@]}"}"; do
    if [ "$goal" = "$GOAL_FILTER" ]; then goal_exists=true; break; fi
  done
  if [ "$goal_exists" = false ]; then
    echo "goal '$GOAL_FILTER' not found in any plan file" >&2
    exit "$EXIT_GOAL_NOT_FOUND"
  fi
fi

if [ -n "$SCOPE_FILTER" ]; then
  blocked_count=0 blocked_deps=""
  for i in "${scope_rows[@]+"${scope_rows[@]}"}"; do
    case "${statuses[i]}" in pending|in-progress) ;; *) continue ;; esac
    for dep in ${deps_by_row[i]}; do
      case "$DONE_IDS" in *" $dep "*) continue ;; esac
      if ! in_scope "${dep#*|}"; then
        blocked_count=$((blocked_count + 1))
        blocked_deps="$blocked_deps${blocked_deps:+ }$dep"
        break
      fi
    done
  done
  if [ "$blocked_count" -gt 0 ]; then
    echo "$blocked_count scoped plans blocked by out-of-scope deps: $blocked_deps" >&2
    exit "$EXIT_ALL_BLOCKED"
  fi
fi

# dep_label <goal|id>: set dep_text to "<label> (<status>)" for a dependency
# token, or "<goal>:<id> (no such plan)" when no plan file carries it. A linear
# scan of the rows already read (no associative arrays, so bash 3.2 runs it).
dep_label() {
  local dep_goal="${1%%|*}" dep_id="${1#*|}" j
  for ((j = 0; j < n; j++)); do
    if [ "${goals[j]}" = "$dep_goal" ] && [ "${normalized[j]}" = "$dep_id" ]; then
      format_plan_label dep_text "${ids[j]}" "${titles[j]}" "${paths[j]}"
      dep_text="$dep_text (${statuses[j]})"
      return 0
    fi
  done
  dep_text="${dep_goal:+$dep_goal:}$dep_id (no such plan)"
}

# report_unpickable: classify every in-scope, in-goal plan that is not done,
# failed or skipped, print the diagnosis to stderr and exit 12; exit 10 when
# no such plan is left. Buckets follow the candidate loop's filter order, and
# a plan counts once, in the first bucket that rejects it: status-blocked
# (status not pending), review-gated (needs-review set and not none),
# retry-capped (attempts at or above the cap), dependency-blocked (an unmet
# blocked-by; the line names the first). A pending plan that passed every
# filter would have been picked, so every plan visited lands in a bucket.
report_unpickable() {
  local i label dep reason
  local status_count=0 review_count=0 cap_count=0 dep_count=0
  local status_lines="" review_lines="" cap_lines="" dep_lines=""
  for ((i = 0; i < n; i++)); do
    case "${statuses[i]}" in done|failed|skipped) continue ;; esac
    in_scope "${normalized[i]}" || continue
    [ -z "$GOAL_FILTER" ] || [ "${goals[i]}" = "$GOAL_FILTER" ] || continue
    format_plan_label label "${ids[i]}" "${titles[i]}" "${paths[i]}"
    if [ "${statuses[i]}" != pending ]; then
      status_count=$((status_count + 1))
      status_lines="$status_lines  $label - status: ${statuses[i]}"$'\n'
    elif [ -n "${reviews[i]}" ] && [ "${reviews[i]}" != none ]; then
      review_count=$((review_count + 1))
      review_lines="$review_lines  $label - needs-review: ${reviews[i]}"$'\n'
    elif [[ "${attempt_counts[i]}" =~ ^[0-9]+$ ]] \
         && { [ -n "$RETRY_CAP" ] || RETRY_CAP="$(retry_cap)"; } \
         && [ "$((10#${attempt_counts[i]}))" -ge "$RETRY_CAP" ]; then
      cap_count=$((cap_count + 1))
      cap_lines="$cap_lines  $label - attempts: $((10#${attempt_counts[i]})), cap $RETRY_CAP"$'\n'
    else
      reason=""
      for dep in ${deps_by_row[i]}; do
        case "$DONE_IDS" in *" $dep "*) continue ;; esac
        dep_label "$dep"
        reason="waits on $dep_text"
        break
      done
      dep_count=$((dep_count + 1))
      dep_lines="$dep_lines  $label - $reason"$'\n'
    fi
  done

  if [ $((status_count + review_count + cap_count + dep_count)) -eq 0 ]; then
    if [ -n "$SCOPE_FILTER" ]; then echo "all scoped plans done" >&2; else echo "all plans done" >&2; fi
    exit "$EXIT_ALL_DONE"
  fi
  {
    echo "nothing to pick: $dep_count dependency-blocked, $review_count review-gated, $status_count status-blocked, $cap_count retry-capped"
    printf '%s' "$dep_lines$review_lines$status_lines$cap_lines"
  } >&2
  exit "$EXIT_ALL_BLOCKED"
}

report_unpickable
