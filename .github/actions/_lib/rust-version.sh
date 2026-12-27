#!/usr/bin/env bash
# Shared resolver/validator for a crate's declared MSRV, so the `msrv` action and
# build-image's `rust-version: msrv` sentinel accept exactly the same values. Source
# it, then call one of:
#
#   validate_rust_version "$v"        # 0 if numeric x[.y[.z]]; ::error:: + 1 otherwise
#   resolve_msrv_from_cargo <dir>     # read+validate <dir>/Cargo.toml → sets RESOLVED_MSRV
#
# A resolved (or overridden) version becomes a `rust:<v>` base tag and a buildx cache
# scope, so it is constrained to numeric major[.minor[.patch]] only; a crafted value
# (e.g. `latest; touch pwned`) can't smuggle a docker tag or shell flag downstream.
#
# Both functions write any `::error::` to stdout (so it surfaces as a step annotation)
# and report failure via a non-zero return; call them directly (not in `$(...)`) and
# read RESOLVED_MSRV, so the annotation is not swallowed by command substitution.

# Accept only major[.minor[.patch]] (e.g. 1, 1.95, 1.95.0).
validate_rust_version() {
  local v="$1"
  if [[ ! "$v" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo "::error::rust-version: invalid '$v' (expected e.g. 1.95 or 1.95.0)"
    return 1
  fi
}

# Extract a quoted `rust-version = "X"` (or `'X'`) from a named TOML table, or
# emit `__workspace__` when `[package]` declares `rust-version.workspace = true`.
_read_rust_version_table() {
  local manifest="$1" table="$2"
  # A table header is a whole line, `[name]` or `[[name]]` with an optional
  # comment; a line inside a multi-line value that merely starts with `[` is not.
  awk -v target="$table" '
    /^[[:space:]]*\[\[?[^]]+\]\]?[[:space:]]*(#.*)?$/ {
      hdr = $0
      sub(/^[[:space:]]*\[/, "", hdr)
      sub(/\][[:space:]]*(#.*)?$/, "", hdr)
      gsub(/[[:space:]]+/, "", hdr)
      in_table = (hdr == target)
      in_pkg_rv = (target == "package" && hdr == "package.rust-version")
      next
    }
    in_pkg_rv && /^[[:space:]]*workspace[[:space:]]*=[[:space:]]*true([[:space:]]*(#.*)?)?$/ {
      print "__workspace__"; exit
    }
    !in_table { next }
    /^[[:space:]]*rust-version\.workspace[[:space:]]*=[[:space:]]*true([[:space:]]*(#.*)?)?$/ {
      print "__workspace__"; exit
    }
    /^[[:space:]]*rust-version[[:space:]]*=[[:space:]]*\{[^}]*workspace[[:space:]]*=[[:space:]]*true/ {
      print "__workspace__"; exit
    }
    /^[[:space:]]*rust-version[[:space:]]*=[[:space:]]*["'\'']/ {
      line = $0
      sub(/^[[:space:]]*rust-version[[:space:]]*=[[:space:]]*/, "", line)
      q = substr(line, 1, 1)
      line = substr(line, 2)
      idx = index(line, q)
      if (idx > 0) {
        print substr(line, 1, idx - 1)
        exit
      }
    }
  ' "$manifest"
}

# Read `rust-version` from <dir>/Cargo.toml (following `rust-version.workspace = true`
# to an enclosing `[workspace.package]` manifest), validate it, and set RESOLVED_MSRV.
# ::error:: + non-zero on a missing manifest, a missing rust-version, or a non-numeric value.
resolve_msrv_from_cargo() {
  local dir="${1:-.}" manifest msrv cur parent
  manifest="$dir/Cargo.toml"
  if [ ! -f "$manifest" ]; then
    echo "::error::rust-version: no Cargo.toml in $dir"
    return 1
  fi
  msrv="$(_read_rust_version_table "$manifest" "package")"
  if [ "$msrv" = "__workspace__" ]; then
    msrv=""
    cur="$(cd "$dir" && pwd)"
    while :; do
      if [ -f "$cur/Cargo.toml" ]; then
        msrv="$(_read_rust_version_table "$cur/Cargo.toml" "workspace.package")"
        [ -n "$msrv" ] && break
      fi
      parent="$(dirname "$cur")"
      [ "$parent" = "$cur" ] && break
      cur="$parent"
    done
  elif [ -z "$msrv" ]; then
    msrv="$(_read_rust_version_table "$manifest" "workspace.package")"
  fi
  if [ -z "$msrv" ]; then
    echo "::error::rust-version: no rust-version in $manifest"
    return 1
  fi
  validate_rust_version "$msrv" || return 1
  # shellcheck disable=SC2034  # out-var: read by callers after sourcing (build-image, msrv)
  RESOLVED_MSRV="$msrv"
}
