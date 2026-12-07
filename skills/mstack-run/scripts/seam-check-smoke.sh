#!/usr/bin/env bash
# Smoke test for seam-check.sh's shape verification (mstack plan 029), with
# emphasis on the normalization fallbacks added to fix two false-positive
# classes where a literal substring match (grep -qF) of an authoring-time,
# normalized shape token can never appear verbatim in real source:
#
#   - `kind: symbol`: shape `insertCheckpoint(store,entry)` (§3.2's
#     argument-name-only tuple) never matches real strict-TS source
#     (`insertCheckpoint(store: Store, entry: CheckpointEntry): void`).
#   - `kind: schema`: shape `entryUrl,hostname,pages` (§3.2's order-insensitive
#     field-name SET) never appears as a comma-joined literal — the fields are
#     scattered one-per-line across an `interface`/`type`/`class` body.
#
# Builds small repo-less fixtures under a temp dir (seam-check.sh falls back
# to $PWD as REPO_ROOT when not inside a git repo) and exercises the literal
# fast path plus both normalization fallbacks.
#
# Usage: bash skills/mstack-run/scripts/seam-check-smoke.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SEAM_CHECK="$SCRIPT_DIR/seam-check.sh"

fail() {
  echo "[seam-check-smoke] FAIL: $*" >&2
  exit 1
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/seam-check-smoke-XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

mkdir -p "$WORK/src"

assert_pass() {
  local label="$1" plan="$2"
  local out rc
  set +e
  out="$(cd "$WORK" && bash "$SEAM_CHECK" "$plan" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail "$label: expected exit 0, got $rc ($out)"
  echo "[seam-check-smoke] $label -> exit 0 (clean) as expected"
}

assert_stale() {
  local label="$1" plan="$2" grep_for="$3"
  local out rc
  set +e
  out="$(cd "$WORK" && bash "$SEAM_CHECK" "$plan" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 20 ] || fail "$label: expected exit 20, got $rc ($out)"
  case "$out" in
    *"$grep_for"*) ;;
    *) fail "$label: diagnostic missing '$grep_for' (got: $out)" ;;
  esac
  echo "[seam-check-smoke] $label -> exit 20 (stale) as expected"
}

# 1. Typed multi-arg function whose declaration carries type annotations the
# authoring-time shape has already stripped -> the literal grep -qF misses,
# but the normalized arg-name tuple matches -> pass (the false-positive bug
# this fix addresses).
cat > "$WORK/src/checkpoints.ts" <<'EOF'
export function insertCheckpoint(store: Store, entry: CheckpointEntry): void {
  store.run(entry);
}
EOF
cat > "$WORK/plan-typed-match.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: insertCheckpoint; shape: "insertCheckpoint(store,entry)"; file: src/checkpoints.ts
-->
EOF
assert_pass "1 typed-args normalized match" "plan-typed-match.md"

# 2. Same shape, but the real parameter names differ -> normalization still
# does not match -> genuine stale seam -> exit 20.
cat > "$WORK/src/checkpoints-wrong.ts" <<'EOF'
export function insertCheckpoint(db: Store, item: CheckpointEntry): void {
  db.run(item);
}
EOF
cat > "$WORK/plan-wrong-names.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: insertCheckpoint; shape: "insertCheckpoint(store,entry)"; file: src/checkpoints-wrong.ts
-->
EOF
assert_stale "2 wrong-argument-names" "plan-wrong-names.md" "normalized signatures compared"

# 3. Multi-line signature with a generic type and a default value -> the
# balanced multi-line capture + §3.2 normalization (strip generics, defaults,
# split on top-level commas only) still resolves to the right arg-name tuple.
cat > "$WORK/src/batch.ts" <<'EOF'
export function upsertBatch(
  store: Store,
  entries: Array<Entry>,
  options: BatchOptions = { flush: true }
): void {
  store.run(entries, options);
}
EOF
cat > "$WORK/plan-multiline-generic.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: upsertBatch; shape: "upsertBatch(store,entries,options)"; file: src/batch.ts
-->
EOF
assert_pass "3 multiline-generic-default match" "plan-multiline-generic.md"

# 4. The assumed symbol does not appear in the file at all -> no candidate to
# normalize -> genuine stale seam -> exit 20.
cat > "$WORK/src/empty.ts" <<'EOF'
export const NOTHING_HERE = true;
EOF
cat > "$WORK/plan-missing-fn.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: neverDefined; shape: "neverDefined(store,entry)"; file: src/empty.ts
-->
EOF
assert_stale "4 missing-function" "plan-missing-fn.md" "normalized signatures compared"

# 5. Existing literal-match behavior is unchanged: when the shape token
# appears verbatim (untyped source, matching seam-contracts.md §1.3's own
# `gate(plan, ctx)` example), the fast path still passes without needing the
# normalization fallback.
cat > "$WORK/src/gate.sh" <<'EOF'
gate() {
  : # function gate(plan, ctx) {
}
EOF
cat > "$WORK/plan-literal-match.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 026; kind: symbol; name: gate; shape: "gate(plan, ctx)"; file: src/gate.sh
-->
EOF
assert_pass "5 literal-match unchanged" "plan-literal-match.md"

# 6. (bonus) `const name = (args) =>` arrow-function form, explicitly called
# out as a form to handle.
cat > "$WORK/src/arrow.ts" <<'EOF'
export const replaceEvents = async (store: Store, runId: string, events: RunEvent[]): Promise<void> => {
  await store.replace(runId, events);
};
EOF
cat > "$WORK/plan-arrow-form.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: replaceEvents; shape: "replaceEvents(store,runId,events)"; file: src/arrow.ts
-->
EOF
assert_pass "6 const-arrow form match" "plan-arrow-form.md"

# 7. (bonus) class-method form (no `function` keyword).
cat > "$WORK/src/method.ts" <<'EOF'
class Store {
  insertRun(store: Store, input: InsertRunInput): RunRow {
    return store.create(input);
  }
}
EOF
cat > "$WORK/plan-class-method.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: symbol; name: insertRun; shape: "insertRun(store,input)"; file: src/method.ts
-->
EOF
assert_pass "7 class-method form match" "plan-class-method.md"

# 8. kind: schema, all listed fields present plus an extra member not in the
# shape -> the shape is an order-insensitive SET (§3.2), so extras are fine
# and the literal-list-never-appears-verbatim false positive is fixed.
cat > "$WORK/src/schema-full.ts" <<'EOF'
export interface SiteRunMetadata {
  entryUrl: string;
  hostname: string;
  requestedDepth: number;
  crawledPageCount: number | null;
  authUsed: boolean;
  authHeaderNames: string[] | null;
  pages: CrawledPage[] | null;
}
EOF
cat > "$WORK/plan-schema-full.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 043; kind: schema; name: SiteRunMetadata; shape: "entryUrl,hostname,requestedDepth,crawledPageCount,authUsed,pages"; file: src/schema-full.ts
-->
EOF
assert_pass "8 schema all-fields-plus-extras match" "plan-schema-full.md"

# 9. kind: schema, one listed field genuinely absent from the interface ->
# stale, and the diagnostic names the missing field.
cat > "$WORK/src/schema-missing.ts" <<'EOF'
export interface RankerOutput {
  confidence: number;
  rank: number;
}
EOF
cat > "$WORK/plan-schema-missing.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 020; kind: schema; name: RankerOutput; shape: "confidence,rank,label"; file: src/schema-missing.ts
-->
EOF
assert_stale "9 schema missing-field" "plan-schema-missing.md" "field 'label' not found"

# 10. kind: schema, a listed field declared optional (`field?: type`) still
# counts as present.
cat > "$WORK/src/schema-optional.ts" <<'EOF'
export type BatchOptions = {
  flush?: boolean;
  label: string;
};
EOF
cat > "$WORK/plan-schema-optional.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 035; kind: schema; name: BatchOptions; shape: "flush,label"; file: src/schema-optional.ts
-->
EOF
assert_pass "10 schema optional-field match" "plan-schema-optional.md"

# 11. (bonus) kind: schema, `readonly field: type` members still match (the
# `readonly` prefix precedes the word-boundary match, not part of it).
cat > "$WORK/src/schema-readonly.ts" <<'EOF'
export interface Frozen {
  readonly id: string;
  readonly createdAt: number;
}
EOF
cat > "$WORK/plan-schema-readonly.md" <<'EOF'
<!-- mstack:seam
produced:
assumed:
- from: 010; kind: schema; name: Frozen; shape: "id,createdAt"; file: src/schema-readonly.ts
-->
EOF
assert_pass "11 schema readonly-field match" "plan-schema-readonly.md"

echo "[seam-check-smoke] ok"
