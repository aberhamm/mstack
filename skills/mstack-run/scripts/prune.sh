#!/usr/bin/env bash
# prune.sh — report, and on an explicit --apply remove, finished mstack run
# state and integrated worktrees in one repo (plan 102).
#
# Report-only by default: every scanned leftover is listed with its size and
# either `prune <eligible|over-budget>` or `keep <reason>`. Nothing on disk
# changes. With --apply it re-checks each `prune` entry immediately before
# acting, moves the MEDIA files of run-state entries to the Trash (text stays
# in place forever) and removes worktrees through `git worktree remove` (no
# force: git itself refuses anything dirty). No environment variable or config
# key turns --apply on.
#
# Usage:
#   prune.sh [--repo DIR] [--ref REF] [--days N] [--budget-gb N] [--keep-plans N]
#            [--large-mb N] [--json] [--write-approval FILE]
#   prune.sh [--repo DIR] [--ref REF] [--days N] [--budget-gb N] [--keep-plans N]
#            --apply [--paths-from FILE]
#
# Report line:  <prune|keep>\t<run-state|worktree>\t<bytes>\t<path>\t<reason>
# Large flag:   large\t<run-state|worktree>\t<bytes>\t<path>\tover-<N>MB
# Footer:       total\t<prune|keep>\t<run-state|worktree>\t<count>\t<bytes> (x4)
#               text\tkept\t<file count>\t<bytes>
#               budget\t<budget bytes>\t<TOTAL>\t<PROJECTED>\t<under|over|off>
# Apply line:   <trashed|removed|skip|failed>\t<class>\t<path>\t<detail>
#
# Scanned run state (and nothing else under .mstack/): the children of
# .mstack/evidence/, .mstack/completed-worktree-state/ and
# .mstack/retained-worktree-evidence/, plus top-level .mstack/recovery-* and
# .mstack/execution-* DIRECTORIES. Scanned worktrees: those the primary
# checkout registers whose path is under <repo>/.worktrees/.
#
# Environment: TMUX_TMPDIR (tmux socket directory), MSTACK_TRASH_DIR (default
# $HOME/.Trash), MSTACK_SKILL_DIR (an extra installed-skill directory), and the
# test hooks PRUNE_TEST_BEFORE_ACT (a bash snippet run with the entry path as
# $1 just before each --apply re-check) and PRUNE_TEST_BUDGET_BYTES (the
# budget in bytes, overriding --budget-gb; it can only change which entries
# are proposed, never turn --apply on).
#
# Exit: 0 ok, 2 usage, EXIT_PRUNE_NO_REF (41) no integration ref,
# EXIT_PRUNE_APPLY_PARTIAL (42) an --apply action failed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=skills/mstack-run/scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

# TEXT is kept forever: a file named like the verification record
# (.mstack/evidence/plan-<id>/summary.md, references/verification-spec.md), any
# size, or a file with one of these extensions (case-insensitive) whose du -k
# size is under PRUNE_TEXT_MAX_KB. Every other regular file is MEDIA. Symlinks
# and other non-regular files count as text and are never moved.
PRUNE_SUMMARY_NAME="summary.md"
PRUNE_TEXT_EXTS=(md txt json log)
PRUNE_TEXT_MAX_KB=1024

# Ignored content a worktree may hold and still be removable: dependency and
# build output that can be regenerated. Trailing `/` = directory segment
# (globs allowed); no slash = file name. Matched on path segments, never on
# substrings. Any other ignored path keeps the worktree.
REGENERABLE=(
  node_modules/ '.venv*/' venv/ __pycache__/ .pytest_cache/ .mypy_cache/
  .ruff_cache/ dist/ build/ .next/ .turbo/ coverage/ target/ test-results/
  .DS_Store
)

RUN_STATE_DIRS=(evidence completed-worktree-state retained-worktree-evidence)
SKILL_ROOT_NAMES=(.github/skills .agents/skills .claude/skills .cursor/skills .gemini/skills)

usage() {
  sed -n '13,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

# --- arguments ---------------------------------------------------------------

REPO_ARG="$PWD" REF_ARG="" DAYS=14 BUDGET_GB=5 KEEP_PLANS=3 LARGE_MB=10240
JSON=0 APPLY=0 APPROVAL_OUT="" PATHS_FROM=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; REPO_ARG="$2"; shift 2 ;;
    --ref) [ "$#" -ge 2 ] || usage; REF_ARG="$2"; shift 2 ;;
    --days) [ "$#" -ge 2 ] || usage; DAYS="$2"; shift 2 ;;
    --budget-gb) [ "$#" -ge 2 ] || usage; BUDGET_GB="$2"; shift 2 ;;
    --keep-plans) [ "$#" -ge 2 ] || usage; KEEP_PLANS="$2"; shift 2 ;;
    --large-mb) [ "$#" -ge 2 ] || usage; LARGE_MB="$2"; shift 2 ;;
    --json) JSON=1; shift ;;
    --write-approval) [ "$#" -ge 2 ] || usage; APPROVAL_OUT="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --paths-from) [ "$#" -ge 2 ] || usage; PATHS_FROM="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "prune.sh: unknown argument: $1" >&2; usage ;;
  esac
done
for _pair in "--days:$DAYS" "--budget-gb:$BUDGET_GB" "--keep-plans:$KEEP_PLANS" "--large-mb:$LARGE_MB" \
             "PRUNE_TEST_BUDGET_BYTES:${PRUNE_TEST_BUDGET_BYTES:-0}"; do
  [[ "${_pair#*:}" =~ ^[0-9]+$ ]] || { echo "prune.sh: ${_pair%%:*} needs a whole number" >&2; exit 2; }
done
if [ "$APPLY" = 1 ]; then
  [ "$JSON" = 0 ] && [ -z "$APPROVAL_OUT" ] \
    || { echo "prune.sh: --json and --write-approval are report-mode flags" >&2; exit 2; }
  if [ -n "$PATHS_FROM" ] && [ ! -r "$PATHS_FROM" ]; then
    echo "prune.sh: --paths-from file is not readable: $PATHS_FROM" >&2
    exit 2
  fi
elif [ -n "$PATHS_FROM" ]; then
  echo "prune.sh: --paths-from needs --apply" >&2
  exit 2
fi
if [ -n "${PRUNE_TEST_BUDGET_BYTES:-}" ]; then
  BUDGET_BYTES=$((10#$PRUNE_TEST_BUDGET_BYTES))
else
  BUDGET_BYTES=$((10#$BUDGET_GB * 1073741824))
fi
KEEP_PLANS=$((10#$KEEP_PLANS))

PRUNE_TMP=""
trap '[ -z "$PRUNE_TMP" ] || rm -f -- "$PRUNE_TMP"' EXIT

# --- path and size helpers ---------------------------------------------------

# canon_path <path>: physical absolute path; for a missing leaf, the physical
# parent plus the leaf name.
canon_path() {
  local p="$1" parent
  if [ -d "$p" ]; then
    (cd -P -- "$p" 2>/dev/null && pwd -P) && return 0
  fi
  parent="$(cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P)" || { printf '%s\n' "$p"; return 0; }
  printf '%s/%s\n' "$parent" "$(basename -- "$p")"
}

# size_bytes <path>: du -sk times 1024; 0 when the path is gone.
size_bytes() {
  local kb
  kb="$(du -sk -- "$1" 2>/dev/null | awk '{print $1; exit}')"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo $((kb * 1024))
}

device_of() { perl -e 'my @s = stat($ARGV[0]); print @s ? $s[0] : "", "\n"' -- "$1"; }

# WALK_PL <entry> <list:0|1> <max text kb> <summary name> <ext>...
# One walk of a run-state entry, never following symlinks. Prints
#   <media kb> <media count> <newest media mtime> <text kb> <text count> <newest file mtime>
# and, when list=1, every media file's absolute path NUL-terminated. Per-file
# kb is du -k's arithmetic (512-byte blocks rounded up to KiB); a hard-linked
# inode is counted once, as du counts it. "Newest" is over non-directories
# only (a directory's mtime moves when a file is added); an entry with no
# files reports its own mtime.
# shellcheck disable=SC2016 # perl code, not shell
WALK_PL='
  use strict; use File::Find;
  my ($p, $list, $maxkb, $summary, @exts) = @ARGV;
  my %ext = map { lc($_) => 1 } @exts;
  my ($mkb, $mn, $mt, $tkb, $tn, $newest) = (0, 0, 0, 0, 0, undef);
  my (%seen, @media);
  my $visit = sub {
    my ($f) = @_;
    my @s = lstat($f) or return;
    return if -d _;
    my $is_reg = -f _;
    my $kb = int(($s[12] + 1) / 2);
    my $count_kb = $seen{"$s[0]:$s[1]"}++ ? 0 : $kb;
    $newest = $s[9] if !defined $newest || $s[9] > $newest;
    (my $name = $f) =~ s{.*/}{}s;
    my $text = !$is_reg || $name eq $summary
      || ($name =~ /\.([^.]+)\z/s && $ext{lc $1} && $kb < $maxkb);
    if ($text) { $tkb += $count_kb; $tn++; return }
    $mkb += $count_kb; $mn++;
    $mt = $s[9] if $s[9] > $mt;
    push @media, $f;
  };
  my @top = lstat($p) or exit 3;
  if (-d _) { find({ no_chdir => 1, wanted => sub { $visit->($File::Find::name) } }, $p) }
  else { $visit->($p) }
  $newest = $top[9] unless defined $newest;
  print "$mkb $mn $mt $tkb $tn $newest\n";
  if ($list) { print "$_\0" for @media }
'

walk_entry() {  # <path> <list:0|1>
  perl -e "$WALK_PL" -- "$1" "$2" "$PRUNE_TEXT_MAX_KB" "$PRUNE_SUMMARY_NAME" "${PRUNE_TEXT_EXTS[@]}" 2>/dev/null
}

# --- repository and integration ref -----------------------------------------

TOP="$(git -C "$REPO_ARG" rev-parse --show-toplevel 2>/dev/null)" \
  || die "not inside a git repository: $REPO_ARG"
PRIMARY_RAW="$(git -C "$TOP" worktree list --porcelain 2>/dev/null | awk '/^worktree /{sub(/^worktree /, ""); print; exit}')"
[ -n "$PRIMARY_RAW" ] || die "cannot list worktrees of $TOP"
REPO="$(canon_path "$PRIMARY_RAW")"
MSTACK="$REPO/.mstack"
WT_ROOT="$REPO/.worktrees"

resolve_ref() {
  local cand branch
  if [ -n "$REF_ARG" ]; then
    git -C "$REPO" rev-parse --verify --quiet "$REF_ARG^{commit}" && return 0
    return 1
  fi
  # mstack-run never pushes, so the integration branch is the LOCAL branch
  # that origin/HEAD names, never origin/<branch> itself.
  branch="$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)" || branch=""
  branch="${branch#refs/remotes/origin/}"
  for cand in ${branch:+"refs/heads/$branch"} refs/heads/main refs/heads/master; do
    git -C "$REPO" rev-parse --verify --quiet "$cand^{commit}" && return 0
  done
  return 1
}

REF_SHA="$(resolve_ref)" || {
  if [ -n "$REF_ARG" ]; then
    echo "prune.sh: --ref $REF_ARG does not resolve to a commit in $REPO" >&2
  else
    echo "prune.sh: no integration ref resolves in $REPO (tried the local branch origin/HEAD names, main, master)" >&2
  fi
  exit "$EXIT_PRUNE_NO_REF"
}

NOW="$(date +%s)"
CUTOFF=$((NOW - 10#$DAYS * 86400))

# --- committed plans and completion tags (the ref, never the working tree) ---

P_ID=() P_STATUS=()

# shellcheck disable=SC2016 # perl code, not shell
PLAN_LIST_PL='
  my ($sha, $pdir) = @ARGV; local $/ = "\0";
  while (my $f = <STDIN>) {
    chomp $f; my $rel = substr($f, length($pdir) + 1);
    print "$sha:$f\n" if $rel =~ m{\A(?:archive/)?[^/\n]+\.md\z};
  }
'
# shellcheck disable=SC2016 # perl code, not shell
PLAN_FM_PL='
  binmode STDIN;
  while (defined(my $h = <STDIN>)) {
    next unless $h =~ /^\S+ blob (\d+)$/;
    my $n = $1; my $body = "";
    last unless read(STDIN, $body, $n) == $n;
    <STDIN>;
    my ($fm, $id, $st) = (0, "", "");
    for my $l (split /\n/, $body) {
      $l =~ s/\r\z//;
      if ($l =~ /^---\s*$/) { $fm++; last if $fm == 2; next }
      next unless $fm == 1;
      if ($l =~ /^id:\s*(.*)$/) { ($id = $1) =~ s/["\x27\s]//g }
      elsif ($l =~ /^status:\s*(.*)$/) { ($st = $1) =~ s/\s*#.*$//; $st =~ s/["\x27\s]//g }
    }
    next unless $id =~ /^\d+$/;
    $id =~ s/^0+(?=\d)//;
    print "$id\t$st\n";
  }
'

# load_plan_index: id and status of every plan file directly under the plans
# dir or its archive/ in the integration ref's tree. One git cat-file pass.
load_plan_index() {
  local pdir="" id st
  P_ID=() P_STATUS=()
  if git -C "$REPO" cat-file -e "$REF_SHA:docs/plans" 2>/dev/null; then
    pdir="docs/plans"
  elif git -C "$REPO" cat-file -e "$REF_SHA:plans" 2>/dev/null; then
    pdir="plans"
  else
    return 0
  fi
  while IFS=$'\t' read -r id st; do
    P_ID+=("$id")
    P_STATUS+=("$st")
  done < <(git -C "$REPO" ls-tree -r -z --name-only "$REF_SHA" -- "$pdir" 2>/dev/null \
             | perl -e "$PLAN_LIST_PL" -- "$REF_SHA" "$pdir" \
             | git -C "$REPO" cat-file --batch 2>/dev/null \
             | perl -e "$PLAN_FM_PL")
}

# plan_gate <normalized id>: sets REASON to plan-not-found (none or a
# duplicate id, fail closed) / plan-not-done, or "".
plan_gate() {
  local id="$1" i n=0 st=""
  for ((i = 0; i < ${#P_ID[@]}; i++)); do
    [ "${P_ID[$i]}" = "$id" ] || continue
    n=$((n + 1)); st="${P_STATUS[$i]}"
  done
  if [ "$n" != 1 ]; then REASON="plan-not-found"
  elif [ "$st" != "done" ]; then REASON="plan-not-done"
  else REASON=""
  fi
}

T_ID=() T_TIME=()

# load_tags: every mstack/plan-<id>-done tag (padded or not) whose peeled
# commit is in the integration ref, with its completion time: the tagger date,
# or the commit's committer date for a lightweight tag. When both forms of a
# plan's tag qualify, the older time wins.
load_tags() {
  local name tdate cdate pdate t id i found
  T_ID=() T_TIME=()
  while IFS='|' read -r name tdate cdate pdate; do
    [[ "$name" =~ ^mstack/plan-([0-9]+)-done$ ]] || continue
    id="$(normalize_id "${BASH_REMATCH[1]}")"
    t="${tdate:-${pdate:-$cdate}}"
    [[ "$t" =~ ^[0-9]+$ ]] || continue
    found=0
    for ((i = 0; i < ${#T_ID[@]}; i++)); do
      [ "${T_ID[$i]}" = "$id" ] || continue
      found=1
      [ "$t" -lt "${T_TIME[$i]}" ] && T_TIME[i]="$t"
    done
    [ "$found" = 1 ] || { T_ID+=("$id"); T_TIME+=("$t"); }
  done < <(git -C "$REPO" for-each-ref --merged="$REF_SHA" \
             --format='%(refname:strip=2)|%(taggerdate:unix)|%(committerdate:unix)|%(*committerdate:unix)' \
             refs/tags/mstack/ 2>/dev/null)
}

# tag_time <normalized id>: print the completion time, or fail (not integrated).
tag_time() {
  local i
  for ((i = 0; i < ${#T_ID[@]}; i++)); do
    [ "${T_ID[$i]}" = "$1" ] && { echo "${T_TIME[$i]}"; return 0; }
  done
  return 1
}

# compute_keep_set: the --keep-plans newest completions among every plan that
# passes rules (1) and (2), with or without run state. Ties: higher id first.
KEEP_SET=" "
compute_keep_set() {
  local i rows=""
  KEEP_SET=" "
  [ "$KEEP_PLANS" -gt 0 ] || return 0
  for ((i = 0; i < ${#T_ID[@]}; i++)); do
    plan_gate "${T_ID[$i]}"
    [ -z "$REASON" ] && rows+="${T_TIME[$i]}"$'\t'"${T_ID[$i]}"$'\n'
  done
  KEEP_SET=" $(printf '%s' "$rows" | sort -t $'\t' -k1,1nr -k2,2nr | head -n "$KEEP_PLANS" | cut -f2 | tr '\n' ' ')"
}

# parse_id <name>: print the normalized plan id, or fail. Strict on purpose:
# only plan-<digits>, <3 digits> then end or `-`, or recovery-<digits>-.
RE_PLAN='^plan-([0-9]+)'
RE_THREE='^([0-9]{3})(-|$)'
RE_RECOVERY='^recovery-([0-9]+)-'
parse_id() {
  local n="$1"
  if [[ "$n" =~ $RE_PLAN ]] || [[ "$n" =~ $RE_THREE ]] || [[ "$n" =~ $RE_RECOVERY ]]; then
    normalize_id "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# --- liveness (fail closed) ---------------------------------------------------

LIVE_OK=1
LIVE_PATHS=""  # lines: <source worktree, or "-" for a global source>\t<physical path>

# shellcheck disable=SC2016 # perl code, not shell
CANON_PL='
  use Cwd qw(abs_path);
  while (my $l = <STDIN>) {
    chomp $l; my ($src, $p) = split /\t/, $l, 2;
    next unless defined $p && length $p;
    my $r = (-e $p) ? abs_path($p) : undef;
    print "$src\t", (defined $r ? $r : $p), "\n";
  }
'
# SKILL_PL: for each <source>\t<root> line, the physical path of the root
# itself, of every symlink directly under it, and of the path named by
# <root>/mstack-run/.mstack-source-root (copy-mode installs).
# shellcheck disable=SC2016 # perl code, not shell
SKILL_PL='
  use Cwd qw(abs_path);
  while (my $l = <STDIN>) {
    chomp $l; my ($src, $root) = split /\t/, $l, 2;
    next unless defined $root && length $root && (-e $root || -l $root);
    my @t = ($root);
    if (-d $root && opendir(my $dh, $root)) {
      for my $c (readdir $dh) { next if $c eq "." || $c eq ".."; push @t, "$root/$c" if -l "$root/$c" }
      closedir $dh;
    }
    my $sr = "$root/mstack-run/.mstack-source-root";
    if (-f $sr && open(my $fh, "<", $sr)) { my $s = <$fh>; if (defined $s) { chomp $s; push @t, $s if length $s } }
    for my $t (@t) { my $r = abs_path($t); print "$src\t$r\n" if defined $r }
  }
'

gather_liveness() {
  LIVE_OK=1
  LIVE_PATHS=""
  local out rc sockdir s err line raw roots="" d n

  # Every process's working directory. lsof exits 1 for "nothing found" but
  # also after permission errors with partial output, so exit 1 counts as
  # clean only with an empty stderr; anything else is unknown.
  if command -v lsof >/dev/null 2>&1 \
     && { [ -n "$PRUNE_TMP" ] || PRUNE_TMP="$(mktemp "${TMPDIR:-/tmp}/mstack-prune-XXXXXX")"; }; then
    out="$(lsof -d cwd -Fn 2>"$PRUNE_TMP")"
    rc=$?
    if [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && [ ! -s "$PRUNE_TMP" ]; }; then
      while IFS= read -r line; do
        case "$line" in n?*) raw+="-"$'\t'"${line#n}"$'\n' ;; esac
      done <<< "$out"
    else
      LIVE_OK=0
    fi
  else
    LIVE_OK=0
  fi

  # Every tmux server in the socket directory (cctrl runs a second server, so
  # the default one alone is not enough). Only a socket proven stale (no
  # server, connection refused, or gone) is skipped; any other failure is
  # unknown.
  sockdir="${TMUX_TMPDIR:-/tmp}/tmux-$(id -u)"
  if [ -d "$sockdir" ]; then
    for s in "$sockdir"/* "$sockdir"/.[!.]*; do
      { [ -e "$s" ] || [ -L "$s" ]; } || continue
      [ -d "$s" ] && continue
      if ! command -v tmux >/dev/null 2>&1; then
        LIVE_OK=0
        break
      fi
      if ! err="$(tmux -S "$s" info 2>&1 >/dev/null)"; then
        case "$err" in
          *"no server running"*|*"Connection refused"*|*"No such file or directory"*) continue ;;
          *) LIVE_OK=0; continue ;;
        esac
      fi
      if out="$(tmux -S "$s" list-panes -a -F '#{pane_current_path}' 2>/dev/null)"; then
        while IFS= read -r line; do [ -n "$line" ] && raw+="-"$'\t'"$line"$'\n'; done <<< "$out"
      else
        LIVE_OK=0
      fi
    done
  fi
  [ "$LIVE_OK" = 1 ] || return 0
  LIVE_PATHS="$(printf '%s' "$raw" | perl -e "$CANON_PL")"$'\n'

  # Installed skills that resolve into a worktree keep it in use: the
  # recorded mstack.skillDir values, every skill dir setup recognises,
  # $MSTACK_SKILL_DIR, and the repo-local roots the shipped hook loads from in
  # every registered checkout (tagged with that checkout, so a candidate's
  # own roots never count against it).
  while IFS= read -r line; do
    [ -n "$line" ] && roots+="-"$'\t'"$line"$'\n'
  done < <(git -C "$REPO" config --get-all mstack.skillDir 2>/dev/null)
  for d in "$HOME/.config/skillshare/skills" "$HOME/.agents/skills" \
           "$HOME/.codex/skills" "$HOME/.claude/skills" "$HOME/.copilot/skills" \
           "$HOME/.cursor/skills" "$HOME/.gemini/skills" ${MSTACK_SKILL_DIR:+"$MSTACK_SKILL_DIR"}; do
    roots+="-"$'\t'"$d"$'\n'
  done
  while IFS= read -r line; do
    case "$line" in
      "worktree "*)
        line="$(canon_path "${line#worktree }")"
        for n in "${SKILL_ROOT_NAMES[@]}"; do roots+="$line"$'\t'"$line/$n"$'\n'; done
        ;;
    esac
  done < <(git -C "$REPO" worktree list --porcelain 2>/dev/null)
  LIVE_PATHS+="$(printf '%s' "$roots" | perl -e "$SKILL_PL")"$'\n'
  return 0
}

# in_use <physical worktree path>
in_use() {
  local wp="$1" src path
  while IFS=$'\t' read -r src path; do
    [ -n "$path" ] || continue
    [ "$src" = "$wp" ] && continue
    [ "$path" = "$wp" ] && return 0
    case "$path" in "$wp"/*) return 0 ;; esac
  done <<< "$LIVE_PATHS"
  return 1
}

# --- entries -----------------------------------------------------------------

E_CLASS=() E_PATH=() E_LOC=() E_ID=() E_BYTES=() E_MEDIA=() E_MCOUNT=()
E_TEXT=() E_TCOUNT=() E_NEWEST=() E_FP=() E_ACTION=() E_REASON=()
REASON=""
TOTAL=0 PROJECTED=0 BUDGET_STATE=off

add_entry() {  # class path loc
  local n="${#E_PATH[@]}" id=""
  E_CLASS[n]="$1"
  E_PATH[n]="$2"
  E_LOC[n]="$3"
  if [ "$1" = run-state ]; then
    id="$(parse_id "$(basename -- "$2")")" || id=""
  fi
  E_ID[n]="$id"
  E_BYTES[n]=0 E_MEDIA[n]=0 E_MCOUNT[n]=0 E_TEXT[n]=0 E_TCOUNT[n]=0 E_NEWEST[n]=0
  E_FP[n]="" E_ACTION[n]=keep E_REASON[n]=""
}

# measure_entry <index> <list:0|1>: refresh the media/text figures from one
# walk; with list=1 also fill MEDIA_FILES. Fails when the entry is gone.
MEDIA_FILES=()
measure_entry() {
  local i="$1" summary f
  local mkb mn mt tkb tn newest
  MEDIA_FILES=()
  {
    IFS= read -r summary || return 1
    read -r mkb mn mt tkb tn newest <<< "$summary"
    while IFS= read -r -d '' f; do MEDIA_FILES+=("$f"); done
  } < <(walk_entry "${E_PATH[$i]}" "$2")
  [[ "$mkb$mn$mt$tkb$tn$newest" =~ ^[0-9]+$ ]] || return 1
  E_MEDIA[i]=$((mkb * 1024)) E_MCOUNT[i]="$mn"
  E_TEXT[i]=$((tkb * 1024)) E_TCOUNT[i]="$tn" E_NEWEST[i]="$newest"
  E_FP[i]="${E_MEDIA[$i]}:$mn:$mt"
}

# is_regenerable <porcelain path>
# Never regenerable: an ignored path inside any .mstack/ segment (run
# evidence), and a directory entry. With --untracked-files=all Git lists the
# files of an ignored directory one by one, so a `dir/` entry is a directory
# Git did not descend into: a nested repository, whose commits would be lost.
is_regenerable() {
  local path="$1" dirpart last seg pat
  local -a segs=()
  case "/$path" in */.mstack/*|*/.mstack) return 1 ;; esac
  case "$path" in */) return 1 ;; esac
  case "$path" in
    */*) dirpart="${path%/*}"; last="${path##*/}" ;;
    *) dirpart=""; last="$path" ;;
  esac
  [ -n "$dirpart" ] && IFS=/ read -r -a segs <<< "$dirpart"
  for seg in ${segs[@]+"${segs[@]}"}; do
    for pat in "${REGENERABLE[@]}"; do
      case "$pat" in
        */)
          # shellcheck disable=SC2254 # the list entries are globs on purpose
          case "$seg" in ${pat%/}) return 0 ;; esac ;;
      esac
    done
  done
  for pat in "${REGENERABLE[@]}"; do
    case "$pat" in */) ;; *) [ -n "$last" ] && [ "$last" = "$pat" ] && return 0 ;; esac
  done
  return 1
}

# wt_locked <path as listed>: the primary checkout records the worktree locked.
wt_locked() {
  git -C "$REPO" worktree list --porcelain 2>/dev/null | awk -v want="$1" '
    /^worktree / { cur = substr($0, 10); next }
    (/^locked$/ || /^locked /) && cur == want { found = 1 }
    END { exit found ? 0 : 1 }'
}

# wt_newest <worktree>: when the worktree was last created or changed, as the
# newest mtime of the worktree directory itself and of HEAD, index and
# logs/HEAD in its private git dir (.git/worktrees/<name>/). Creation, a
# checkout, a commit, a reset or an index refresh all move one of these, so an
# agent working in the worktree only by absolute path (no cwd, no tmux pane
# there) still makes it recent. File contents are not walked: a tracked edit
# is already `dirty`, and walking node_modules would be slow. Fails (kept as
# recency-unknown, fail closed) when nothing can be read.
wt_newest() {
  local gd
  gd="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 1
  perl -e 'my $n; for (@ARGV) { my @s = stat($_) or next; $n = $s[9] if !defined $n || $s[9] > $n } defined $n or exit 1; print "$n\n"' \
    -- "$1" "$gd/HEAD" "$gd/index" "$gd/logs/HEAD"
}

# worktree_reason <index>: sets REASON (first failing rule, or eligible) and
# the HEAD fingerprint.
worktree_reason() {
  local i="$1" p="${E_PATH[$1]}" raw="${E_LOC[$1]}" head out rec ignored t
  E_FP[i]=""
  if [ "$LIVE_OK" != 1 ]; then REASON="liveness-unknown"; return; fi
  if wt_locked "$raw"; then REASON="locked"; return; fi
  if [ ! -d "$p" ]; then REASON="missing"; return; fi
  if ! head="$(git -C "$p" rev-parse --verify --quiet HEAD 2>/dev/null)" \
     || ! git -C "$REPO" merge-base --is-ancestor "$head" "$REF_SHA" 2>/dev/null; then
    REASON="not-integrated"; return
  fi
  E_FP[i]="$head"
  if ! out="$(git -C "$p" --no-optional-locks status --porcelain --untracked-files=all 2>/dev/null)" \
     || [ -n "$out" ]; then
    REASON="dirty"; return
  fi
  # status hides edits to assume-unchanged (lowercase tag) and skip-worktree
  # (S) files, and `worktree remove` would discard them: treat any as dirty.
  if ! out="$(git -C "$p" ls-files -v 2>/dev/null)" \
     || grep -qE '^([a-z]|S) ' <<< "$out"; then
    REASON="dirty"; return
  fi
  REASON=""
  while IFS= read -r -d '' rec; do
    case "$rec" in
      STATUS-FAILED) REASON="dirty"; break ;;
      '!! '*)
        ignored="${rec#!! }"
        if ! is_regenerable "$ignored"; then
          case "$ignored" in */?*) ignored="${ignored%%/*}/" ;; esac
          REASON="ignored-content:$ignored"
          break
        fi
        ;;
    esac
  done < <(git -C "$p" --no-optional-locks status --porcelain -z --ignored --untracked-files=all 2>/dev/null \
             || printf 'STATUS-FAILED\0')
  [ -z "$REASON" ] || return
  if in_use "$p" || { [ "$raw" != "$p" ] && in_use "$raw"; }; then
    REASON="in-use"; return
  fi
  if ! t="$(wt_newest "$p")"; then REASON="recency-unknown"; return; fi
  if [ "$t" -ge "$CUTOFF" ]; then REASON="recent"; return; fi
  REASON="eligible"
}

# runstate_reason <index> [skip-recent]: sets REASON from rules (1)-(5). The
# entry is measured (one walk) only once rules (1)-(3) pass.
runstate_reason() {
  local i="$1" id="${E_ID[$1]}"
  if [ -z "$id" ]; then REASON="no-plan-id"; return; fi
  plan_gate "$id"
  [ -z "$REASON" ] || return
  if ! tag_time "$id" >/dev/null; then REASON="not-integrated"; return; fi
  case "$KEEP_SET" in *" $id "*) REASON="keep-plans"; return ;; esac
  if ! measure_entry "$i" "${3:-0}"; then REASON="missing"; return; fi
  if [ "${E_MCOUNT[$i]}" -eq 0 ]; then REASON="text-only"; return; fi
  if [ "${2:-}" != skip-recent ] && [ "${E_NEWEST[$i]}" -ge "$CUTOFF" ]; then REASON="recent"; return; fi
  REASON="eligible"
}

# budget_walk: when .mstack/ is over budget after every eligible entry, flip
# entries whose ONLY failed rule is (5) `recent` to `prune over-budget`, whole
# plans at a time, oldest completion first, until under budget.
budget_walk() {
  local i id t rows="" ids
  TOTAL=0
  if [ -d "$MSTACK" ] && [ ! -L "$MSTACK" ]; then TOTAL="$(size_bytes "$MSTACK")"; fi
  PROJECTED="$TOTAL"
  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    [ "${E_CLASS[$i]}" = run-state ] && [ "${E_ACTION[$i]}" = prune ] && PROJECTED=$((PROJECTED - E_MEDIA[i]))
  done
  if [ "$BUDGET_BYTES" -eq 0 ]; then BUDGET_STATE=off; return 0; fi
  if [ "$PROJECTED" -gt "$BUDGET_BYTES" ]; then
    for ((i = 0; i < ${#E_PATH[@]}; i++)); do
      [ "${E_CLASS[$i]}" = run-state ] && [ "${E_REASON[$i]}" = recent ] || continue
      t="$(tag_time "${E_ID[$i]}")" || continue
      rows+="$t"$'\t'"${E_ID[$i]}"$'\n'
    done
    ids="$(printf '%s' "$rows" | sort -t $'\t' -k1,1n -k2,2n -u | cut -f2)"
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      [ "$PROJECTED" -gt "$BUDGET_BYTES" ] || break
      for ((i = 0; i < ${#E_PATH[@]}; i++)); do
        [ "${E_CLASS[$i]}" = run-state ] && [ "${E_REASON[$i]}" = recent ] && [ "${E_ID[$i]}" = "$id" ] || continue
        E_ACTION[i]=prune E_REASON[i]=over-budget
        PROJECTED=$((PROJECTED - E_MEDIA[i]))
      done
    done <<< "$ids"
  fi
  if [ "$PROJECTED" -gt "$BUDGET_BYTES" ]; then BUDGET_STATE=over; else BUDGET_STATE=under; fi
}

# prune_scan: build every entry and its verdict. Report and --apply both call
# this, so the two modes cannot disagree about what is proposed.
prune_scan() {
  local loc p raw i
  if [ -d "$MSTACK" ] && [ ! -L "$MSTACK" ]; then
    for loc in "${RUN_STATE_DIRS[@]}"; do
      [ -d "$MSTACK/$loc" ] && [ ! -L "$MSTACK/$loc" ] || continue
      for p in "$MSTACK/$loc"/* "$MSTACK/$loc"/.[!.]*; do
        { [ -e "$p" ] || [ -L "$p" ]; } || continue
        add_entry run-state "$p" "$loc"
      done
    done
    for p in "$MSTACK"/recovery-* "$MSTACK"/execution-*; do
      [ -d "$p" ] && [ ! -L "$p" ] || continue
      add_entry run-state "$p" top
    done
  fi

  # Worktrees: registered by the primary checkout AND under .worktrees/.
  # E_LOC holds the path exactly as git lists it (for the lock lookup).
  while IFS= read -r raw; do
    case "$raw" in
      "worktree "*)
        raw="${raw#worktree }"
        p="$(canon_path "$raw")"
        case "$p" in "$WT_ROOT"/*) add_entry worktree "$p" "$raw" ;; esac
        ;;
    esac
  done < <(git -C "$REPO" worktree list --porcelain 2>/dev/null)

  load_plan_index
  load_tags
  compute_keep_set

  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    if [ "${E_CLASS[$i]}" = worktree ]; then gather_liveness; break; fi
  done

  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    E_BYTES[i]="$(size_bytes "${E_PATH[$i]}")"
    if [ "${E_CLASS[$i]}" = run-state ]; then runstate_reason "$i"; else worktree_reason "$i"; fi
    E_REASON[i]="$REASON"
    if [ "$REASON" = eligible ]; then E_ACTION[i]=prune; else E_ACTION[i]=keep; fi
  done
  budget_walk
}

# prune_check_entry <index>: re-evaluate one `prune` entry from fresh disk and
# git state just before acting; sets REASON and MEDIA_FILES. An over-budget
# entry re-tests rules (1)-(4) only: the budget selection is global and was
# made by this run's own prune_scan. --keep-plans stays as computed once.
prune_check_entry() {
  local i="$1" sha
  if ! { [ -e "${E_PATH[$i]}" ] || [ -L "${E_PATH[$i]}" ]; }; then
    REASON="missing"; return
  fi
  NOW="$(date +%s)"
  CUTOFF=$((NOW - 10#$DAYS * 86400))
  if [ "${E_CLASS[$i]}" = worktree ]; then
    gather_liveness
    worktree_reason "$i"
    return
  fi
  sha="$(resolve_ref)" || { REASON="not-integrated"; return; }
  if [ "$sha" != "$REF_SHA" ]; then REF_SHA="$sha"; load_plan_index; fi
  load_tags
  if [ "${E_REASON[$i]}" = over-budget ]; then
    runstate_reason "$i" skip-recent 1
    [ "$REASON" = eligible ] && REASON="over-budget"
  else
    runstate_reason "$i" "" 1
  fi
}

# --- output ------------------------------------------------------------------

json_str() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  printf '"%s"' "$s"
}

is_large() {
  [ "$LARGE_MB" -gt 0 ] && [ "$1" -gt $((10#$LARGE_MB * 1048576)) ]
}

# line_bytes <index>: what --apply would free (media only on a run-state
# prune line), else the whole entry.
line_bytes() {
  if [ "${E_CLASS[$1]}" = run-state ] && [ "${E_ACTION[$1]}" = prune ]; then
    echo "${E_MEDIA[$1]}"
  else
    echo "${E_BYTES[$1]}"
  fi
}

trash_dir() { printf '%s\n' "${MSTACK_TRASH_DIR:-$HOME/.Trash}"; }

note_trash_volume() {
  local trash rdev tdev
  trash="$(trash_dir)"
  [ -d "$trash" ] || return 0
  rdev="$(device_of "$REPO")"
  tdev="$(device_of "$trash")"
  if [ -n "$rdev" ] && [ -n "$tdev" ] && [ "$rdev" != "$tdev" ]; then
    echo "note: trash directory $trash is on a different volume from $REPO; moving there copies the data" >&2
  fi
}

print_report() {
  local i large cls act n b tb tn tbytes
  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    large=false
    is_large "${E_BYTES[$i]}" && large=true
    b="$(line_bytes "$i")"
    if [ "$JSON" = 1 ]; then
      tbytes=0
      [ "${E_CLASS[$i]}" = run-state ] && [ "${E_ACTION[$i]}" = prune ] && tbytes="${E_TEXT[$i]}"
      printf '{"repo":%s,"class":%s,"path":%s,"bytes":%s,"action":%s,"reason":%s,"large":%s,"text_bytes":%s}\n' \
        "$(json_str "$REPO")" "$(json_str "${E_CLASS[$i]}")" "$(json_str "${E_PATH[$i]}")" \
        "$b" "$(json_str "${E_ACTION[$i]}")" "$(json_str "${E_REASON[$i]}")" "$large" "$tbytes"
      continue
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "${E_ACTION[$i]}" "${E_CLASS[$i]}" "$b" "${E_PATH[$i]}" "${E_REASON[$i]}"
    [ "$large" = true ] && printf 'large\t%s\t%s\t%s\tover-%sMB\n' "${E_CLASS[$i]}" "${E_BYTES[$i]}" "${E_PATH[$i]}" "$LARGE_MB"
  done
  [ "$JSON" = 1 ] && return 0
  for act in prune keep; do
    for cls in run-state worktree; do
      n=0 b=0
      for ((i = 0; i < ${#E_PATH[@]}; i++)); do
        [ "${E_ACTION[$i]}" = "$act" ] && [ "${E_CLASS[$i]}" = "$cls" ] || continue
        n=$((n + 1)); b=$((b + $(line_bytes "$i")))
      done
      printf 'total\t%s\t%s\t%s\t%s\n' "$act" "$cls" "$n" "$b"
    done
  done
  tn=0 tb=0
  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    [ "${E_CLASS[$i]}" = run-state ] && [ "${E_ACTION[$i]}" = prune ] || continue
    tn=$((tn + E_TCOUNT[i])); tb=$((tb + E_TEXT[i]))
  done
  printf 'text\tkept\t%s\t%s\n' "$tn" "$tb"
  printf 'budget\t%s\t%s\t%s\t%s\n' "$BUDGET_BYTES" "$TOTAL" "$PROJECTED" "$BUDGET_STATE"
}

write_approval() {
  local i
  : > "$APPROVAL_OUT" || die "cannot write $APPROVAL_OUT"
  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    [ "${E_ACTION[$i]}" = prune ] || continue
    printf '%s\t%s\n' "${E_PATH[$i]}" "${E_FP[$i]}" >> "$APPROVAL_OUT"
  done
}

# --- apply -------------------------------------------------------------------

act_line() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }

# contained <file>: the file is still a regular file whose physical
# parent is exactly its lexical parent under .mstack/ (no symlink anywhere in
# the chain, so a swapped parent is never followed out of .mstack/).
contained() {
  local f="$1" parent phys
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  parent="$(dirname -- "$f")"
  case "$parent/" in "$MSTACK"/*) ;; *) return 1 ;; esac
  phys="$(cd -P -- "$parent" 2>/dev/null && pwd -P)" || return 1
  [ "$phys" = "$parent" ]
}

# trash_media <index> <trash>: move the entry's MEDIA_FILES under a unique
# <repo-name>-<entry>-<timestamp> folder, keeping each path relative to the
# entry. Text, symlinks and directories stay. Returns 1 on an mv failure, 2 on
# a containment failure.
TRASH_DEST=""
trash_media() {
  local i="$1" trash="$2" p="${E_PATH[$1]}" rel base dest n f frel moved=0
  for f in ${MEDIA_FILES[@]+"${MEDIA_FILES[@]}"}; do
    contained "$f" || return 2
  done
  rel="${p#"$MSTACK"/}"
  base="$trash/$(basename -- "$REPO")-${rel//\//-}-$(date +%Y%m%d%H%M%S)"
  dest="$base" n=1
  while [ -e "$dest" ] || [ -L "$dest" ]; do dest="$base-$n"; n=$((n + 1)); done
  TRASH_DEST="$dest"
  for f in ${MEDIA_FILES[@]+"${MEDIA_FILES[@]}"}; do
    if [ "$f" = "$p" ]; then frel="$(basename -- "$p")"; else frel="${f#"$p"/}"; fi
    contained "$f" || { [ "$moved" = 0 ] || act_line trashed run-state "$p" "$dest"; return 2; }
    mkdir -p -- "$(dirname -- "$dest/$frel")" && mv -- "$f" "$dest/$frel" || return 1
    moved=1
  done
  return 0
}

apply_all() {
  local rc=0 i j p cls approved_fp expect_fp found trash line r
  local -a A_PATH=() A_FP=()
  if [ -n "$PATHS_FROM" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      A_PATH+=("${line%%$'\t'*}")
      if [ "${line#*$'\t'}" != "$line" ]; then A_FP+=("${line#*$'\t'}"); else A_FP+=(""); fi
    done < "$PATHS_FROM"
  fi
  trash="$(trash_dir)"

  for ((i = 0; i < ${#E_PATH[@]}; i++)); do
    [ "${E_ACTION[$i]}" = prune ] || continue
    p="${E_PATH[$i]}" cls="${E_CLASS[$i]}" expect_fp="${E_FP[$i]}"
    if [ -n "$PATHS_FROM" ]; then
      found=0
      for ((j = 0; j < ${#A_PATH[@]}; j++)); do
        [ "${A_PATH[$j]}" = "$p" ] && { found=1; approved_fp="${A_FP[$j]}"; break; }
      done
      if [ "$found" = 0 ]; then act_line skip "$cls" "$p" not-approved; continue; fi
      expect_fp="$approved_fp"
    fi
    if [ -n "${PRUNE_TEST_BEFORE_ACT:-}" ]; then
      bash -c "$PRUNE_TEST_BEFORE_ACT" prune-test-hook "$p" || true
    fi
    prune_check_entry "$i"
    if [ "$REASON" != "${E_REASON[$i]}" ] || [ "${E_FP[$i]}" != "$expect_fp" ]; then
      act_line skip "$cls" "$p" changed-since-report; continue
    fi

    if [ "$cls" = run-state ]; then
      if [ ! -d "$trash" ]; then act_line skip "$cls" "$p" no-trash; continue; fi
      trash_media "$i" "$trash"
      r=$?
      case "$r" in
        0) act_line trashed "$cls" "$p" "$TRASH_DEST" ;;
        2) act_line skip "$cls" "$p" changed-since-report ;;
        *) act_line failed "$cls" "$p" "mv-failed:$TRASH_DEST"; rc="$EXIT_PRUNE_APPLY_PARTIAL" ;;
      esac
    else
      if git -C "$REPO" worktree remove "$p"; then act_line removed "$cls" "$p" -
      else act_line failed "$cls" "$p" worktree-remove-failed; rc="$EXIT_PRUNE_APPLY_PARTIAL"; fi
    fi
  done

  # Approved paths the fresh scan no longer proposes.
  for ((j = 0; j < ${#A_PATH[@]}; j++)); do
    found=0
    for ((i = 0; i < ${#E_PATH[@]}; i++)); do
      [ "${E_PATH[$i]}" = "${A_PATH[$j]}" ] && [ "${E_ACTION[$i]}" = prune ] && { found=1; break; }
    done
    if [ "$found" = 0 ]; then
      cls=run-state
      case "${A_PATH[$j]}" in "$WT_ROOT"/*) cls=worktree ;; esac
      act_line skip "$cls" "${A_PATH[$j]}" changed-since-report
    fi
  done
  return "$rc"
}

# --- main --------------------------------------------------------------------

prune_scan
note_trash_volume
if [ "$APPLY" = 1 ]; then
  apply_all
  exit $?
fi
print_report
[ -z "$APPROVAL_OUT" ] || write_approval
exit 0
