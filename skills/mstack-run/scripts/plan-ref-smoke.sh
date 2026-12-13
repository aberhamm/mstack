#!/usr/bin/env bash
# Smoke test for the plan-reference resolver library in lib.sh (mstack plan
# 031). Exercises plan_title, plan_label, and resolve_plan_ref against this
# repo's own plans as well as isolated fixtures for parser and launch bounds.
#
# Usage: bash skills/mstack-run/scripts/plan-ref-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=skills/mstack-run/scripts/lib.sh
source "$SCRIPT_DIR/lib.sh"
# shellcheck source=skills/mstack-run/scripts/fixtures/plan-path.bash
# shellcheck disable=SC1091  # sourced fixture is not a standalone .sh input
source "$SCRIPT_DIR/fixtures/plan-path.bash"

fail() {
  echo "[plan-ref-smoke] FAIL: $*" >&2
  exit 1
}

err_file="$(mktemp "${TMPDIR:-/tmp}/plan-ref-smoke-XXXXXX")"
trap 'rm -f "$err_file"' EXIT

# 1. plan_label for a known archived ID (001) contains the real title.
label="$(plan_label 1)" || fail "plan_label 1 errored"
case "$label" in
  "001: "*"cognitive"*) ;;
  *) fail "plan_label 1 = '$label' does not match ^001: ...cognitive..." ;;
esac
echo "[plan-ref-smoke] plan_label 1 -> $label"

# 2. resolve_plan_ref by a unique slug/title fragment returns that plan's
# bare ID (first stdout field — see resolve_plan_ref's stdout contract).
out="$(resolve_plan_ref cognitive)" || fail "resolve_plan_ref cognitive errored"
id_field="${out%% *}"
[ "$id_field" = "1" ] || fail "resolve_plan_ref cognitive -> '$out' (id field '$id_field', expected 1)"
echo "[plan-ref-smoke] resolve_plan_ref cognitive -> $out"

# 3. An ambiguous fragment exits EXIT_REF_AMBIGUOUS. "review" whole-token
# matches multiple plan slugs/titles in this repo's backlog (034, 035, 036,
# 038, and archived 002, 026) without being an exact match for any of them.
set +e
resolve_plan_ref review >/dev/null 2>"$err_file"
code=$?
set -e
[ "$code" -eq "$EXIT_REF_AMBIGUOUS" ] || fail "resolve_plan_ref review exited $code, expected EXIT_REF_AMBIGUOUS ($EXIT_REF_AMBIGUOUS)"
grep -q "ambiguous ref 'review'" "$err_file" || fail "ambiguous stderr diagnostic missing candidate list"
echo "[plan-ref-smoke] resolve_plan_ref review -> exit $code (EXIT_REF_AMBIGUOUS) as expected"

# 4. An unknown fragment exits EXIT_REF_NOT_FOUND.
set +e
resolve_plan_ref zzz-not-a-real-plan-fragment >/dev/null 2>/dev/null
code=$?
set -e
[ "$code" -eq "$EXIT_REF_NOT_FOUND" ] || fail "resolve_plan_ref zzz-not-a-real-plan-fragment exited $code, expected EXIT_REF_NOT_FOUND ($EXIT_REF_NOT_FOUND)"
echo "[plan-ref-smoke] resolve_plan_ref zzz-not-a-real-plan-fragment -> exit $code (EXIT_REF_NOT_FOUND) as expected"

# 5. Whole-token boundary: "03" must NOT match 031/032/033 (no plan's id
# normalizes to 3 via this fragment, and it isn't a whole token in any
# slug/title either), so it resolves only via plan_file_for_id's id lookup —
# it must NOT ambiguously match the 03x plans by substring.
out="$(resolve_plan_ref 03)" || fail "resolve_plan_ref 03 errored"
id_field="${out%% *}"
[ "$id_field" = "3" ] || fail "resolve_plan_ref 03 -> '$out' (id field '$id_field', expected 3 via numeric-ID normalization, not a 031/032/033 substring match)"
echo "[plan-ref-smoke] resolve_plan_ref 03 -> $out (bare-ID normalization, not a substring match on 031/032/033)"

(
  fixture="$(mktemp -d "${TMPDIR:-/tmp}/plan-ref-fixture-XXXXXX")"
  trap 'rm -rf -- "$fixture"' EXIT
  pdir=docs/plans
  mkdir -p "$fixture/$pdir/archive" "$fixture/shims"
  cd "$fixture"
  git init -q
  launches="$fixture/launches"

  for tool in awk git tr basename head grep; do
    real="$(command -v "$tool")"
    # A POSIX shebang avoids /usr/bin/env launching another process per call.
    printf '#!/bin/sh\nprintf "%%s\\n" %s >> "%s"\nexec "%s" "$@"\n' \
      "$tool" "$launches" "$real" >"shims/$tool"
    chmod +x "shims/$tool"
  done
  export PATH="$fixture/shims:$PATH"

  write_plan() { printf '%s\n' --- "id: $2" "title: $3" --- >"$1"; }

  check_lookup() {
    local expected_rc="$1" expected_out="$2" rc=0
    shift 2
    : >"$launches"
    # The parent sourced lib.sh and resolved real repo plans above.
    ( _MSTACK_REPO_ROOT=""; "$@" ) >"$fixture/out" 2>"$fixture/err" || rc=$?
    [ "$rc" -eq "$expected_rc" ] || fail "$* exited $rc, expected $expected_rc"
    local out
    out="$(<"$fixture/out")"
    [ "$out" = "$expected_out" ] || fail "$* -> '$out', expected '$expected_out'"
  }

  count_launches() {
    local wanted="$1" tool
    launch_count=0 awk_count=0 git_count=0
    while IFS= read -r tool; do
      launch_count=$((launch_count + 1))
      case "$tool" in
        awk) awk_count=$((awk_count + 1)) ;;
        git) git_count=$((git_count + 1)) ;;
      esac
    done <"$launches"
    [ "$awk_count" -eq "$wanted" ] && [ "$git_count" -le 1 ] ||
      fail "expected $wanted awk and at most 1 git, got $awk_count awk and $git_count git"
    [ ! -s "$fixture/err" ] || fail "unexpected lookup stderr: $(<"$fixture/err")"
  }

  for ((i=55; i<59; i++)); do write_plan "$pdir/$i-plan.md" "$i" "Plan $i"; done
  write_plan "$pdir/059-distinct.md" 059 'Distinct marker'
  for ((i=100; i<155; i++)); do write_plan "$pdir/$i-extra.md" "$i" "Plan $i"; done
  for size in 60 5; do
    check_lookup 0 "$pdir/059-distinct.md" plan_file_for_id 59
    count_launches 1; numeric="$launch_count"
    check_lookup 1 '' plan_file_for_id 999
    count_launches 1; missing="$launch_count"
    check_lookup 0 '59 active' resolve_plan_ref MARKER
    count_launches 1; unique="$launch_count"
    check_lookup 0 '59 active' resolve_plan_ref 059
    count_launches 1; numeric_ref="$launch_count"
    check_lookup "$EXIT_REF_NOT_FOUND" '' resolve_plan_ref 0999
    count_launches 1; missing_ref="$launch_count"
    check_lookup "$EXIT_REF_NOT_FOUND" '' resolve_plan_ref unknown
    count_launches 1; missing_name="$launch_count"

    counts="$numeric $missing $unique $numeric_ref $missing_ref $missing_name"
    if [ "$size" -eq 60 ]; then
      large_counts="$counts"
      rm -- "$pdir"/*-extra.md
    else
      [ "$counts" = "$large_counts" ] || fail "launch counts changed: 60 plans ($large_counts), 5 plans ($counts)"
    fi
  done

  printf 'id: 60\ntitle: Not frontmatter\n' >"$pdir/060-bare.md"
  printf '%s\n' --- 'id: ' 'id: 61' 'title: Empty ID' --- >"$pdir/061-no-id.md"
  printf '%s\n' --- 'id: 0062' 'title: ' 'title: Wrong title' --- >"$pdir/062-empty-title.md"
  printf '%s\r\n' --- 'id: 063  ' 'title: CRLF title  ' --- >"$pdir/063-crlf.md"
  printf '%s\n' --- 'id: 0064' 'title: Not closed' >"$pdir/064-open.md"
  printf '%s\n' --- 'title: Body fences' --- '' --- 'id: 65' --- >"$pdir/065-body-fences.md"
  : >"$pdir/066-empty.md"
  write_plan "$pdir/archive/059-duplicate.md" 059 'Duplicate archived'
  write_plan "$pdir/archive/007-archived.md" 007 'Archived only'
  write_plan "$pdir/000-zero.md" 000 Zero
  write_plan "$pdir/custom.md" 'custom' 'Literal \t ref'
  write_plan "$pdir/070-key.md" 070 'Exact slug'
  write_plan "$pdir/071-key-part.md" 071 'Exact title'
  write_plan "$pdir/072-other.md" 072 'Part and title'

  for id in 60 61 65 66; do check_lookup 1 '' plan_file_for_id "$id"; done
  check_lookup 0 'empty title' plan_title 62
  check_lookup 0 '62 active' resolve_plan_ref EMPTY-TITLE
  check_lookup 0 '63 active' resolve_plan_ref 'crlf title'
  check_lookup 0 '064: Not closed' plan_label 64
  check_lookup 0 "$pdir/059-distinct.md" plan_file_for_id 59
  check_lookup 0 '59 active' resolve_plan_ref 0059
  check_lookup 0 '7 archived' resolve_plan_ref 007
  check_lookup 0 '0 active' resolve_plan_ref 000
  check_lookup 0 "$pdir/custom.md" plan_file_for_id custom
  check_lookup 0 'custom active' resolve_plan_ref 'LITERAL \T REF'
  check_lookup 0 '70 active' resolve_plan_ref KEY
  check_lookup 0 '71 active' resolve_plan_ref 'exact title'
  check_lookup "$EXIT_REF_AMBIGUOUS" '' resolve_plan_ref part
  printf '%s\n' "resolve_plan_ref: ambiguous ref 'part' matches multiple plans:" \
    '071: Exact title' '072: Part and title' >"$fixture/expected-err"
  cmp -s "$fixture/expected-err" "$fixture/err" || fail "ambiguous stderr differs: $(<"$fixture/err")"

  : > "$launches"
  (
    _MSTACK_REPO_ROOT=""
    repo_root >/dev/null
    [ "$(plan_relpath "$pdir/059-distinct.md")" = "$pdir/059-distinct.md" ] || fail 'plan_relpath did not resolve the fixture path'
  )
  git_count=0
  while IFS= read -r tool; do
    if [ "$tool" = git ]; then git_count=$((git_count + 1)); fi
  done < "$launches"
  [ "$git_count" -eq 2 ] || fail "path resolution launched Git $git_count times, expected 2"

  rm -- "$pdir"/archive/*.md
  rmdir "$pdir/archive"
  for wanted in 1 0; do
    printf '%s\n' 'next ref' | (
      check_lookup 1 '' plan_file_for_id 999
      count_launches "$wanted"
      check_lookup "$EXIT_REF_NOT_FOUND" '' resolve_plan_ref unknown
      count_launches "$wanted"
      IFS= read -r remaining && [ "$remaining" = 'next ref' ] || fail 'lookup consumed stdin'
    )
    if [ "$wanted" -eq 1 ]; then rm -- "$pdir"/*.md; fi
  done
  echo '[plan-ref-smoke] fixture behavior and launch bounds passed'
)

(
  fixture="$(mktemp -d "${TMPDIR:-/tmp}/plan-relpath-fixture-XXXXXX")"
  trap 'rm -rf -- "$fixture"' EXIT
  mkdir -p "$fixture/repo/docs/plans" "$fixture/other"
  git -C "$fixture/repo" init -q
  git -C "$fixture/other" init -q
  rel='docs/plans/801-path.md'
  printf '%s\n' --- 'id: 801' 'title: Plan path' --- > "$fixture/repo/$rel"
  touch "$fixture/repo/root plan.md" "$fixture/external plan.md" "$fixture/other/other plan.md"

  # Invoked by with_plan_dir_link.
  # shellcheck disable=SC2329
  check_linked_paths() {
    local linked="$1" arg expected resolved
    local -a args
    cd "$linked"
    _MSTACK_REPO_ROOT=""
    repo_root >/dev/null
    expected="$(plan_file_for_id 801)"
    args=("$rel" "$linked/$rel" "$fixture/repo/$rel")
    if [[ "$OSTYPE" == msys* ]]; then args+=("$(cygpath -m "$linked/$rel")" "$(cygpath -w "$linked/$rel")"); fi
    for arg in "${args[@]}"; do
      [ "$(plan_relpath "$arg")" = "$expected" ] || fail "unexpected repo path for $arg"
    done
    [ "$(plan_relpath 801)" = "$expected" ] || fail 'numeric plan ID stopped resolving'
    [ "$(plan_relpath 'root plan.md')" = 'root plan.md' ] || fail 'empty Git prefix did not resolve'
    cd docs
    [ "$(plan_relpath plans/801-path.md)" = "$expected" ] || fail 'plan path from a subdirectory did not resolve'
    for arg in "$fixture/external plan.md" "$fixture/other/other plan.md"; do
      resolved="$(plan_relpath "$arg")" || fail "could not resolve external file: $arg"
      case "$resolved" in /*|[A-Za-z]:[\\/]*) ;; *) fail "external path is not absolute: $resolved" ;; esac
      [ "$resolved" -ef "$arg" ] || fail "external path did not identify $arg: $resolved"
    done
  }
  with_plan_dir_link "$fixture/repo" "$fixture/linked" check_linked_paths
  echo '[plan-ref-smoke] linked, root-level, nested, ID, and external paths passed'
)

echo "[plan-ref-smoke] ok"
