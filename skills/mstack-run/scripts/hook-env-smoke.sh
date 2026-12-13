#!/usr/bin/env bash
# Exercise fixture suites under the actual repository variables Git gives hooks.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Protect the caller even when this regression is invoked by an old hook.
while IFS= read -r git_variable; do unset "$git_variable"; done < <(git rev-parse --local-env-vars)
FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/hook-env-smoke-XXXXXX")"
trap 'rm -rf "$FIXTURE"' EXIT
outer="$FIXTURE/outer"
mkdir -p "$outer/skills/mstack-run/scripts" "$outer/.githooks"
git init -q "$outer"
git -C "$outer" config user.name Fixture
git -C "$outer" config user.email fixture@example.invalid
cp "${1:-$SCRIPT_DIR/../hooks/pre-commit}" "$outer/.githooks/pre-commit"
cp "$SCRIPT_DIR/repo-smoke.sh" "$outer/skills/mstack-run/scripts/repo-smoke.sh"
chmod +x "$outer/skills/mstack-run/scripts/repo-smoke.sh"
cat > "$outer/skills/mstack-run/scripts/script-mode-smoke.sh" <<'INNER'
#!/usr/bin/env bash
set -euo pipefail
TEST_FIXTURE_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_FIXTURE_ROOT"' EXIT
mkdir -p "$TEST_FIXTURE_ROOT/inner"
git init -q "$TEST_FIXTURE_ROOT/inner"
git -C "$TEST_FIXTURE_ROOT/inner" -c user.name=Inner -c user.email=inner@example.invalid commit --allow-empty -qm inner
[ "${GIT_ALLOW_PROTOCOL:-}" = file ] || { echo 'fixture transport guard missing' >&2; exit 1; }
if git ls-remote https://example.invalid/fixture.git 2>"$TEST_FIXTURE_ROOT/blocked-network.txt"; then
  echo 'external Git transport was allowed' >&2
  exit 1
fi
grep -q "transport 'https' not allowed" "$TEST_FIXTURE_ROOT/blocked-network.txt"
[ "$(git -C "$TEST_FIXTURE_ROOT/inner" log -1 --format=%s)" = inner ]
INNER
chmod +x "$outer/skills/mstack-run/scripts/script-mode-smoke.sh"
git -C "$outer" add .
git -C "$outer" -c core.hooksPath=/dev/null commit -qm baseline
baseline="$(git -C "$outer" rev-parse HEAD)"
cp "$outer/.git/index" "$FIXTURE/index.before"
cp "$outer/.git/config" "$FIXTURE/config.before"
printf '\n# staged shell change\n' >> "$outer/skills/mstack-run/scripts/script-mode-smoke.sh"
git -C "$outer" add skills/mstack-run/scripts/script-mode-smoke.sh
cp "$outer/.git/index" "$FIXTURE/index.before"
hook_output="$(cd "$outer" && GIT_DIR="$outer/.git" GIT_WORK_TREE="$outer" GIT_INDEX_FILE="$outer/.git/index" bash .githooks/pre-commit 2>&1)" || {
  printf '%s\n' "$hook_output" >&2
  exit 1
}
grep -q '^mstack smoke: script-mode-smoke ok (' <<< "$hook_output" || {
  echo 'fixture suite did not run' >&2
  exit 1
}
[ "$(git -C "$outer" rev-parse HEAD)" = "$baseline" ]
cmp "$outer/.git/index" "$FIXTURE/index.before"
cmp "$outer/.git/config" "$FIXTURE/config.before"
echo '[hook-env-smoke] pass: hook fixture preserved outer HEAD/index/config and denied external Git transport'
