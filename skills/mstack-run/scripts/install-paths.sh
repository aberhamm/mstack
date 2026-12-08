#!/usr/bin/env bash

# Sourced by SKILL.md bootstraps from whatever shell the agent runs: bash on
# most hosts, zsh in Claude Code on macOS. Everything below must therefore be
# valid in both. The one non-portable step is finding this file's own path:
# bash exposes BASH_SOURCE, zsh exposes it through the %x prompt escape (eval
# keeps that syntax away from bash's parser and shellcheck). Any other shell,
# or an empty result, leaves the base unset and skill_dir fails loudly. It
# must never fall back to the cwd: that silently resolves sibling skills
# against an unrelated directory.
_mstack_install_src=""
if [ -n "${BASH_VERSION:-}" ]; then
  _mstack_install_src="${BASH_SOURCE[0]:-}"
elif [ -n "${ZSH_VERSION:-}" ]; then
  eval '_mstack_install_src="${(%):-%x}"'
fi
_mstack_install_base=""
if [ -n "$_mstack_install_src" ]; then
  _mstack_install_base="$(CDPATH='' cd -P -- "$(dirname -- "$_mstack_install_src")/../.." && pwd -P)" ||
    _mstack_install_base=""
fi
if [ -z "$_mstack_install_base" ]; then
  _mstack_install_shell="${BASH_VERSION:+bash $BASH_VERSION}${ZSH_VERSION:+zsh $ZSH_VERSION}"
  printf 'mstack: install-paths.sh cannot determine its own location (shell: %s); only MSTACK_SKILL_DIR lookups will work.\n' \
    "${_mstack_install_shell:-not bash or zsh}" >&2
  unset _mstack_install_shell
fi
unset _mstack_install_src

skill_dir() {
  local name="$1" base
  case "$name" in ''|*/*|..|.) return 2 ;; esac
  if [ -n "${MSTACK_SKILL_DIR:-}" ]; then
    [ -d "$MSTACK_SKILL_DIR/$name" ] || {
      printf 'mstack: missing %s in MSTACK_SKILL_DIR=%s\n' "$name" "$MSTACK_SKILL_DIR" >&2
      return 1
    }
    (CDPATH='' cd -P -- "$MSTACK_SKILL_DIR/$name" && pwd -P)
    return
  fi
  if [ -z "$_mstack_install_base" ]; then
    printf 'mstack: cannot resolve %s: install-paths.sh location unknown; set MSTACK_SKILL_DIR.\n' "$name" >&2
    return 1
  fi
  case "$name" in
    mstack-*)
      [ -d "$_mstack_install_base/$name" ] || {
        printf 'mstack: missing sibling skill %s in %s\n' "$name" "$_mstack_install_base" >&2
        return 1
      }
      (CDPATH='' cd -P -- "$_mstack_install_base/$name" && pwd -P)
      return ;;
  esac
  for base in "$_mstack_install_base" \
    "${HOME}/.config/skillshare/skills" "${HOME}/.agents/skills" \
    "${HOME}/.codex/skills" "${HOME}/.claude/skills" \
    "${HOME}/.copilot/skills" "${HOME}/.cursor/skills" "${HOME}/.gemini/skills"; do
    [ -d "$base/$name" ] || continue
    (CDPATH='' cd -P -- "$base/$name" && pwd -P)
    return
  done
  return 1
}

mstack_checkout() {
  local run candidate
  run="$(skill_dir mstack-run)" || return 1
  if [ -r "$run/.mstack-source-root" ]; then
    IFS= read -r candidate < "$run/.mstack-source-root"
  else
    candidate="$(CDPATH='' cd -P -- "$run/../.." && pwd -P)"
  fi
  [ -r "$candidate/bin/mstack-update-check" ] &&
    [ -r "$candidate/skills/mstack-run/scripts/install-paths.sh" ] || return 1
  printf '%s\n' "$candidate"
}

mstack_update_check() {
  local checkout
  [ "${MSTACK_UPDATE_CHECK:-true}" != false ] || return 0
  if checkout="$(mstack_checkout)"; then
    MSTACK_DIR="$checkout" bash "$checkout/bin/mstack-update-check" || true
  else
    printf '%s\n' 'mstack: update notices unavailable (source checkout not found); installed skills remain usable.' >&2
  fi
}
