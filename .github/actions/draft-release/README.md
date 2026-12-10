# draft-release

Build the reviewable candidate: render the changelog's released section into `release-notes.md`, create or refresh the `v<version>` draft pre-release with it as the body, and push the next `v<version>-rcN` marker tag on the run's commit with the whole section, in plain text, as its message.
Run it on every push of the release branch, followed by [`release-guidance`](../release-guidance/README.md).

## Usage

```yaml
- uses: actions/checkout@v7
- uses: gronke/ci/.github/actions/draft-release@v3
  id: draft
  with:
    version: ${{ needs.gate.outputs.version }}
```

A section too long for a release body carries the groups a reader must read in full and the breaking entries, and links the changelog at the tag for the rest:

```yaml
- uses: gronke/ci/.github/actions/draft-release@v3
  id: draft
  with:
    version: ${{ needs.gate.outputs.version }}
    notes-full-groups: Security
    notes-full-marker: "**Breaking:**"
    notes-rest-url: ${{ github.server_url }}/${{ github.repository }}/blob/v${{ needs.gate.outputs.version }}/CHANGELOG.md
```

## Inputs

| Input | Default | Description |
| --- | --- | --- |
| `version` | (required) | The version being drafted (no leading `v`). |
| `package` | `""` | Workspace member whose changelog section is rendered; empty resolves the sole package. |
| `changelog` | `CHANGELOG.md` | Path of the changelog, relative to `working-directory`. |
| `title` | `""` | Subject line for the notes and the draft; empty means `v<version>`. |
| `notes-full-groups` | `""` | Comma-separated group names whose entries the release body carries whole, for example `Security, Removed`. |
| `notes-full-marker` | `""` | Literal text, for example `**Breaking:**`; an entry that holds it is carried whole in the release body. |
| `notes-rest-url` | `""` | Where the entries the release body leaves out are read; required with either of the two above, refused without them. |
| `token` | `${{ github.token }}` | Token for the release create/edit and the marker push. |
| `git-user-name` | `github-actions[bot]` | Committer identity for the marker tag. |
| `git-user-email` | `41898282+github-actions[bot]@users.noreply.github.com` | Committer email for the marker tag. |
| `working-directory` | `.` | Directory of the checked-out repository. |

## Outputs

| Output | Description |
| --- | --- |
| `marker` | The candidate marker tag this run pushed (e.g. `v1.2.3-rc2`). |
| `url` | URL of the draft release. |

## Notes

- Two renderings are written: `release-notes.md` (Markdown, the release body) and `release-tag.md` (plain text, the marker's message and, through the guidance command, the signed final tag's).
- GitHub takes a release body of at most 125,000 characters.
  `notes-full-groups`, `notes-full-marker` and `notes-rest-url` select what the release body carries, as the [`changelog` action's selection](../changelog/README.md#selection) describes: the preamble, the named groups whole, the notes of every other group under its heading, every entry that holds the marker, and a closing paragraph with the number of entries left out and the URL.
  They reach `release-notes.md` alone; `release-tag.md`, the text that lives in git history, stays whole.
  The `changelog` action's `notes-limit` in the pull request's `check` measures the same body when it is given the same selection inputs and a URL of the same shape.
  A link to the changelog at the tag, as in the example above, resolves once the signed tag is pushed; while the release is a draft it answers 404.
- The marker number is one past the highest existing `v<version>-rcN` on the remote, read from one refs listing.
- The marker is created locally first, so run it on a checkout without fetched tags (actions/checkout's default); a stale local rcN would shadow the push.
- A rejected marker push (GH013) means the tag ruleset must let Actions create unsigned `v*-rc*` tags; exclude them from creation-restricting tag rules.
- The draft is created with `--draft --prerelease`; an existing release of that name only gets its notes refreshed.
