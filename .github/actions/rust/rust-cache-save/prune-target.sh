#!/usr/bin/env bash
# Prune target/ down to what a cache is worth keeping: DEPENDENCY artifacts.
# Workspace-member objects, final binaries, examples, incremental state and
# docs are rebuilt or relinked on any commit; caching them only grows the
# archive and the tar/zstd staging that can fill the runner disk at save time.
#
# DRY_RUN=1 prints what would go instead of removing it, for local runs.
# STATS=true records the size before the prune as RUST_CI_TARGET_BYTES_BEFORE_PRUNE
# in the job environment, for the statistics step.
set -euo pipefail

# RUST_CI_TARGET_DIR is workspace-relative (the same string the cache paths
# use), while this script may run in a nested working-directory for cargo
# metadata; resolve against the workspace, not the cwd.
target="${RUST_CI_TARGET_DIR:?rust-cache did not export RUST_CI_TARGET_DIR}"
case "$target" in
  /*) ;;
  *) target="${GITHUB_WORKSPACE:-$PWD}/$target" ;;
esac
if [ ! -d "$target" ]; then
  echo "no $target directory; nothing to prune"
  exit 0
fi
# The cache holds a symbolic link and not what lies behind it, so a target
# directory whose path, without its trailing slashes, is a link has nothing
# worth pruning.
if [ -L "${target%"${target##*[!/]}"}" ]; then
  echo "$target is a symbolic link; the cache holds the link alone, nothing to prune"
  exit 0
fi

remove() {
  if [ "${DRY_RUN:-}" = "1" ]; then
    printf 'would remove %s\n' "$@"
  else
    rm -rf -- "$@"
  fi
}

du -sh "$target" | sed 's/^/before: /'
# The size in bytes feeds the statistics step's prune ratio; it is a second walk
# of the tree ahead of the upload, so it runs only where the statistics are on.
if [ "${STATS:-}" = "true" ] && [ "${DRY_RUN:-}" != "1" ] && [ -n "${GITHUB_ENV:-}" ]; then
  before_bytes="$(du -sb "$target" 2>/dev/null | cut -f1 || true)"
  case "$before_bytes" in
    '' | *[!0-9]*)
      before_kb="$(du -sk "$target" 2>/dev/null | awk '{print $1}' || true)"
      case "$before_kb" in '' | *[!0-9]*) before_bytes="" ;; *) before_bytes=$(( before_kb * 1024 )) ;; esac
      ;;
  esac
  [ -n "$before_bytes" ] && echo "RUST_CI_TARGET_BYTES_BEFORE_PRUNE=$before_bytes" >> "$GITHUB_ENV"
fi

# Non-cargo cache families (e.g. a C++ build tree such as pdfium's out/):
# there is no workspace metadata to prune against, and the directory IS the
# value; save it unpruned instead of failing on `cargo metadata`.
# The check runs in the action's working-directory, same as cargo metadata.
if [ ! -f "Cargo.toml" ]; then
  echo "no Cargo.toml in $PWD (not a cargo workspace); saving unpruned"
  exit 0
fi

# Where cargo puts a build below a profile directory, target/<profile>/ or
# target/<triple>/<profile>/, depends on its version; the script reads the
# layout from the directories it finds, since one target directory holds both
# when two toolchains built into it.
#
# Up to cargo 1.99:
#   deps/                    the output of every lib, bin, test and bench unit,
#                            named after its target with underscores for
#                            hyphens: lib<target>-<hash>.rlib, <target>-<hash>
#   .fingerprint/<package>-<hash>/
#   build/<package>-<hash>/  a build script's executable, or its run with out/
# From cargo 1.100:
#   build/<package>/<hash>/  every unit of the package: fingerprint/, out/ and,
#                            for a build script's run, run/
# Under both, the top-level files of a profile directory are the final
# binaries, their dep-info, the uplifted libraries and cargo's lock files.
# <hash> is 16 hexadecimal digits, the same in a unit's fingerprint directory
# and in its hashed outputs.
hash='[0-9a-f]{16}'

# Workspace member package names, as cargo metadata spells them, and a table
# to look a name up in.
packages=$(cargo metadata --no-deps --format-version 1 | jq -r '.packages[].name')
declare -A is_member=()
for package in $packages; do
  is_member[$package]=1
done

# A unit directory of cargo 1.100, build/<package>/<hash>/fingerprint/, marks
# a profile directory of that layout.
has_unit_dirs() {
  local unit
  for unit in "$1"build/*/*/fingerprint/; do
    [[ "$unit" =~ /${hash}/fingerprint/$ ]] && return 0
  done
  return 1
}

# Incremental state (defaulted off, but belt and braces), examples and docs,
# in the top-level and per-triple profile directories. build/ is not entered:
# from cargo 1.100 it holds a directory named after every package.
while IFS= read -r dir; do
  remove "$dir"
done < <(find "$target" -mindepth 1 -maxdepth 3 -type d -name build -prune -o \
  -type d \( -name incremental -o -name examples -o -name doc \) -print 2>/dev/null)

# Every profile directory: deps/ marks the layout up to cargo 1.99, a unit
# directory below build/ the layout from cargo 1.100.
for dir in "$target"/*/ "$target"/*/*/; do
  # A profile directory behind a symbolic link, and one whose deps/,
  # .fingerprint/ or build/ is a link, is not pruned further: what lies behind
  # a link may lie outside the target directory, and the cache does not hold it.
  rel=${dir#"$target"/}
  if [ -L "$target/${rel%%/*}" ] || [ -L "${dir%/}" ] ||
    [ -L "${dir}deps" ] || [ -L "${dir}.fingerprint" ] || [ -L "${dir}build" ]; then
    continue
  fi
  # The build/ directory of a profile directory is no profile directory, also
  # where a dependency named deps gives it a deps/ entry.
  case "$dir" in */build/) continue ;; esac
  [ -d "${dir}deps" ] || has_unit_dirs "$dir" || continue
  # Top-level files, as the layout above lists them: always relinked or
  # rewritten.
  while IFS= read -r file; do
    remove "$file"
  done < <(find "$dir" -maxdepth 1 -type f 2>/dev/null)
  # Up to cargo 1.99 a member's fingerprint directories are those named after
  # its whole package name and the hash, so a dependency whose name is a
  # member's name followed by more characters stays. A deps/ entry is named
  # after its target and not its package; one that carries a hash carries its
  # unit's hash, so a member's deps/ entries are those that carry the hash of
  # one of its fingerprint directories, whatever target they are named after.
  # An output that cargo writes without a hash stays, such as a cdylib's or a
  # dylib's and the rlib of a package that builds one. A name and a hash are
  # each looked up in a table, so an entry costs the same in a large workspace
  # as in a small one.
  declare -A unit_hashes=()
  for entry in "${dir}.fingerprint/"*; do
    [[ "${entry##*/}" =~ ^(.+)-(${hash})$ ]] || continue
    [ -n "${is_member[${BASH_REMATCH[1]}]:-}" ] || continue
    unit_hashes[${BASH_REMATCH[2]}]=1
  done
  for entry in "${dir}deps/"*; do
    [[ "${entry##*/}" =~ ^[^-]+-(${hash})(\..+)?$ ]] || continue
    [ -n "${unit_hashes[${BASH_REMATCH[1]}]:-}" ] || continue
    remove "$entry"
  done
  unset unit_hashes
  for entry in "${dir}.fingerprint/"* "${dir}build/"*; do
    [[ "${entry##*/}" =~ ^(.+)-${hash}$ ]] || continue
    [ -n "${is_member[${BASH_REMATCH[1]}]:-}" ] || continue
    remove "$entry"
  done
  # From cargo 1.100 every unit of a member lives below build/<package>/.
  for package in $packages; do
    [ -d "${dir}build/${package}" ] || continue
    remove "${dir}build/${package}"
  done
done

du -sh "$target" | sed 's/^/after:  /'
