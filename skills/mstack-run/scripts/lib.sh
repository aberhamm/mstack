#!/usr/bin/env bash
# Shared library for mstack scripts. Source this, don't execute it.
# shellcheck disable=SC2034,SC1091

# --- Exit codes for pick-next.sh ---
# Range 10-19 avoids collision with bash/system codes (1=general error,
# 2=misuse, 126/127=permission/not-found, 128+=signals).
EXIT_PLAN_FOUND=0
EXIT_ALL_DONE=10
EXIT_SCOPED_NOT_FOUND=11
EXIT_ALL_BLOCKED=12
EXIT_CYCLE=13
EXIT_DUPLICATE_IDS=14
EXIT_GOAL_NOT_FOUND=15

# --- Exit codes for resolve_plan_ref() (plan-ref resolver, this file) ---
# Range 21-22 avoids collision with pick-next.sh's 10-19 and seam-check.sh's
# own contract (20).
EXIT_REF_AMBIGUOUS=21
EXIT_REF_NOT_FOUND=22

# --- Exit codes for review-gate.sh (fail-closed review/completion gate) ---
# Range 23-25 avoids collision with pick-next.sh (10-19), seam-check.sh (20),
# and resolve_plan_ref (21-22). All are "gate refused" signals; the gate never
# exits 0 on ambiguity.
EXIT_GATE_NOT_COMPLETABLE=23
EXIT_GATE_DOWNGRADE=24
# EXIT_GATE_NOT_COMMITTED (plan 037): a plan has >=1 recorded `reviews:`
# verdict (approved by this repo's "approved" definition) but its plan file
# has uncommitted changes vs HEAD. Plans with no recorded verdict are exempt
# (authoring/review-pending is allowed to be dirty) and never exit this code.
EXIT_GATE_NOT_COMMITTED=25
# --- Exit codes for review-gate.sh hook/audit (plan 038) ---
# Range 26-27 continues 23-25; still clear of pick-next (10-19), seam-check
# (20), and resolve_plan_ref (21-22). Both are "enforcement barrier tripped".
# EXIT_GATE_HOOK_MISSING: `assert-hook-installed` — core.hooksPath is unset,
# points elsewhere, or the installed pre-commit/pre-push hook is missing or
# stale (does not match the shipped source). The startup guard in mstack-run /
# mstack-plan-doctor refuses to proceed on this code.
EXIT_GATE_HOOK_MISSING=26
# EXIT_GATE_AUDIT_FOUND: `audit` — at least one done/archived plan has a
# `review-required` type with no passing `reviews:` record (an out-of-band or
# --no-verify completion). Retroactive backstop; surfaced by status/doctor.
EXIT_GATE_AUDIT_FOUND=27
# EXIT_GATE_WORK_UNCOMMITTED: `assert-work-committed` (plan 039) — at
# completion time the working tree carries plan-attributable dirt: a
# tracked-dirty or untracked path (normalized via porcelain_paths) that is NOT
# in the persisted `.mstack/pre-dirty-<id>.txt` baseline. Also emitted when the
# baseline file is absent or git status is unreadable (fail closed — cannot
# verify => not completable). Continues 23-27; still clear of pick-next (10-19),
# seam-check (20), and resolve_plan_ref (21-22).
EXIT_GATE_WORK_UNCOMMITTED=28

# --- Exit code for wrapup-scan.sh (plan 040) ---
# EXIT_SCAN_NOT_GIT: at least one scan target is not a git repository, so the
# mechanical check could not run there. Fail loud, never a "clean" print.
# Continues the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29.
EXIT_SCAN_NOT_GIT=29

# --- Exit codes for the health gate (plan 043) ---
# Continue the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29, health 30-31,
# plan-authored 32.
# EXIT_RESULT_HEALTH_INVALID: result-gate.sh `assert-health-result` — a
# subagent result block claiming STATUS: pass carries a missing, unparseable,
# or non-passing HEALTH_VERDICT, or a missing/unparseable HEALTH_COMPOSITE.
# This is the deterministic backstop against a worker improvising a verdict
# (the observed `HEALTH_VERDICT: SKIP`) around a crashed health gate.
EXIT_RESULT_HEALTH_INVALID=30
# EXIT_HEALTH_NO_TOOLS: health-check.sh `run` — zero tools detected across ALL
# categories and the repo does NOT declare `- none:` under `## Health Stack` in
# tracked project guidance. Undeclared absence reads as "not yet declared",
# never as "nothing required": fail closed, not completable.
EXIT_HEALTH_NO_TOOLS=31

# --- Plan authoring state (plan 045) ---
# EXIT_PLAN_SCAFFOLD: review-gate.sh `plan-authored` — the plan file is still
# the PRISTINE scaffold (every instructional sentinel derived from
# plan-template.md is intact), so a consumer may safely stay silent about it.
#
# POLARITY IS DELIBERATELY INVERTED versus the gate codes above, and callers
# must honor it: exit 0 means AUTHORED (surface it / ask), and ONLY this exact
# code means scaffold. Every other outcome — unreadable template, too few
# sentinels extracted, unresolvable plan ref, an outright crash (1/2) — means
# ASK. Silence must be bought explicitly; it is never what an error decays to.
# Asking costs one button, staying silent costs a session's only artifact.
EXIT_PLAN_SCAFFOLD=32

# EXIT_VERIFY_BROKEN: verify-lint.sh `probe` — at least one declared
# verification check provably cannot work against this repo (a path that does
# not exist, a selector that collects zero tests, a command that exits nonzero
# before the plan has even run). Distinct from "the feature failed": this fires
# BEFORE execution and says the plan's own test oracle is dead on arrival.
# UNPROBED checks never contribute to this code — not-verified is reported, not
# counted as passing.
EXIT_VERIFY_BROKEN=33

# EXIT_HEALTH_UNREACHABLE: health-reach.sh `reach` — a plan declares it adds a
# test file that EXISTS on disk but the configured health-gate command does not
# collect, so the gate would run green over code it never executes. Plan 043
# covered "zero tools detected"; this is the subtler sibling where tools are
# detected, the command runs, and its selector excludes the code under test.
#
# Only a PROVEN exclusion uses this code. "Cannot assess yet" (file not created)
# and "cannot tell" (unrecognized runner) both report and exit 0 — blocking
# those would make every unimplemented plan and every non-pytest repo fail,
# which is how a check earns a permanent bypass.
EXIT_HEALTH_UNREACHABLE=34

# EXIT_HEALTH_INTERNAL: health-check.sh `run` — the gate could not score the
# repo for a reason that is mstack's fault, not the repo's: the category weights
# were unreadable, or a detected category carried no weight into the composite.
# `jq-missing` (plan 064) also exits here: without jq no `health.*` setting is
# readable, so the gate cannot see the configured commands or weights.
# Distinct from 31 (NO-TOOLS, a repo-configuration problem) because the operator
# action differs — 31 says "declare your health stack", 36 says "mstack is
# broken". Both are hard failures; neither is a skip. 35 is deliberately left
# free: pending plan 087 has already pinned it for EXIT_PLAN_SATISFIED. Plan 065.
EXIT_HEALTH_INTERNAL=36

# EXIT_PREMISE_UNCITED: premise-lint.sh `lint` (plan 088, Rule 1) — at least one
# acceptance criterion cites a backticked identifier (a snake_case/camelCase
# symbol, or a repo-relative path) that resolves NOWHERE in the working tree and
# that no plan declares it will create. That is CITED-UNRESOLVED: provable from
# the repo, so it blocks.
#
# Deliberately NOT emitted for the sibling class UNCITED (an AC that carries a
# premise signal about existing code and cites nothing). UNCITED is a heuristic
# over prose; the script reports it and mstack-plan-doctor's Step 4b decides.
# Blocking a word-list match in the deterministic layer would rebuild
# verify-lint.sh's original over-block, which flagged six well-formed plans as
# dead and is how a check earns itself a permanent bypass.
#
# 37, not 35: 35 is reserved for pending plan 087's EXIT_PLAN_SATISFIED and 36 is
# EXIT_HEALTH_INTERNAL. Continues the reserved sequence: pick-next 10-19,
# seam-check 20, resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29,
# health 30-31, plan-authored 32, verify-lint 33, health-reach 34, premise 37.
EXIT_PREMISE_UNCITED=37

# EXIT_TUI_FIXTURE_MISSING: fixture-lint.sh `lint` (plan 089, Rule 3) — a plan
# whose prose keys on terminal screen content declares NO capture artifact, or
# declares one that is not in the working tree. Both are FIXTURE-MISSING and
# both block: a pane detector written without a real capture is a parser written
# from memory against an undocumented, unversioned interface, which is where
# every shipped cctrl detector bug lived.
#
# The absent-fixture case blocks DELIBERATELY, and that is where this code
# departs from 33/34's calibration. Those defer on a plan's OUTPUT (a check or a
# test file it has not written yet) because blocking pre-implementation work is
# how a lint earns a permanent bypass. A capture is an INPUT — evidence the
# author had to hold before writing the detector — so "I'll capture the pane
# later" is precisely the plan this rule exists to stop. Do not fold it into the
# PENDING shape by analogy.
#
# NOT emitted for FIXTURE-UNDATED (the capture exists but its `.meta` sidecar is
# missing or incomplete). Missing provenance is reported, never blocking: a
# strict provenance parse would reject real captures for cosmetic reasons.
#
# 38, continuing the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29, health 30-31,
# plan-authored 32, verify-lint 33, health-reach 34, health-internal 36,
# premise 37, tui-fixture 38. 35 stays reserved for pending plan 087's
# EXIT_PLAN_SATISFIED and must not be taken here.
EXIT_TUI_FIXTURE_MISSING=38

# EXIT_AMENDMENT_UNCHECKED: amendment-repass.sh `assert-rechecked` (plan 091,
# Rule 2) — a plan carries at least one CAPTURED amendment classified P2 or
# above with no matching re-check record. The amendment is a fix the doctor (or
# a review skill) wrote into the plan, and the highest-churn text in this
# pipeline is the text reviews write: one of the two cctrl 051-053 P1s was
# CREATED by the eng review's own fix and shipped unexamined because amendments
# folded in during review are stamped cleared along with everything else.
#
# Emitted for P1 and P2 only. A P3 amendment (the mechanical auto-fixes:
# autonomy, verification, trap, mechanical-error) is recorded and never gates —
# demanding an adversarial pass over every whitespace fix is how a rule earns a
# permanent bypass. An UNRECOGNIZED severity token is stored as p2 and DOES
# gate, because unknown means "needs the re-check", never "skip it".
#
# Deliberately NOT emitted for a plan with no captured amendments at all. That
# is the rule's honest residual, not an oversight: this is an honest-path check
# that fires when plan-doctor calls `capture`, and an agent that edits a plan
# without capturing leaves nothing to assert over. There is no write-time hook
# and no retroactive audit here — the same claim plan 039 explicitly refused to
# make about uncommitted work.
#
# 39, continuing the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29, health 30-31,
# plan-authored 32, verify-lint 33, health-reach 34, health-internal 36,
# premise 37, tui-fixture 38, amendment 39. 35 stays reserved for pending plan
# 087's EXIT_PLAN_SATISFIED and must not be taken here.
EXIT_AMENDMENT_UNCHECKED=39

# EXIT_WAIVER_INVALID: waiver.sh `check` / `hook-check` (plan 099) — a health
# waiver entry fails a structural rule or the git-history rule: shallow or
# unreadable history (a), the entry changed after its introducing commit W (b),
# W is a merge or root commit (c), the approver is not in the committed
# APPROVERS file at W^ and at the tip (d), W is not a strict ancestor of the
# latest claim commit (e), the waiver has expired (f), or a baseline-delta
# baseline is missing, edited after W, or from another extractor version (g).
# Fail closed: anything the check cannot verify is invalid.
#
# 40, continuing the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29, health 30-31,
# plan-authored 32, verify-lint 33, health-reach 34, health-internal 36,
# premise 37, tui-fixture 38, amendment 39, waiver 40. 35 stays reserved for
# pending plan 087's EXIT_PLAN_SATISFIED and must not be taken here.
EXIT_WAIVER_INVALID=40

# EXIT_PRUNE_NO_REF / EXIT_PRUNE_APPLY_PARTIAL: prune.sh (plan 102).
# NO_REF: no integration ref resolves (--ref, the local branch named by
# origin/HEAD, local main, local master), so nothing can be judged integrated;
# the script lists nothing rather than guess. APPLY_PARTIAL: --apply attempted
# an action (a move to the Trash or `git worktree remove`) and it failed.
#
# 41-42, continuing the reserved sequence: pick-next 10-19, seam-check 20,
# resolve_plan_ref 21-22, review-gate 23-28, wrapup-scan 29, health 30-31,
# plan-authored 32, verify-lint 33, health-reach 34, health-internal 36,
# premise 37, tui-fixture 38, amendment 39, waiver 40, prune 41-42. 35 stays
# reserved for pending plan 087's EXIT_PLAN_SATISFIED.
EXIT_PRUNE_NO_REF=41
EXIT_PRUNE_APPLY_PARTIAL=42

# --- Plan-stage rule toggles: rules.<key> (plan 088) -----------------------
#
# One key per plan-stage lint, read out of `.mstack/config.json` through
# `config.sh get`. Two levels on purpose (`rules.<key>`, a new top-level object)
# and NOT `review.rules.<key>`: json_get's awk fallback handles at most 2 levels,
# so a 3-level key would be unreadable wherever jq is missing — and since a
# degraded read must resolve to ENABLED, a 3-level key would make the disable
# silently inoperable on those machines.
#
# FAILS OPEN, and that polarity is the whole point. Absence, an empty `rules`
# object, an unreadable or garbled config, and a degraded json_get fallback ALL
# mean ENABLED. Only a value of exactly `false` disables. This is plan 045's
# rule applied to configuration: a lint that silently turns itself off is
# indistinguishable from a lint that ran and found nothing, so "no findings" would
# become evidence of nothing. Running a rule the user disabled is noisy and
# obvious; skipping one they wanted is invisible.

# rule_enabled <key>: exit 0 when rules.<key> is enabled, nonzero only when the
# configured value is exactly `false`.
rule_enabled() {
  local key="$1" here val
  [ -n "$key" ] || return 0
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  val="$(bash "$here/config.sh" get "rules.$key" 2>/dev/null || true)"
  [ "$val" = "false" ] && return 1
  return 0
}

# rule_mode_line <key>: print the mandatory mode line and mirror rule_enabled's
# exit status, so a consumer can gate and announce in one call:
#
#   rule_mode_line citation_or_finding || exit 0
#
# Per plan 045 ("a fail-safe default hides a dead feature") a component with a
# fail-safe default owes the reader a statement of which mode it is in — a
# degraded or disabled run must be legible as degraded, not merely
# correct-looking.
rule_mode_line() {
  local key="$1"
  if rule_enabled "$key"; then
    echo "[mstack] rule $key: enabled"
    return 0
  fi
  echo "[mstack] rule $key: disabled (config)"
  return 1
}

# Cache both Git's spelling (for comparison) and Bash's (for file access).
_MSTACK_REPO_ROOT=""
_MSTACK_GIT_TOP=""
repo_root() {
  [ -n "$_MSTACK_REPO_ROOT" ] && { echo "$_MSTACK_REPO_ROOT"; return; }
  _MSTACK_GIT_TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || _MSTACK_GIT_TOP=""
  _MSTACK_REPO_ROOT="${_MSTACK_GIT_TOP:-$PWD}"
  # Git for Windows emits C:/ paths; Bash uses /c/. Normalize to the same
  # lexical form as callers' plain `pwd` without resolving macOS symlinks.
  _MSTACK_REPO_ROOT="$(cd "$_MSTACK_REPO_ROOT" && pwd)" || return 1
  echo "$_MSTACK_REPO_ROOT"
}

# Create .mstack/ and add to .gitignore if missing
ensure_mstack_dir() {
  local root
  root="$(repo_root)"
  mkdir -p "$root/.mstack"
  if [ -f "$root/.gitignore" ]; then
    grep -q "^\.mstack/" "$root/.gitignore" 2>/dev/null || echo ".mstack/" >> "$root/.gitignore"
  else
    echo ".mstack/" > "$root/.gitignore"
  fi
}

# Check if jq is available
has_jq() { command -v jq >/dev/null 2>&1; }

# Extract a value from a JSON file using a dot path (e.g., health.weights.test)
# Falls back to awk when jq is unavailable. The awk fallback handles at most 2
# levels; the jq path handles any depth.
#
# The jq expression is `getpath | select(. != null)`, NOT the shorter
# `.path // empty`. `//` is jq's ALTERNATIVE operator and fires on any FALSY
# left-hand side — which includes a literal `false`. So `.rules.foo // empty`
# reported "absent" for a key explicitly set to `false`, config.sh's cmd_get
# then fell through to DEFAULT_CONFIG, and every boolean-false setting in the
# file was silently unreadable (rule_enabled could never see a disable;
# commit.conventional=false never took effect). Caught by rule-toggle-smoke.
# `select(. != null)` distinguishes absent from false, which is the whole job.
json_get() {
  local file="$1" path="$2"
  [ -f "$file" ] || return 1
  if has_jq; then
    jq -r --arg p "$path" 'getpath($p | split(".")) | select(. != null)' "$file" 2>/dev/null
  else
    local IFS='.'
    # shellcheck disable=SC2086
    set -- $path
    case $# in
      1) awk -F'"' -v k="$1" '$2==k{gsub(/[, \t]/, "", $4); print $4}' "$file" | head -1 ;;
      2) awk -v k1="$1" -v k2="$2" '
           $0 ~ "\""k1"\"" { in_block=1 }
           in_block && $0 ~ "\""k2"\"" {
             v = $0; sub(/^[^:]*: */, "", v); gsub(/[," \t]/, "", v); print v; exit
           }
           in_block && /}/ && !/[{]/ { in_block=0 }
         ' "$file" | head -1 ;;
      *) return 1 ;;
    esac
  fi
}

# Append a JSON line to a JSONL file
jsonl_append() {
  local file="$1" line="$2"
  local dir
  dir="$(dirname "$file")"
  [ -d "$dir" ] || mkdir -p "$dir"
  printf '%s\n' "$line" >> "$file"
}

# Print the last line of a JSONL file
jsonl_last() {
  local file="$1"
  [ -f "$file" ] || return 1
  tail -1 "$file" 2>/dev/null
}

# Count lines in a JSONL file
jsonl_count() {
  local file="$1"
  [ -f "$file" ] || { echo "0"; return; }
  wc -l < "$file" | tr -d ' '
}

# Rotate a JSONL file to keep only the last N lines
jsonl_rotate() {
  local file="$1" max="${2:-100}"
  [ -f "$file" ] || return 0
  local count
  count=$(wc -l < "$file" | tr -d ' ')
  if [ "$count" -gt "$max" ]; then
    local tmp="${file}.tmp.$$"
    tail -"$max" "$file" > "$tmp" && mv "$tmp" "$file"
  fi
}

# Portable ISO 8601 timestamp (works on macOS and Linux)
iso_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# YYYY-MM-DD
today() { date -u +%Y-%m-%d; }

# Days since a YYYY-MM-DD date (approximate, works on macOS and Linux)
days_since() {
  local then_date="$1"
  local now_epoch then_epoch
  if date -j -f "%Y-%m-%d" "$then_date" +%s >/dev/null 2>&1; then
    # macOS
    then_epoch=$(date -j -f "%Y-%m-%d" "$then_date" +%s 2>/dev/null)
    now_epoch=$(date +%s)
  else
    # Linux
    then_epoch=$(date -d "$then_date" +%s 2>/dev/null) || return 1
    now_epoch=$(date +%s)
  fi
  echo $(( (now_epoch - then_epoch) / 86400 ))
}

# Extract a frontmatter scalar from a markdown plan file.
fm_get() {
  awk -v key="$2" '
    /^---[[:space:]]*$/ { fm++; next }
    fm == 1 && $0 ~ "^"key":" {
      sub("^"key":[[:space:]]*", "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }
    fm == 2 { exit }
  ' "$1"
}

# Find the plans directory
plans_dir() {
  local root
  root="$(repo_root)"
  if [ -d "$root/docs/plans" ]; then
    echo "$root/docs/plans"
  elif [ -d "$root/plans" ]; then
    echo "$root/plans"
  else
    return 1
  fi
}

# Find the archive directory for completed plans
archive_dir() {
  local pdir
  pdir="$(plans_dir)" || return 1
  echo "$pdir/archive"
}

# Normalize a plan ID: strip leading zeros (008 -> 8, 0 -> 0).
normalize_id() {
  local raw="$1"
  local n="$raw"
  while [ "${n#0}" != "$n" ]; do
    n="${n#0}"
  done
  [ -n "$n" ] || n="0"
  echo "$n"
}

# Shared awk scanner: match fm_get's first fence pair and first scalar
# occurrence. Emit at file boundaries, including unterminated frontmatter.
# shellcheck disable=SC2016  # awk source, not shell expressions
_PLAN_FRONTMATTER_AWK='
  FNR == 1 {
    if (NR > 1) emit()
    path = (FILENAME in original_path ? original_path[FILENAME] : FILENAME)
    fm = 0
    block = ""
    for (key in values) delete values[key]
  }
  fm == 2 { next }
  /^---[[:space:]]*$/ { fm++; next }
  fm == 1 {
    if (block != "" && /^[[:space:]]+-[[:space:]]/) {
      line = $0
      sub(/^[[:space:]]*-[[:space:]]*/, "", line)
      sub(/[[:space:]]+$/, "", line)
      validate(block, line)
      values[block] = (block in values ? values[block] "\036" : "") line
      next
    }
    block = ""
    colon = index($0, ":")
    if (!colon) next
    key = substr($0, 1, colon - 1)
    if (!(key in requested)) next
    if (key == "reviews" || key == "waivers") { block = key; next }
    if (key in values) next
    line = substr($0, colon + 1)
    sub(/^[[:space:]]+/, "", line)
    sub(/[[:space:]]+$/, "", line)
    validate(key, line)
    values[key] = line
  }
  END { if (NR && !failed) emit() }
'

# plan_records "key ..." <file...>: one US-delimited row per non-empty
# file; review/waiver list entries are separated by RS (not newlines).
plan_records() {
  local keys="$1"
  shift
  [ "$#" -gt 0 ] || return 0
  awk -v keys="$keys" '
    BEGIN {
      n = split(keys, fields, " ")
      for (i = 1; i <= n; i++) requested[fields[i]] = 1
      # Stop awk treating relative inputs such as x=y or - as special operands.
      for (i = 1; i < ARGC; i++) {
        if (ARGV[i] ~ /^\// || ARGV[i] ~ /^[A-Za-z]:/) continue
        original_path["./" ARGV[i]] = ARGV[i]
        ARGV[i] = "./" ARGV[i]
      }
    }
    function validate(key, value) {
      if (value !~ /[\036\037]/) return
      printf "%s: %s contains a reserved record separator\n", path, key > "/dev/stderr"
      failed = 1
      exit 1
    }
    function emit(   i) {
      validate("path", path)
      printf "%s", path
      for (i = 1; i <= n; i++) printf "\037%s", values[fields[i]]
      printf "\n"
    }
  '"$_PLAN_FRONTMATTER_AWK" "$@" </dev/null
}

# Internal: emit path, id, lowercase slug and lowercase title per plan.
# With a ref, the first row has an empty path and the lowercase ref in id's slot.
_plan_index() {
  local pdir="$1" f
  shift
  local files=()
  for f in "$pdir"/*.md "$pdir"/archive/*.md; do
    [ -f "$f" ] && files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 0

  MSTACK_INDEX_REF="${1-}" awk '
    BEGIN {
      OFS = "\037"
      requested["id"] = requested["title"] = 1
      if (ENVIRON["MSTACK_INDEX_REF"] != "") print "", tolower(ENVIRON["MSTACK_INDEX_REF"])
    }
    function validate(key, value) {}
    function emit(   slug) {
      if (values["id"] == "") return
      slug = path
      sub(/^.*\//, "", slug)
      sub(/\.md$/, "", slug)
      sub(/^[^-]*-/, "", slug)
      print path, values["id"], tolower(slug), tolower(values["title"])
    }
  '"$_PLAN_FRONTMATTER_AWK" "${files[@]}" </dev/null 2>/dev/null
}

# plan_file_for_id <id>: print the repo-relative path of the plan whose
# frontmatter id: matches the normalized ID. Searches the plans dir and its
# archive/ subdirectory. Returns nonzero when no plan matches.
plan_file_for_id() {
  local id_num="$1" pdir f fid_num
  repo_root >/dev/null || return 1
  pdir="$(plans_dir)" || return 1
  while [ "${id_num#0}" != "$id_num" ]; do id_num="${id_num#0}"; done
  id_num="${id_num:-0}"

  while IFS=$'\037' read -r f fid_num _; do
    while [ "${fid_num#0}" != "$fid_num" ]; do fid_num="${fid_num#0}"; done
    if [ "${fid_num:-0}" = "$id_num" ]; then
      echo "${f#"$_MSTACK_REPO_ROOT"/}"
      return 0
    fi
  done < <(_plan_index "$pdir")
  return 1
}

# plan_relpath <arg>: repository-relative path of a plan file, an absolute
# path for a file outside the current repository, or the resolver's answer
# for an id/slug. Never strips one shell path by another.
plan_relpath() {
  local arg="$1" dir base out top prefix ref
  if [ ! -f "$arg" ]; then
    ref="$(resolve_plan_ref "$arg")" || return 1
    plan_file_for_id "${ref%% *}"
    return
  fi

  dir="$(dirname -- "$arg")"
  base="$(basename -- "$arg")"
  repo_root >/dev/null || return 1
  if out="$(git -C "$dir" rev-parse --show-toplevel --show-prefix 2>/dev/null)"; then
    top="${out%%$'\n'*}"
    if [ -n "$_MSTACK_GIT_TOP" ] && [ "$top" = "$_MSTACK_GIT_TOP" ]; then
      # At the root the prefix is empty, so substitution strips both newlines.
      prefix="${out#"$top"}"
      prefix="${prefix#$'\n'}"
      printf '%s%s\n' "$prefix" "$base"
      return 0
    fi
  fi

  dir="$(CDPATH='' cd -- "$dir" && pwd -P)" || return 1
  printf '%s/%s\n' "${dir%/}" "$base"
}

# plan_title <id>: print the plan's frontmatter title, falling back to a
# humanized filename slug (hyphens replaced with spaces) when the title is
# empty/absent, and finally to "(untitled)" if neither is available. Returns
# nonzero when no plan matches the id.
plan_title() {
  local id="$1"
  local f
  f="$(plan_file_for_id "$id")" || return 1
  local title
  title="$(fm_get "$f" title 2>/dev/null || true)"
  if [ -z "$title" ]; then
    local base slug
    base="$(basename "$f" .md)"
    slug="${base#*-}"
    title="$(echo "$slug" | tr '-' ' ')"
  fi
  [ -n "$title" ] || title="(untitled)"
  echo "$title"
}

# plan_label <id>: print the display string "NNN: Title" (id zero-padded to
# width 3, the current filename convention). Returns nonzero when no plan
# matches the id.
plan_label() {
  local id="$1"
  local title
  title="$(plan_title "$id")" || return 1
  local id_num padded
  id_num="$(normalize_id "$id")"
  padded="$(printf '%03d' "$id_num" 2>/dev/null)" || padded="$id_num"
  echo "${padded}: ${title}"
}

# format_plan_label <var> <id> <title> <path>: set <var> to "NNN: Title" from
# fields already read, without re-scanning the backlog or forking. An empty
# title falls back to the humanized filename slug, then "(untitled)".
format_plan_label() {
  local dest="$1" id="$2" title="$3" base="${4##*/}" slug padded
  if [ -z "$title" ]; then
    base="${base%.md}"
    slug="${base#*-}"
    title="${slug//-/ }"
  fi
  while [ "${id#0}" != "$id" ]; do id="${id#0}"; done
  id="${id:-0}"
  printf -v padded '%03d' "$id" 2>/dev/null || padded="$id"
  printf -v "$dest" '%s: %s' "$padded" "${title:-(untitled)}"
}

# Internal: print "archived" or "active" for a plan file path, based on
# whether it lives under the archive/ subdirectory.
_plan_ref_status() {
  case "$1" in
    */archive/*) echo "archived" ;;
    *) echo "active" ;;
  esac
}

# Internal: whole-token, case-insensitive containment check. Tokens are
# delimited by '-', ' ', or string start/end — never a raw substring match
# (e.g. "03" must not match inside "031"). Caller passes both operands
# already lowercased.
_ref_whole_token_match() {
  local needle="$1" haystack="$2"
  local padded
  padded=" ${haystack//-/ } "
  case "$padded" in
    *" $needle "*) return 0 ;;
    *) return 1 ;;
  esac
}

# resolve_plan_ref <ref>: resolve a numeric ID (bare or zero-padded) or a
# case-insensitive name fragment (matched against the filename slug and the
# frontmatter title) to a canonical bare numeric ID.
#
# Precedence:
#   1. ref is all digits -> normalize -> exact ID match.
#   2. Exact case-insensitive match against a plan's slug or title.
#   3. A unique whole-token case-insensitive match against slug or title.
# Multiple candidates at step 2 or 3 is ambiguous: prints each candidate as
# "NNN: Title" (via plan_label) to stderr and returns EXIT_REF_AMBIGUOUS. No
# match at all returns EXIT_REF_NOT_FOUND.
#
# Archive-aware: on success, stdout is a single line "<bare_id> <status>"
# (status is "active" or "archived") so callers needing an executable plan
# can reject an archive-only match — e.g. `read -r id status <<<"$(resolve_plan_ref
# "$ref")"`. Callers that only want the ID take the first field, e.g.
# `id="$(resolve_plan_ref "$ref")"; id="${id%% *}"`.
#
# NOTE: an earlier draft of this function reported status via a global
# variable instead. That does not work: the standard calling convention
# `id=$(resolve_plan_ref "$ref")` runs the function in a subshell (command
# substitution forks), so any global variable it sets is discarded when the
# subshell exits. Encoding status in stdout itself is the only channel that
# survives that call pattern, hence the two-field line below.
resolve_plan_ref() {
  local ref="$1"
  [ -n "$ref" ] || return "$EXIT_REF_NOT_FOUND"
  repo_root >/dev/null || return "$EXIT_REF_NOT_FOUND"

  # 1. Numeric ID: exact match.
  case "$ref" in
    *[!0-9]*) ;;
    *)
      local f id_num="$ref"
      if f="$(plan_file_for_id "$ref")"; then
        while [ "${id_num#0}" != "$id_num" ]; do id_num="${id_num#0}"; done
        echo "${id_num:-0} $(_plan_ref_status "$f")"
        return 0
      fi
      return "$EXIT_REF_NOT_FOUND"
      ;;
  esac

  # 2/3. Name fragment: exact slug/title match, else unique whole-token match.
  local pdir ref_lc="" exact_list="" token_list="" exact_count=0 token_count=0
  local f fid slug_lc title_lc
  pdir="$(plans_dir)" || return "$EXIT_REF_NOT_FOUND"
  while IFS=$'\037' read -r f fid slug_lc title_lc; do
    if [ -z "$f" ]; then
      ref_lc="$fid"
      continue
    fi
    if [ "$slug_lc" = "$ref_lc" ] || [ "$title_lc" = "$ref_lc" ]; then
      printf -v exact_list '%s%s %s\n' "$exact_list" "$fid" "$f"
      exact_count=$((exact_count + 1))
      continue
    fi

    if _ref_whole_token_match "$ref_lc" "$slug_lc" || _ref_whole_token_match "$ref_lc" "$title_lc"; then
      printf -v token_list '%s%s %s\n' "$token_list" "$fid" "$f"
      token_count=$((token_count + 1))
    fi
  done < <(_plan_index "$pdir" "$ref")

  local chosen="$exact_list" match_count="$exact_count"
  if [ "$match_count" -eq 0 ]; then
    chosen="$token_list"
    match_count="$token_count"
  fi

  if [ "$match_count" -eq 0 ]; then
    return "$EXIT_REF_NOT_FOUND"
  fi

  if [ "$match_count" -gt 1 ]; then
    echo "resolve_plan_ref: ambiguous ref '$ref' matches multiple plans:" >&2
    printf '%s' "$chosen" | while IFS= read -r _line; do
      [ -n "$_line" ] || continue
      plan_label "${_line%% *}" >&2 || echo "  (unresolved: $_line)" >&2
    done
    return "$EXIT_REF_AMBIGUOUS"
  fi

  # Exactly one match.
  local sole_line sole_fid sole_f
  sole_line="${chosen%$'\n'}"
  sole_fid="${sole_line%% *}"
  sole_f="${sole_line#* }"
  while [ "${sole_fid#0}" != "$sole_fid" ]; do sole_fid="${sole_fid#0}"; done
  echo "${sole_fid:-0} $(_plan_ref_status "$sole_f")"
  return 0
}

# Resolve an installed skill directory across supported agent runtimes.
skill_dir() {
  source "$(dirname "${BASH_SOURCE[0]}")/install-paths.sh"
  skill_dir "$@"
}

# Resolve the mstack scripts directory
scripts_dir() {
  local dir
  dir="$(skill_dir "mstack-run" 2>/dev/null || true)"
  if [ -n "$dir" ] && [ -d "$dir/scripts" ]; then
    echo "$dir/scripts"
    return
  fi
  # Fallback: relative to this file
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  [ -d "$dir" ] && { echo "$dir"; return; }
  return 1
}

# Print project guidance files in precedence order.
guidance_files() {
  local root="${1:-$(repo_root)}"
  [ -f "$root/AGENTS.md" ] && echo "$root/AGENTS.md"
  [ -f "$root/CLAUDE.md" ] && echo "$root/CLAUDE.md"
}

# --- Review-record parsing + verdict helpers (used by review-gate.sh) ---
#
# Record format (frontmatter `reviews:` block, the single source of truth the
# completion gate trusts). One compact line per performed review:
#
#   reviews:
#     - type=eng verdict=approved date=2026-07-04 by=agent
#     - type=code verdict=pass date=2026-07-04 by=mstack-code-review
#
# Chosen over a YAML list-of-maps because it round-trips deterministically
# through pure bash 3.2 (no associative arrays). Values never contain spaces.

# review_entries <file>: print each reviews entry's key=value payload (the text
# after the "- "), one entry per line. Empty output when there is no reviews
# block. Only scans inside the first frontmatter fence.
review_entries() {
  awk '
    /^---[[:space:]]*$/ { fm++; if (fm==2) exit; next }
    fm==1 {
      if (inr) {
        if ($0 ~ /^[[:space:]]+-[[:space:]]/) {
          line=$0
          sub(/^[[:space:]]*-[[:space:]]*/, "", line)
          sub(/[[:space:]]+$/, "", line)
          print line
          next
        }
        inr=0
      }
      if ($0 ~ /^reviews:/) { inr=1; next }
    }
  ' "$1"
}

# kv_get <kv-string> <key>: print the value of key from a space-separated
# "k1=v1 k2=v2" string. Returns nonzero when the key is absent.
kv_get() {
  local value
  _kv_value value "$1" "$2" || return 1
  printf '%s\n' "$value"
}

# _kv_value <destination> <kv-string> <key>: same lookup without a subshell.
_kv_value() {
  local dest="$1" kv="$2" key="$3" tok
  for tok in $kv; do
    case "$tok" in
      "$key="*) printf -v "$dest" '%s' "${tok#*=}"; return 0 ;;
    esac
  done
  return 1
}

# verdict_passing <type> <verdict>: exit 0 iff the verdict clears the gate for
# the review type. `code` gates require `pass`; eng/design/ceo (and any other
# type) require `approved`. Fail closed: unknown verdicts never pass.
verdict_passing() {
  local type="$1" verdict="$2"
  case "$type" in
    code) [ "$verdict" = "pass" ] ;;
    *)    [ "$verdict" = "approved" ] ;;
  esac
}

# code_verdict_from_findings <reviews-json>: derive the `code` review verdict
# from a .mstack/reviews/plan-<id>.json findings summary. THIS IS THE ONLY
# sanctioned mapping — an executor must not default a code gate to `pass`.
#
# Rule: a code review is `fail` when any critical/high finding remains unfixed
# after the review, else `pass`. "Unfixed" = findings_above_threshold minus
# findings_fixed (the counters mstack-code-review writes). When those counters
# are absent, falls back (jq only) to counting findings[] entries whose status
# is not "fixed". Fail closed: a missing, unreadable, or undeterminable file
# yields `fail`, never `pass`.
#
# (Producer wiring lives in plan 035. The .mstack/reviews/*.json cache is
# NON-authoritative; the gate itself trusts only the frontmatter reviews:
# record. This helper exists so producers compute the verdict consistently.)
code_verdict_from_findings() {
  local file="$1"
  [ -f "$file" ] || { echo fail; return 0; }
  local above fixed
  # Prefer jq (handles any JSON layout); json_get only parses one-key-per-line
  # JSON, which the pretty-printed .mstack/reviews/*.json cache happens to be.
  if has_jq; then
    above="$(jq -r '.findings_above_threshold // empty' "$file" 2>/dev/null || true)"
    fixed="$(jq -r '.findings_fixed // empty' "$file" 2>/dev/null || true)"
  else
    above="$(json_get "$file" findings_above_threshold 2>/dev/null || true)"
    fixed="$(json_get "$file" findings_fixed 2>/dev/null || true)"
  fi
  case "$above" in ''|*[!0-9]*) above="" ;; esac
  case "$fixed" in ''|*[!0-9]*) fixed=0 ;; esac
  if [ -n "$above" ]; then
    if [ "$above" -gt "$fixed" ]; then echo fail; else echo pass; fi
    return 0
  fi
  # No above-threshold counter: fall back to counting non-fixed findings[]
  # entries (jq only; a statusless finding counts as unfixed = fail closed).
  if has_jq; then
    local unfixed
    unfixed="$(jq -r '[.findings[]? | select((.status // "open") != "fixed")] | length' "$file" 2>/dev/null || true)"
    case "$unfixed" in
      ''|*[!0-9]*) echo fail; return 0 ;;
    esac
    if [ "$unfixed" -gt 0 ]; then echo fail; else echo pass; fi
    return 0
  fi
  echo fail
}

# --- Failure taxonomy (plan 074) --------------------------------------------
#
# mstack-run Step 7b asks failure_class what to do with a failed plan:
#   retryable    re-queue it (status: pending, attempts + 1) until retry_cap
#   environment  park it as blocked; the work is saved with save_plan_patch
#   permanent    terminal status: failed, as before the taxonomy existed
# FAILS CLOSED: an unknown, misspelled or empty reason is `permanent`, so a new
# reason can never put a broken plan into an endless retry loop.

# failure_class <reason>: print the class of a failed-reason. Only the first
# whitespace-delimited token counts, so `health-gate-unavailable (mypy: command
# not found)` is `environment`.
failure_class() {
  local token=""
  read -r token _ <<< "${1:-}"
  case "$token" in
    agent-error) echo retryable ;;
    health-gate-unavailable) echo environment ;;
    context-exhausted|missing-verification-checks|verification:|investigation-exhausted) echo permanent ;;
    *) echo permanent ;;
  esac
}

# retry_cap: print retry.max_attempts when it is a positive integer, else 3.
# Read through config.sh the way rule_enabled reads rules.<key>.
retry_cap() {
  local here val
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  val="$(bash "$here/config.sh" get retry.max_attempts 2>/dev/null || true)"
  case "$val" in
    ''|*[!0-9]*) echo 3; return 0 ;;
  esac
  if [ "$((10#$val))" -gt 0 ]; then echo "$((10#$val))"; else echo 3; fi
}

# save_plan_patch <out> <path>...: write one patch of the given repo-relative
# paths (run from the repository root) so `git apply <out>` restores them after
# the Step C rollback. Paths tracked at HEAD are diffed against HEAD (covers
# modified and deleted files); untracked paths go through `--no-index` against
# /dev/null (covers newly created files). Creates the parent directory. Returns
# nonzero when git cannot produce a diff; callers then report no saved work.
save_plan_patch() {
  local out="$1" path rc
  shift
  mkdir -p "$(dirname "$out")" || return 1
  : > "$out" || return 1
  for path in "$@"; do
    if git cat-file -e "HEAD:./$path" 2>/dev/null; then
      git diff --binary HEAD -- "$path" >> "$out" || return 1
    elif [ -e "$path" ]; then
      # `--no-index` exits 1 when the files differ, which is the expected case.
      rc=0
      git diff --binary --no-index -- /dev/null "$path" >> "$out" || rc=$?
      [ "$rc" -le 1 ] || return 1
    fi
  done
}

# --- Porcelain working-tree normalizer (plan 039) -------------------------
#
# The single shared shape for "the set of dirty/untracked paths" used by BOTH
# the Step-3 baseline capture (SKILL.md) AND `assert-work-committed`. If the
# two sides normalized differently the set subtraction would compare
# differently-shaped sets and silently mis-classify — so there is exactly one
# implementation here.
#
# Design points (each guards a concrete false-negative):
#   * `-uall`  — list files inside new/untracked directories INDIVIDUALLY, not
#                as a collapsed `dir/` entry. Without it, new work created
#                inside a pre-existing untracked directory would be invisible
#                to the completion check (the B4 false negative).
#   * `-z`     — NUL-delimited, UNQUOTED paths. The default porcelain output
#                quotes/escapes paths with spaces or unusual bytes and the old
#                `awk '{print $2}'` capture mangled them; `-z` gives the raw
#                path so spaces/quotes classify correctly.
#   * renames  — a rename/copy (index status R or C) emits TWO NUL tokens: the
#                NEW (destination) path first, then the ORIGINAL (source) path.
#                Both are emitted so a rename target is never dropped.
#
# Output: one normalized repo-relative path per line on stdout. Returns nonzero
# (fail closed) when `git status` itself cannot be read — callers must treat a
# nonzero return as "cannot verify", never as "clean". (Paths containing a
# literal newline are a theoretical edge git -z would encode; they are out of
# scope here — spaces/quotes/renames/untracked-dir contents are the guarded
# cases and are covered.)

# _porcelain_split: read a `git status --porcelain -z` stream from stdin and
# print one path per line, capturing both sides of a rename/copy. bash 3.2 NUL
# handling via `read -r -d ''`.
_porcelain_split() {
  local token x path expect_orig=0
  while IFS= read -r -d '' token; do
    if [ "$expect_orig" -eq 1 ]; then
      # This token is the rename/copy ORIGINAL (source) path — bare, no XY
      # prefix — that followed a destination token last iteration.
      printf '%s\n' "$token"
      expect_orig=0
      continue
    fi
    # token layout: char0=X, char1=Y, char2=space, chars3..=PATH.
    x="${token:0:1}"
    path="${token:3}"
    [ -n "$path" ] && printf '%s\n' "$path"
    case "$x" in
      R|C) expect_orig=1 ;;
    esac
  done
}

# porcelain_paths [root]: emit the normalized dirty/untracked path set for the
# repo (default: repo_root). Fail-closed: returns nonzero without emitting a
# partial set when git status cannot be read.
porcelain_paths() {
  local root="${1:-$(repo_root)}"
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/mstack-porcelain-XXXXXX")" || return 2
  if ! git -C "$root" status --porcelain -uall -z >"$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  _porcelain_split <"$tmp"
  rm -f "$tmp"
  return 0
}

# Execution manifest path
MANIFEST_FILE=".mstack/execution-manifest.json"

die()  { echo "error: $*" >&2; exit 1; }
warn() { echo "warn: $*" >&2; }
info() { echo "$*" >&2; }
