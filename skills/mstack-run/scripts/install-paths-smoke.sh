#!/usr/bin/env bash
set -euo pipefail

SOURCE_ROOT="$(cd "$(dirname "$0")/../../.." && pwd -P)"
FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/mstack-install-paths-XXXXXX")"
# Unlink the filesystem link without recursion before deleting fixture copies.
trap 'if [ -L "$FIXTURE/linked/mstack-run" ]; then rm -f "$FIXTURE/linked/mstack-run" || exit $?; fi; rm -rf "$FIXTURE"' EXIT
export HOME="$FIXTURE/home"
mkdir -p "$HOME"
unset MSTACK_SKILL_DIR

for skill_file in "$SOURCE_ROOT"/skills/mstack-*/SKILL.md; do
  awk '
    /^```bash$/ { active=1; next }
    active && /^```$/ { exit }
    active && /^MSTACK_SKILL_FILE=/ { print "MSTACK_SKILL_FILE=\"$1\""; next }
    active { print }
  ' "$skill_file" > "$FIXTURE/bootstrap.sh"
  MSTACK_UPDATE_CHECK=false bash -eu "$FIXTURE/bootstrap.sh" "$skill_file"
done

for scope in .github .agents .claude .copilot .cursor .gemini; do
  base="$FIXTURE/$scope/skills"
  mkdir -p "$base"
  cp -R "$SOURCE_ROOT/skills/mstack-run" "$base/"
  cp -R "$SOURCE_ROOT/skills/mstack-shared" "$base/"
  bash -eu -c '
    source "$1/mstack-run/scripts/install-paths.sh"
    base="$1"
    FIXTURE="$2"
    [ "$(skill_dir mstack-run)" = "$(cd "$base/mstack-run" && pwd -P)" ]
    [ -r "$(skill_dir mstack-shared)/cognitive-frames.md" ]
    if mstack_checkout; then exit 1; fi
    mstack_update_check 2> "$FIXTURE/update.err"
    grep -q "source checkout not found" "$FIXTURE/update.err"
  ' _ "$base" "$FIXTURE"
done

mkdir -p "$FIXTURE/linked"
# Git Bash may implement ln -s as a copy. A junction is a real directory link
# without the Windows privilege required by a native symbolic link.
case "$(uname -s)" in
  MINGW*|MSYS*)
    MSYS2_ARG_CONV_EXCL='*' cmd.exe /c mklink /J \
      "$(cygpath -w "$FIXTURE/linked/mstack-run")" \
      "$(cygpath -w "$SOURCE_ROOT/skills/mstack-run")" > /dev/null || {
        printf '[install-paths] creating Windows directory link failed\n' >&2
        exit 1
      } ;;
  *) ln -s "$SOURCE_ROOT/skills/mstack-run" "$FIXTURE/linked/mstack-run" ;;
esac
[ -L "$FIXTURE/linked/mstack-run" ] || {
  printf '[install-paths] linked layout is not a filesystem link: %s\n' "$FIXTURE/linked/mstack-run" >&2
  exit 1
}
bash -eu -c '
  FIXTURE="$1"
  SOURCE_ROOT="$2"
  source "$1/linked/mstack-run/scripts/install-paths.sh"
  checkout="$(mstack_checkout)" || {
    printf "[install-paths] linked layout cannot resolve source checkout: %s\n" "$FIXTURE/linked/mstack-run" >&2
    exit 1
  }
  [ "$checkout" = "$SOURCE_ROOT" ] || {
    printf "[install-paths] linked checkout mismatch: expected %s, got %s\n" "$SOURCE_ROOT" "$checkout" >&2
    exit 1
  }
  [ -r "$(skill_dir mstack-shared)/cognitive-frames.md" ]
  MSTACK_SKILL_DIR="$FIXTURE/.github/skills"
  [ "$(skill_dir mstack-run)" = "$(cd "$MSTACK_SKILL_DIR/mstack-run" && pwd -P)" ]
  MSTACK_SKILL_DIR="$FIXTURE/missing"
  if skill_dir mstack-run 2>/dev/null; then exit 1; fi
' _ "$FIXTURE" "$SOURCE_ROOT"

# Every SKILL.md bootstrap, run the way an agent's shell tool runs it (`<shell>
# -c "<snippet>"`) from an unrelated cwd, through a symlinked personal skills
# dir (~/.claude/skills/<x> -> checkout). Under zsh BASH_SOURCE is empty, and
# install-paths.sh once resolved its base from the cwd instead. The checkout is
# a fixture with a stub update checker, so nothing touches the network or the
# real repo state.
zcheckout="$FIXTURE/zcheckout"
mkdir -p "$zcheckout/bin" "$FIXTURE/zhome/.claude/skills" "$FIXTURE/elsewhere"
cp -R "$SOURCE_ROOT/skills" "$zcheckout/"
cat > "$zcheckout/bin/mstack-update-check" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$MSTACK_DIR" >> "$MSTACK_STUB_LOG"
STUB
for skill_path in "$zcheckout"/skills/mstack-*; do
  ln -s "$skill_path" "$FIXTURE/zhome/.claude/skills/$(basename "$skill_path")"
done
zreal_run="$(cd "$zcheckout/skills/mstack-run" && pwd -P)"
zreal_checkout="$(cd "$zcheckout" && pwd -P)"
for shell_name in bash zsh; do
  if ! command -v "$shell_name" >/dev/null 2>&1; then
    echo "[install-paths] SKIP: $shell_name not installed; $shell_name bootstrap cases not run"
    continue
  fi
  for skill_file in "$FIXTURE"/zhome/.claude/skills/mstack-*/SKILL.md; do
    snippet="$(awk '
      /^```bash$/ { active=1; next }
      active && /^```$/ { exit }
      active && /^MSTACK_SKILL_FILE=/ { print "MSTACK_SKILL_FILE=\"$1\""; next }
      active { print }
    ' "$skill_file")"
    stub_log="$FIXTURE/stub-$shell_name.log"
    : > "$stub_log"
    # shellcheck disable=SC2016  # $SKILL_DIR expands in the child shell
    out="$(cd "$FIXTURE/elsewhere" && HOME="$FIXTURE/zhome" MSTACK_STUB_LOG="$stub_log" \
      "$shell_name" -c "$snippet"'
printf "SKILL_DIR=%s\n" "$SKILL_DIR"' _ "$skill_file" 2>&1)" || {
      printf '[install-paths] FAIL: %s bootstrap of %s:\n%s\n' "$shell_name" "$skill_file" "$out" >&2
      exit 1
    }
    [ "$out" = "SKILL_DIR=$zreal_run" ] || {
      printf '[install-paths] FAIL: %s bootstrap of %s printed:\n%s\n' "$shell_name" "$skill_file" "$out" >&2
      exit 1
    }
    [ "$(cat "$stub_log")" = "$zreal_checkout" ] || {
      printf '[install-paths] FAIL: %s mstack_update_check did not reach the checkout for %s\n' "$shell_name" "$skill_file" >&2
      exit 1
    }
  done
done

# A shell that exposes no source path must fail loudly, never resolve from the
# cwd, while an explicit MSTACK_SKILL_DIR still works.
if command -v dash >/dev/null 2>&1; then
  dash_err="$(cd "$FIXTURE/elsewhere" && HOME="$FIXTURE/zhome" dash -c '
    . "$1"
    if skill_dir mstack-run; then exit 1; fi
    [ "$(MSTACK_SKILL_DIR="$2" skill_dir mstack-run)" = "$3" ]
  ' _ "$zcheckout/skills/mstack-run/scripts/install-paths.sh" "$zcheckout/skills" "$zreal_run" 2>&1)" || {
    printf '[install-paths] FAIL: dash fallback:\n%s\n' "$dash_err" >&2
    exit 1
  }
  case "$dash_err" in
    *"cannot determine its own location"*"location unknown"*) ;;
    *) printf '[install-paths] FAIL: dash fallback was not loud:\n%s\n' "$dash_err" >&2; exit 1 ;;
  esac
else
  echo "[install-paths] SKIP: dash not installed; unknown-shell fallback case not run"
fi

for host in codex copilot-vscode copilot-visual-studio; do
  project="$FIXTURE/project $host"
  mkdir -p "$project"
  bash "$SOURCE_ROOT/bin/mstack-install-agents" --host "$host" --project "$project" > /dev/null
  bash "$SOURCE_ROOT/bin/mstack-install-agents" --host "$host" --project "$project" > /dev/null
  case "$host" in
    codex) target="$project/.codex/agents/mstack-worker.toml" ;;
    *) target="$project/.github/agents/mstack-worker.agent.md" ;;
  esac
  printf '\ncustom change\n' >> "$target"
  if bash "$SOURCE_ROOT/bin/mstack-install-agents" --host "$host" --project "$project" > /dev/null 2>&1; then exit 1; fi
  grep -q 'custom change' "$target"
done

for scope in .github .agents .claude .copilot .cursor .gemini; do
  project="$FIXTURE/hook $scope"
  mkdir -p "$project"
  git -C "$project" init -q
  base="$FIXTURE/$scope/skills"
  (
    cd "$project"
    bash "$base/mstack-run/scripts/init.sh" bootstrap >/dev/null
    configured="$(git config --get mstack.skillDir)"
    # Native Git converts /tmp config arguments to drive paths; compare identity.
    [ "$(cd "$configured" && pwd -P)" = "$(cd "$base" && pwd -P)" ] || {
      printf '[install-paths] hook skill directory mismatch for %s: expected %s, got %s\n' "$scope" "$base" "$configured" >&2
      exit 1
    }
    printf '#!/usr/bin/env bash\nexit 43\n' > "$base/mstack-run/scripts/review-gate.sh"
    for hook in pre-commit pre-push; do
      result=0
      bash ".githooks/$hook" origin example </dev/null >"$FIXTURE/hook.log" 2>&1 || result=$?
      [ "$result" -eq 43 ]
    done
  )
done
echo '[install-paths] copy, symlink, bash+zsh bootstraps, unknown-shell fallback, explicit target, missing source, adapters, and hook lookup: ok'
