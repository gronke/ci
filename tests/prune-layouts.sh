#!/usr/bin/env bash
# Exercise rust-cache-save's prune-target.sh against both cargo build directory
# layouts (up to 1.99 and from 1.100), mixed layouts, and symbolic-link guards.
set -euo pipefail

GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
if [ -z "${RUNNER_TEMP:-}" ]; then
  RUNNER_TEMP="$(mktemp -d)"
  trap 'rm -rf "$RUNNER_TEMP"' EXIT
fi

root="$RUNNER_TEMP/prune-layouts"
rm -rf "$root"
mkdir -p "$root/ws"
printf '[workspace]\nmembers = ["foo", "qux-cli"]\nresolver = "2"\n' >"$root/ws/Cargo.toml"
for member in foo qux-cli; do
  mkdir -p "$root/ws/$member/src"
  printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n' "$member" >"$root/ws/$member/Cargo.toml"
  : >"$root/ws/$member/src/lib.rs"
done
table="$GITHUB_WORKSPACE/tests/fixtures/prune-layouts.txt"

# prune_tree <name> <layouts>: stage the table's files of those layouts, prune
# them as the action does and compare what is left with the kept files.
prune_tree() {
  local target="$root/$1/target" path
  awk -v layouts="$2" '!/^[[:space:]]*(#|$)/ && index(" " layouts " ", " " $1 " ") { print $3 }' "$table" | sort -u |
    while IFS= read -r path; do
      mkdir -p "$(dirname "$target/$path")"
      : >"$target/$path"
    done
  awk -v layouts="$2" '!/^[[:space:]]*(#|$)/ && index(" " layouts " ", " " $1 " ") && $2 == "keep" { print $3 }' "$table" |
    sort -u >"$root/$1/expected"
  (cd "$root/ws" && RUST_CI_TARGET_DIR="$target" bash "$GITHUB_WORKSPACE/.github/actions/rust/rust-cache-save/prune-target.sh")
  (cd "$target" && find . -type f | sed 's|^\./||' | sort) >"$root/$1/left"
  if diff -u "$root/$1/expected" "$root/$1/left"; then
    echo "✓ $1: the members went and the dependencies stayed"
  else
    echo "::error::$1: what the prune left differs from what it keeps (- expected, + left)"
    failed=1
  fi
}

# linked_profiles: nothing behind a symbolic link goes. A profile directory
# of each layout and a triple directory lie outside the target directory
# behind links in it, and one profile directory behind a link below a real
# triple directory; a real profile directory has its deps/, its
# .fingerprint/ or its build/ behind a link and keeps its build output and
# its top-level files, while its incremental/ and examples/ go as
# everywhere; and a target directory is itself given as a link, with and
# without trailing slashes.
linked_profiles() {
  local outside="$root/linked/outside" target="$root/linked/target" link layout prefix name sub path target_path
  mkdir -p "$outside" "$target"
  for link in "deps debug debug" "build debug release" \
    "build x86_64-unknown-linux-gnu x86_64-unknown-linux-gnu" \
    "build x86_64-unknown-linux-gnu/release i686-unknown-linux-gnu/release"; do
    read -r layout prefix name <<<"$link"
    awk -v layout="$layout" -v prefix="$prefix/" \
      '!/^[[:space:]]*(#|$)/ && $1 == layout && index($3, prefix) == 1 { print substr($3, length(prefix) + 1) }' "$table" |
      while IFS= read -r path; do
        mkdir -p "$(dirname "$outside/$name/$path")"
        : >"$outside/$name/$path"
      done
    mkdir -p "$(dirname "$target/$name")"
    ln -s "$outside/$name" "$target/$name"
  done
  for link in "deps deps with-linked-deps" "deps .fingerprint with-linked-fingerprint" \
    "build build with-linked-build"; do
    read -r layout sub name <<<"$link"
    awk -v layout="$layout" '!/^[[:space:]]*(#|$)/ && $1 == layout && index($3, "debug/") == 1 { print substr($3, 7) }' "$table" |
      while IFS= read -r path; do
        case "$path" in
          "$sub"/*) path="$outside/$name/${path#"$sub"/}" ;;
          *) path="$target/$name/$path" ;;
        esac
        mkdir -p "$(dirname "$path")"
        : >"$path"
      done
    ln -s "$outside/$name" "$target/$name/$sub"
  done
  awk '!/^[[:space:]]*(#|$)/ && $1 == "deps" && index($3, "debug/") == 1 { print $3 }' "$table" |
    while IFS= read -r path; do
      mkdir -p "$(dirname "$root/linked/behind/$path")"
      : >"$root/linked/behind/$path"
    done
  ln -s "$root/linked/behind" "$root/linked/target-link"
  (cd "$root/linked" && find outside target behind -type f | sort |
    grep -Ev '^target/with-linked-[a-z]+/(incremental|examples)/') >"$root/linked/expected"
  for target_path in "$target" "$root/linked/target-link" "$root/linked/target-link//"; do
    (cd "$root/ws" && RUST_CI_TARGET_DIR="$target_path" bash "$GITHUB_WORKSPACE/.github/actions/rust/rust-cache-save/prune-target.sh")
  done
  (cd "$root/linked" && find outside target behind -type f | sort) >"$root/linked/left"
  if diff -u "$root/linked/expected" "$root/linked/left"; then
    echo "✓ linked-profiles: nothing behind a link went, and a profile directory with a linked deps/, .fingerprint/ or build/ kept its build output and its top-level files and lost its incremental/ and examples/"
  else
    echo "::error::linked-profiles: what the prune left behind and beside links differs from what it keeps (- expected, + left)"
    failed=1
  fi
}

failed=0
prune_tree deps-layout deps
prune_tree build-layout build
prune_tree both-layouts "deps build"
linked_profiles
exit "$failed"
