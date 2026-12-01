#!/usr/bin/env bash
# seam-check.sh — JIT seam re-validation at plan pickup (mstack plan 029).
#
# Given a plan file, parse its `<!-- mstack:seam ... -->` block (the
# machine-readable contract emitted by plan-doctor, grammar fixed in
# skills/mstack-plan-doctor/references/seam-contracts.md) and verify each
# `assumed:` entry against the REAL repository.
#
# Verifiability rule (identical to seam-contracts.md §4): an assumed entry is
# VERIFIABLE iff it carries a `file:` path. When verifiable, the file must exist
# (`test -f`) and, if a `shape:` is present, the shape token must appear WITHIN
# that file. An entry with NO `file:` is UNVERIFIABLE -> skipped, never blocks.
# A bare `name:` is NEVER grepped repo-wide.
#
# Shape matching: the fast path is a literal substring match (`grep -qF`) of
# the normalized shape token against the raw file text. Real source never
# contains that literal token for either `symbol` or `schema` kinds, so two
# kind-specific fallbacks apply when the literal match misses:
#
#   - `kind: symbol`, shape `name(args)` (seam-contracts.md §3.2:
#     argument-name-only tuple, e.g. `insertCheckpoint(store,entry)`): real
#     strict TypeScript source carries type annotations the authoring-time
#     shape has already stripped (`insertCheckpoint(store: Store, entry:
#     CheckpointEntry): void`). A normalization fallback locates each `name(`
#     / `name = (` occurrence in the file, captures its (possibly multi-line)
#     argument list, strips type annotations/defaults/optional
#     markers/modifiers per §3.2, and compares the resulting arg-name tuple to
#     the shape. See shape_matches_normalized() below.
#
#   - `kind: schema`, shape = the comma-joined **set** of field names (§3.2:
#     order-insensitive): a comma-joined field list can never appear verbatim
#     in a `interface`/`type`/`class` block (or a SQL `CREATE TABLE`, as a
#     best-effort extension beyond what seam-contracts.md's grammar defines).
#     A fallback locates the `interface NAME` / `type NAME =` / `class NAME`
#     block (or `CREATE TABLE NAME`) and checks each listed field appears as a
#     member (`field:`, `field?:`, `readonly field:` — or, for SQL, a column
#     token) within that block. Per §3.2's order-insensitive SET semantics,
#     extra members in the real type are fine; only a listed-but-absent field
#     is stale. See schema_check_fields() below.
#
# Exit codes (this script's own contract, distinct from pick-next.sh's 10-19):
#   0  = clean, OR no seam block, OR all assumed entries UNVERIFIABLE
#   20 = confirmed stale seam (verifiable file missing or shape token absent),
#        with a one-line stderr diagnostic
#
# Usage: seam-check.sh <plan-file>

set -euo pipefail

EXIT_STALE_SEAM=20

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
  echo "seam-check: usage: seam-check.sh <plan-file>" >&2
  exit 2
fi

PLAN_FILE="$1"

if [ ! -f "$PLAN_FILE" ]; then
  echo "seam-check: plan file not found: $PLAN_FILE" >&2
  exit 2
fi

# Repo root for resolving `file:` paths (mirror lib.sh fallback behavior).
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || echo "$PWD")"

# Plan id: prefer the frontmatter `id:` field, fall back to a leading numeric
# prefix in the filename, else the basename.
PLAN_ID="$(awk -F': ' '/^id:[[:space:]]*/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$PLAN_FILE")"
if [ -z "$PLAN_ID" ]; then
  PLAN_ID="$(basename "$PLAN_FILE" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')"
fi
[ -n "$PLAN_ID" ] || PLAN_ID="$(basename "$PLAN_FILE")"

# Extract VERIFIABLE assumed entries (those carrying a `file:`) as tab-separated
# records: name<TAB>file<TAB>shape<TAB>kind. The awk walks the seam block,
# isolates the `assumed:` section, and parses each entry line respecting `; `
# field separators at the top level (i.e. not inside double-quoted values).
ENTRIES="$(awk '
  function parse(line,    i, c, n, fld, esc, inq, fields, k, kv, key, val) {
    sub(/^- /, "", line)
    n = 0; fld = ""; inq = 0; esc = 0
    for (i = 1; i <= length(line); i++) {
      c = substr(line, i, 1)
      if (esc) { fld = fld c; esc = 0; continue }
      if (c == "\\" && inq) { fld = fld c; esc = 1; continue }
      if (c == "\"") { inq = !inq; fld = fld c; continue }
      if (!inq && c == ";" && substr(line, i + 1, 1) == " ") {
        fields[++n] = fld; fld = ""; i++; continue
      }
      fld = fld c
    }
    fields[++n] = fld
    name = ""; file = ""; shape = ""; kind = ""
    for (k = 1; k <= n; k++) {
      kv = fields[k]
      key = kv; sub(/: .*$/, "", key)
      val = kv; sub(/^[^:]*: /, "", val)
      if (key == "name") name = val
      else if (key == "file") file = val
      else if (key == "shape") shape = unquote(val)
      else if (key == "kind") kind = val
    }
  }
  function unquote(v,    inner) {
    if (substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"") {
      inner = substr(v, 2, length(v) - 2)
      gsub(/\\"/, "\"", inner)
      gsub(/\\\\/, "\\", inner)
      return inner
    }
    return v
  }
  $0 == "<!-- mstack:seam" { inblock = 1; next }
  inblock && $0 == "-->" { inblock = 0; inass = 0; next }
  inblock && $0 == "produced:" { inass = 0; next }
  inblock && $0 == "assumed:" { inass = 1; next }
  inass && substr($0, 1, 2) == "- " {
    parse($0)
    if (file != "") printf "%s\t%s\t%s\t%s\n", name, file, shape, kind
  }
' "$PLAN_FILE")"

# No verifiable assumed entries (no block, empty assumed section, or all
# UNVERIFIABLE) -> clean.
if [ -z "$ENTRIES" ]; then
  exit 0
fi

# shape_matches_normalized FILE NAME ARGS
#
# Fallback for when a literal substring match of a `name(args)`-shaped token
# misses against typed source (seam-contracts.md §3.2: the shape is already
# normalized to an argument-name-only tuple at authoring time, but real
# strict-TS declarations carry type annotations/defaults/etc. the literal
# shape never contains). Scans FILE for each occurrence of `NAME(` or
# `NAME = (` (optionally `async`) at a word boundary — covering `function
# name(...)`, class-method `name(...)`, and `const name = (...) =>` forms —
# captures the (possibly multi-line) argument list up to its balanced closing
# paren, normalizes it per §3.2 (strip type annotations incl. generics/
# unions/arrays, default values, `?` optional markers, `readonly`/access
# modifiers, and whitespace; split on top-level commas only), and compares
# the resulting `a,b,c` tuple against ARGS. Prints nothing; exits 0 on a
# match, 1 otherwise. Pure awk — no new dependencies.
shape_matches_normalized() {
  local _file="$1" _name="$2" _args="$3"
  awk -v name="$_name" -v want="$_args" '
    # Normalize one top-level argument segment to its bare parameter name:
    # strip a leading rest marker, leading modifiers, a trailing default
    # value (first top-level "="), then a trailing type annotation (first
    # top-level ":"), then a trailing "?" optional marker.
    function normalize_one(seg,    i, c, d, n, cut) {
      gsub(/^[ \t\n]+/, "", seg)
      gsub(/[ \t\n]+$/, "", seg)
      if (seg == "") return ""
      sub(/^\.\.\./, "", seg)
      while (seg ~ /^(public|private|protected|readonly)[ \t]+/) {
        sub(/^(public|private|protected|readonly)[ \t]+/, "", seg)
      }
      # cut at first top-level "="
      d = 0; cut = 0; n = length(seg)
      for (i = 1; i <= n; i++) {
        c = substr(seg, i, 1)
        if (c == "(" || c == "[" || c == "{" || c == "<") d++
        else if (c == ")" || c == "]" || c == "}" || c == ">") { if (d > 0) d-- }
        else if (c == "=" && d == 0) { cut = i; break }
      }
      if (cut > 0) seg = substr(seg, 1, cut - 1)
      gsub(/[ \t\n]+$/, "", seg)
      # cut at first top-level ":"
      d = 0; cut = 0; n = length(seg)
      for (i = 1; i <= n; i++) {
        c = substr(seg, i, 1)
        if (c == "(" || c == "[" || c == "{" || c == "<") d++
        else if (c == ")" || c == "]" || c == "}" || c == ">") { if (d > 0) d-- }
        else if (c == ":" && d == 0) { cut = i; break }
      }
      if (cut > 0) seg = substr(seg, 1, cut - 1)
      gsub(/^[ \t\n]+/, "", seg)
      gsub(/[ \t\n]+$/, "", seg)
      sub(/\?$/, "", seg)
      gsub(/[ \t\n]+$/, "", seg)
      return seg
    }
    # Normalize a full raw argument-list string (text between the outer
    # parens) to a comma-joined tuple of bare parameter names, splitting on
    # top-level commas only (nested (), [], {}, <> do not split).
    function normalize_args(s,    segs, nseg, i, c, d, n, buf, nm, out) {
      nseg = 0; d = 0; buf = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "(" || c == "[" || c == "{" || c == "<") d++
        else if (c == ")" || c == "]" || c == "}" || c == ">") { if (d > 0) d-- }
        if (c == "," && d == 0) { segs[++nseg] = buf; buf = "" }
        else buf = buf c
      }
      if (buf != "" || nseg > 0) segs[++nseg] = buf
      out = ""
      for (i = 1; i <= nseg; i++) {
        nm = normalize_one(segs[i])
        if (nm == "") continue
        out = (out == "" ? nm : out "," nm)
      }
      return out
    }
    { text = text $0 "\n" }
    END {
      found = 0
      n = length(text)
      i = 1
      while (i <= n) {
        idx = index(substr(text, i), name)
        if (idx == 0) break
        pos = i + idx - 1
        before = (pos == 1) ? "" : substr(text, pos - 1, 1)
        nameend = pos + length(name)
        after = substr(text, nameend, 1)
        if (before ~ /[A-Za-z0-9_$]/ || after ~ /[A-Za-z0-9_$]/) { i = pos + 1; continue }
        j = nameend
        while (substr(text, j, 1) ~ /[ \t\n]/) j++
        openparen = 0
        if (substr(text, j, 1) == "(") {
          openparen = j
        } else if (substr(text, j, 1) == "=") {
          k = j + 1
          while (substr(text, k, 1) ~ /[ \t\n]/) k++
          if (substr(text, k, 6) == "async ") {
            k += 6
            while (substr(text, k, 1) ~ /[ \t\n]/) k++
          }
          if (substr(text, k, 1) == "(") openparen = k
        }
        if (openparen == 0) { i = pos + 1; continue }
        depth = 0; p = openparen; closeparen = 0
        limit = openparen + 4000
        if (limit > n) limit = n
        while (p <= limit) {
          c = substr(text, p, 1)
          if (c == "(") depth++
          else if (c == ")") { depth--; if (depth == 0) { closeparen = p; break } }
          p++
        }
        if (closeparen == 0) { i = pos + 1; continue }
        argtext = substr(text, openparen + 1, closeparen - openparen - 1)
        if (normalize_args(argtext) == want) { found = 1; break }
        i = pos + 1
      }
      exit (found ? 0 : 1)
    }
  ' "$_file"
}

# schema_check_fields FILE NAME FIELDS_CSV
#
# Fallback for a `kind: schema` shape (seam-contracts.md §3.2: the
# order-insensitive SET of field names, e.g.
# `entryUrl,hostname,requestedDepth,crawledPageCount,authUsed,pages`), which
# can never appear verbatim in real source — it is scattered across an
# `interface`/`type`/`class` body (or a SQL table), one field per member
# declaration line, interleaved with other members and type syntax.
#
# Locates the `interface NAME { ... }` / `type NAME = { ... }` / `class NAME {
# ... }` block (first `{` found within ~400 chars after NAME, then its
# balanced closing `}`, bounded to ~20000 chars so a runaway/unbalanced file
# can't hang the scan), or — best-effort, since seam-contracts.md does not
# itself define a SQL grammar — a `CREATE TABLE NAME ( ... )` block. Within
# whichever block is found, checks each of FIELDS_CSV appears as a member:
# for TS, `field` at a word boundary followed (after optional whitespace and
# an optional `?`) by `:` — matching `field:`, `field?:`, and
# `readonly field:` alike, since the `readonly`/access-modifier prefix is not
# part of what the boundary check requires. For SQL, a bare word-boundary
# match (no trailing `:`) since columns have no such marker. Per §3.2's SET
# semantics, extra members in the real type are allowed — only a
# listed-but-absent field is stale.
#
# On success: prints nothing, exits 0. On failure: prints the first missing
# field name (or the literal string "<no-block>" if no interface/type/class/
# table named NAME could be located at all) and exits 1.
schema_check_fields() {
  local _file="$1" _name="$2" _fields_csv="$3"
  awk -v name="$_name" -v fields="$_fields_csv" '
    # Locate NAME at a word boundary preceded (within the prior ~30 chars) by
    # one of the TS declaration keywords, then capture its brace-delimited
    # body. Returns the body text, or "" if no such block is found.
    function find_ts_block(   i, idx, pos, before, afterpos, after, winstart, win,
                               p, c, depth, openb, closeb, limit2, limit3, n2) {
      n2 = length(text)
      i = 1
      while (i <= n2) {
        idx = index(substr(text, i), name)
        if (idx == 0) break
        pos = i + idx - 1
        before = (pos == 1) ? "" : substr(text, pos - 1, 1)
        afterpos = pos + length(name)
        after = substr(text, afterpos, 1)
        if (before ~ /[A-Za-z0-9_$]/ || after ~ /[A-Za-z0-9_$]/) { i = pos + 1; continue }
        winstart = pos - 30; if (winstart < 1) winstart = 1
        win = substr(text, winstart, pos - winstart)
        if (win ~ /(^|[^A-Za-z0-9_$])(interface|type|class)[ \t]+$/) {
          p = afterpos; openb = 0
          limit2 = afterpos + 400; if (limit2 > n2) limit2 = n2
          while (p <= limit2) {
            c = substr(text, p, 1)
            if (c == "{") { openb = p; break }
            if (c == ";") break
            p++
          }
          if (openb > 0) {
            depth = 0; p = openb; closeb = 0
            limit3 = openb + 20000; if (limit3 > n2) limit3 = n2
            while (p <= limit3) {
              c = substr(text, p, 1)
              if (c == "{") depth++
              else if (c == "}") { depth--; if (depth == 0) { closeb = p; break } }
              p++
            }
            if (closeb > 0) return substr(text, openb + 1, closeb - openb - 1)
          }
        }
        i = pos + 1
      }
      return ""
    }
    # Best-effort SQL fallback: NAME preceded by CREATE TABLE (optionally
    # IF NOT EXISTS, optionally quoted), capturing its paren-delimited column
    # list. seam-contracts.md does not define this grammar; this is a
    # pragmatic extension, not part of the spec contract.
    function find_sql_block(   i, idx, pos, before, afterpos, after, winstart, win,
                                p, c, depth, openp, closep, limit2, limit3, n2) {
      n2 = length(text)
      i = 1
      while (i <= n2) {
        idx = index(substr(text, i), name)
        if (idx == 0) break
        pos = i + idx - 1
        before = (pos == 1) ? "" : substr(text, pos - 1, 1)
        afterpos = pos + length(name)
        after = substr(text, afterpos, 1)
        if (before ~ /[A-Za-z0-9_$]/ || after ~ /[A-Za-z0-9_$]/) { i = pos + 1; continue }
        winstart = pos - 40; if (winstart < 1) winstart = 1
        win = tolower(substr(text, winstart, pos - winstart))
        if (win ~ /(^|[^a-z0-9_$])create[ \t]+table([ \t]+if[ \t]+not[ \t]+exists)?[ \t]+[`"]?$/) {
          p = afterpos; openp = 0
          limit2 = afterpos + 40; if (limit2 > n2) limit2 = n2
          while (p <= limit2) {
            c = substr(text, p, 1)
            if (c == "(") { openp = p; break }
            if (c == ";") break
            p++
          }
          if (openp > 0) {
            depth = 0; p = openp; closep = 0
            limit3 = openp + 20000; if (limit3 > n2) limit3 = n2
            while (p <= limit3) {
              c = substr(text, p, 1)
              if (c == "(") depth++
              else if (c == ")") { depth--; if (depth == 0) { closep = p; break } }
              p++
            }
            if (closep > 0) return substr(text, openp + 1, closep - openp - 1)
          }
        }
        i = pos + 1
      }
      return ""
    }
    function field_present_ts(block, fname,    n3, i, idx, pos, before, afterpos, after, j) {
      n3 = length(block)
      i = 1
      while (i <= n3) {
        idx = index(substr(block, i), fname)
        if (idx == 0) return 0
        pos = i + idx - 1
        before = (pos == 1) ? "" : substr(block, pos - 1, 1)
        afterpos = pos + length(fname)
        after = substr(block, afterpos, 1)
        if (before ~ /[A-Za-z0-9_$]/ || after ~ /[A-Za-z0-9_$]/) { i = pos + 1; continue }
        j = afterpos
        while (substr(block, j, 1) ~ /[ \t\n]/) j++
        if (substr(block, j, 1) == "?") {
          j++
          while (substr(block, j, 1) ~ /[ \t\n]/) j++
        }
        if (substr(block, j, 1) == ":") return 1
        i = pos + 1
      }
      return 0
    }
    function field_present_sql(block, fname,    n3, i, idx, pos, before, afterpos, after) {
      n3 = length(block)
      i = 1
      while (i <= n3) {
        idx = index(substr(block, i), fname)
        if (idx == 0) return 0
        pos = i + idx - 1
        before = (pos == 1) ? "" : substr(block, pos - 1, 1)
        afterpos = pos + length(fname)
        after = substr(block, afterpos, 1)
        if (before ~ /[A-Za-z0-9_$]/ || after ~ /[A-Za-z0-9_$]/) { i = pos + 1; continue }
        return 1
      }
      return 0
    }
    { text = text $0 "\n" }
    END {
      block = find_ts_block()
      kindfound = "ts"
      if (block == "") { block = find_sql_block(); kindfound = "sql" }
      if (block == "") { print "<no-block>"; exit 1 }
      nf = split(fields, farr, ",")
      for (fi = 1; fi <= nf; fi++) {
        f = farr[fi]
        gsub(/^[ \t]+/, "", f); gsub(/[ \t]+$/, "", f)
        if (f == "") continue
        ok = (kindfound == "ts") ? field_present_ts(block, f) : field_present_sql(block, f)
        if (!ok) { print f; exit 1 }
      }
      exit 0
    }
  ' "$_file"
}

while IFS=$'\t' read -r name file shape kind; do
  [ -n "$file" ] || continue
  abs="$file"
  case "$file" in
    /*) abs="$file" ;;
    *)  abs="$REPO_ROOT/$file" ;;
  esac
  if [ ! -f "$abs" ]; then
    echo "seam-check: plan ${PLAN_ID}: stale seam — assumed ${name:-?} file '${file}' not found" >&2
    exit "$EXIT_STALE_SEAM"
  fi
  if [ -n "$shape" ]; then
    if ! grep -qF -- "$shape" "$abs"; then
      normalized_ok=1
      attempted_normalization=0
      missing_field=""
      if [ "$kind" = "schema" ]; then
        attempted_normalization=1
        if missing_field="$(schema_check_fields "$abs" "$name" "$shape")"; then
          normalized_ok=0
        fi
      elif [[ "$shape" =~ ^([A-Za-z_][A-Za-z0-9_]*)\((.*)\)$ ]]; then
        attempted_normalization=1
        s_name="${BASH_REMATCH[1]}"
        s_args="${BASH_REMATCH[2]}"
        if shape_matches_normalized "$abs" "$s_name" "$s_args"; then
          normalized_ok=0
        fi
      fi
      if [ "$normalized_ok" -ne 0 ]; then
        detail=""
        if [ "$attempted_normalization" -eq 1 ]; then
          if [ "$kind" = "schema" ]; then
            if [ "$missing_field" = "<no-block>" ]; then
              detail=" (no interface/type/class/table named '${name}' found to verify fields against)"
            else
              detail=" (field '${missing_field}' not found in '${name}')"
            fi
          else
            detail=" (normalized signatures compared, no match)"
          fi
        fi
        echo "seam-check: plan ${PLAN_ID}: stale seam — assumed ${name:-?} shape '${shape}' absent from '${file}'${detail}" >&2
        exit "$EXIT_STALE_SEAM"
      fi
    fi
  fi
done <<< "$ENTRIES"

exit 0
