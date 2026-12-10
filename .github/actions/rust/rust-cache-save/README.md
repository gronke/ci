# rust-cache-save

Prune `target/` down to dependency artifacts and upload it under the exact key [`rust-cache`](../rust-cache/README.md) computed.
Use it as the last step of a job that ran `rust-cache` with `cache-target: "true"` and should write the target entry back; consumer-only jobs omit it or pass `save: "false"`.

## Usage

```yaml
- uses: gronke/ci/.github/actions/rust/rust-cache-save@v3
  if: always()               # optional: save even when a build step failed
  with:
    save: ${{ github.ref == 'refs/heads/main' }}
    # working-directory: .   # where `cargo metadata` names the members to prune
    # stats: "true"          # record the pruned size and the prune ratio
```

## Inputs

| Input | Default | Description |
| --- | --- | --- |
| `save` | `"true"` | Upload the pruned target. Pass the expression `github.ref == 'refs/heads/main'` for the restore-everywhere, save-on-main pattern. |
| `working-directory` | `.` | Workspace directory whose `cargo metadata` names the members to prune. |
| `stats` | `"false"` | Record the pruned size, and the share the prune removed when `rust-cache` measured the tree before the build, in the step summary and for the `timing-report` Cache section. |

## How it works

`rust-cache` hands over `RUST_CI_TARGET_KEY`, `RUST_CI_TARGET_DIR` and `RUST_CI_TARGET_HIT` through `$GITHUB_ENV`.
Every step skips when the key is empty (no `cache-target`, or `local-target` active) or when the restore was an exact hit, whose stored entry is already pruned and current.
The prune removes `incremental`, `examples` and `doc` directories outside `build/`, the top-level files of every profile directory (final binaries, their dep-info, the uplifted libraries and cargo's lock files), and the build output of the workspace members named by `cargo metadata --no-deps`.
Where that output lies depends on the cargo version, and the prune reads the layout from the directories it finds, so a target directory that two toolchains built into is pruned under both layouts.
Up to cargo 1.99 a profile directory holds `deps/`, and the prune removes a member's entries in `deps/`, `.fingerprint/` and `build/`.
Under that layout a `.fingerprint/` or `build/` entry is matched by a member's whole package name and cargo's hash.
`deps/` holds the output of every lib, bin, test and bench unit, named after its target and not after its package, so a member's `deps/` entries are found by the hashes of its `.fingerprint/` entries, whatever target they are named after.
An output that cargo writes into `deps/` without a hash stays, such as a cdylib's or a dylib's and the rlib of a package that builds one.
From cargo 1.100 a profile directory holds `build/<package>/<hash>/` for every unit, and the prune removes a member's `build/<package>/` whole, matched by the member's whole package name.
Under both layouts a dependency whose name is a member's name followed by more characters stays, and a dependency with exactly a member's package name goes with the member.
Below the target directory the prune removes nothing behind a symbolic link, since the cache holds a link and not what lies behind it.
A target directory whose path, without its trailing slashes, is a link is not pruned, a profile directory behind a link is not entered, and a profile directory whose `deps/`, `.fingerprint/` or `build/` is a link keeps its build output and its top-level files.
Dependency artifacts stay; everything else is rebuilt or relinked on any commit and only grows the archive and the tar/zstd staging that can fill the runner disk at save time.
Without a `Cargo.toml` in `working-directory` the directory is saved unpruned.
The prune script needs bash 4 or later, for its lookup tables.
The upload uses `actions/cache/save` under the handed-over key, so the two halves cannot diverge.

## Notes

- Composite actions have no post hooks, so this step is what runs after the build and before the upload; place it last.
- Per-branch target saves are multi-gigabyte entries scoped to that ref (cache writes are scoped per ref), hence the save-on-main pattern.
- The prune ratio is reported only when `rust-cache` ran with `stats: "true"` and measured the tree before the build.
- `DRY_RUN=1` in the environment makes the prune script print what it would remove instead of removing it.
