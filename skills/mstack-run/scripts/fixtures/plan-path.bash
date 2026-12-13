# Run a smoke case with a directory link, then unlink it before its target
# is removed. Source this fixture; it is not a standalone script.
with_plan_dir_link() (
  local target="$1" link="$2"
  shift 2
  trap 'cd "$target" && rm -f -- "$link"' EXIT
  # Git Bash can implement ln -s as a copy. A junction works without the
  # privileges required to create a Windows symbolic link.
  case "$OSTYPE" in
    msys*)
      MSYS2_ARG_CONV_EXCL='*' cmd.exe /c mklink /J \
        "$(cygpath -w "$link")" "$(cygpath -w "$target")" >/dev/null || return 1
      ;;
    *) ln -s -- "$target" "$link" || return 1 ;;
  esac
  if [ ! -L "$link" ]; then
    printf 'expected a directory link at %s\n' "$link" >&2
    return 1
  fi
  "$@" "$link"
)
