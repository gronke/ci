# changelog

Keep a "Keep a Changelog" `CHANGELOG.md` coherent with the crate's declared version, and render released sections as tag messages or release bodies.
Run `check` on every pull request; `cut` and `notes` are what [`cut-release`](../cut-release/README.md) and [`draft-release`](../draft-release/README.md) call.

## Usage

```yaml
- uses: actions/checkout@v7
  with:
    fetch-depth: 0   # the baseline scan reads the release tags
- uses: gronke/ci/.github/actions/changelog@v3
  with:
    mode: check
```

## Modes

- `check`: while `[Unreleased]` carries entries, the version must exceed the baseline by SemVer precedence (`1.0.0-rc1 < 1.0.0`), a `**Breaking` entry needs a minor bump on 0.x or a major bump from 1.x, and a pre-release version refuses `### Added`, `### Removed` and `**Breaking` entries.
  Without a version it checks none of the rules above, only that the newest released section is tagged, warning when it is not.
  With `notes-limit` it also [bounds the release body](#the-bound).
  Under the selection inputs it renders `[Unreleased]` and fails where the selection refuses a line, with `notes-limit` or without.
- `cut`: rewrites `## [Unreleased]` into `## [X.Y.Z] - <date>`, turns the `[Unreleased]: .../compare/<prev>...HEAD` link into the released compare link, and exports `CHANGELOG_VERSION` into the job environment.
  Refuses an empty section, more than one `[Unreleased]` heading, or an existing `[X.Y.Z]` section.
- `notes`: writes the `[X.Y.Z]` section to `out`.
  `format: plain` drops backticks and `**`, turns `### Group` into `Group:` and leads with `title`; `format: markdown` keeps the section as authored and omits the title.
  With a [selection](#selection) the notes carry part of the section and link the rest.

## Inputs

| Input | Default | Description |
| --- | --- | --- |
| `mode` | (required) | `check`, `cut`, or `notes`. |
| `package` | `""` | Package name (required for a workspace with more than one member). |
| `working-directory` | `.` | Directory containing the crate or workspace. |
| `changelog` | `CHANGELOG.md` | Changelog path, relative to the working directory. |
| `version` | `""` | The version, overriding Cargo.toml resolution in every mode. Required for `cut` on a repository without a crate; `notes` falls back to the newest released section. |
| `out` | `release-notes.md` | `notes`: file the rendered notes are written to, relative to the working directory. |
| `title` | `""` | `notes`: subject line led before the section in `plain` format. |
| `format` | `plain` | `notes`: `plain` or `markdown`. |
| `notes-full-groups` | `""` | `notes`, and `check`, which renders `[Unreleased]` under the selection and fails where the selection refuses a line: comma-separated group names whose entries the notes carry whole, for example `Security, Removed`. |
| `notes-full-marker` | `""` | `notes`, and `check`, which renders `[Unreleased]` under the selection and fails where the selection refuses a line: literal text, for example `**Breaking:**`; an entry that holds it is carried whole in any group. |
| `notes-rest-url` | `""` | `notes`, and `check`, which renders `[Unreleased]` under the selection and fails where the selection refuses a line: where the entries the notes leave out are read; required with either of the two above, refused without them. |
| `notes-limit` | `""` | `check`: the most characters, a positive whole number of at most nine digits, written without a leading zero, that `[Unreleased]` may render to as a release body; empty skips the bound. |
| `baseline-version` | `""` | `check`: the version the crate must exceed. Defaults to the greatest release tag in the checkout by SemVer precedence, or `0.0.0` when there is none. |
| `date` | `""` | `cut`: the date stamped on the released section (defaults to today, UTC). |

## Selection

A release body has a limit (GitHub takes at most 125,000 characters), and a long section passes it.
`notes-full-groups` and `notes-full-marker` make the notes carry the groups a reader must read in full and every marked entry, and `notes-rest-url` says where the rest is read.
With all three empty the section is rendered whole.

```yaml
- uses: gronke/ci/.github/actions/changelog@v3
  with:
    mode: notes
    version: "1.2.3"
    format: markdown
    notes-full-groups: Security
    notes-full-marker: "**Breaking:**"
    notes-rest-url: https://github.com/owner/repo/blob/v1.2.3/CHANGELOG.md
```

Every line of a section, from its heading to the next `## ` heading or the link-definition block, is one of these:

- The preamble: every line in front of the first `### ` heading; it is always kept whole.
- A heading: a `### <group>` line at column 0, which opens a group that runs to the next such line or the end of the section.
- An entry: a top-level list item of a group, that is a line at column 0 starting with `-`, `*` or `+`, or with a number and `.` or `)`, followed by a blank or the end of the line.
  The entry holds every following line indented by a space or a tab (continuation lines, sub-items, indented code) and the blank lines between two of those; it holds such a line whatever CommonMark makes of it, a thematic break indented by one blank among them.
  It ends before the first other line at column 0, and before blank lines that no indented line follows.
  A line at column 0 that CommonMark reads as a thematic break, such as `- - -` or `* * *` (three or more hyphens, or three or more asterisks, with blanks between and behind them at most), is a note and no entry.
- A note: any other non-blank line of a group, such as an emphasised paragraph between the heading and the list, or a `####` sub-heading.
  A fence at column 0, three or more backticks with no further backtick on the opening line or three or more tildes, makes every line up to its closing fence part of the note; the closing fence is a run at column 0 of the same character at least as long, followed by blanks at most.
- A separator: a blank line of a group outside an entry.

Inside a fence that opens at column 0 in the preamble or in a note, a line is neither a heading nor an entry.
A line is classified with a trailing carriage return taken off, so a changelog with Windows line endings is read as one with Unix line endings, and every line is printed as authored.
Under a selection, the lines the selection sets in, which are blank lines and the closing paragraph, end in a line feed whatever the section's own line endings are.
A selection refuses, with its line number, a non-blank line at column 0 that directly follows a line of an entry and is neither a list item nor a heading.
A paragraph line there can continue the entry in Markdown, while a fence, a block quote, most HTML blocks or a thematic break end it, and the selection cannot tell for every renderer which reading holds.
Indenting the line or setting a blank line in front of it settles it.

An entry is kept when its group is named in `notes-full-groups`, or when any of its lines holds `notes-full-marker`.
A kept entry is rendered with all of its lines, and a left-out entry with none, so the kept and the left-out entries add up to all entries of the section.
The selection leaves out entries, and the heading of a group not named in `notes-full-groups` that it leaves with neither a note nor a kept entry; every note stays, so the closing paragraph's count is the whole of what is missing.
A section that holds nothing but group headings, none of them named in `notes-full-groups`, renders nothing under a selection and `notes` refuses it as empty, where the rendering without a selection carries the headings.
With a selection the notes hold:

- the preamble;
- each group named in `notes-full-groups`, whole and as authored;
- of every other group its heading, its notes and its kept entries, in their order, so that a group shows wherever it has a note or a kept entry;
- when entries are left out, a closing paragraph: `These notes leave out 3 of 7 entries; [the changelog](<url>) holds every entry.`, in `plain` format `... the changelog holds every entry: <url>`.

Where no entry is left out the closing paragraph is omitted, since the notes then hold every entry and every note of the section.
The closing paragraph follows the body after one blank line, and its URL is set in after `plain` drops the Markdown, so the plain text carries the URL byte for byte.
A left-out entry goes with the separators around it, and two kept lines that left-out entries stood between are set apart by the longest run of separators among them, so a tight list stays tight.
Where left-out entries stood between a note and a kept entry with no separator, one blank line sets them apart, so that a kept ordered item whose number is not 1 does not join the note's paragraph.
A `####` sub-heading is a note, so it is rendered with its group even where it heads nothing but left-out entries.
Group names compare case-insensitively after the blanks around them are trimmed; a name the section has no group for draws a notice and no error, since a release without, say, security entries is normal, and the notices come in the order the names are given.
The marker is matched as literal text, never as a pattern, in every line of an entry: a marker inside a code span or in a sub-item keeps the whole top-level entry.
The selection applies in both formats, before `plain` drops the Markdown, so a marker such as `**Breaking:**` matches there too.

## The bound

GitHub's API refuses a release body longer than 125,000 characters with a validation error, and the draft step fails after the pull request that made the section too long has merged.
`notes-limit` moves that failure into the pull request: `check` renders `[Unreleased]` as `notes` writes the release body (`format: markdown`, under the same selection inputs, the trailing newline included) and fails where it holds more characters than the bound.

```yaml
- uses: gronke/ci/.github/actions/changelog@v3
  with:
    mode: check
    notes-limit: "120000"
    notes-full-groups: Security
    notes-full-marker: "**Breaking:**"
    notes-rest-url: https://github.com/owner/repo/blob/v1.2.3/CHANGELOG.md
```

A body exactly at the bound passes.
The error names both numbers, and the step summary states the size and the bound whether the bound passes or fails.
With `notes-limit` set, an empty or absent `[Unreleased]` measures nothing and writes no summary line, and neither does a section in which the selection refuses a line.
The action counts Unicode code points, as `wc -m` counts them under a UTF-8 locale, so `ä` or `→` counts once although it takes two or three bytes; on a runner without the C.UTF-8 locale the count falls back to bytes, which is never less, with a warning.
How GitHub counts a character outside the Basic Multilingual Plane, such as most emoji, is not established here; a count in UTF-16 code units would take each of them twice.
Pass the selection inputs the release passes to `draft-release`, with a URL of the same shape, so that the bound measures the body the release will carry; a URL that differs by a few characters moves the count by as many, and `check` refuses a selection without `notes-rest-url` as `notes` does.
Given a selection, `check` renders `[Unreleased]` under it whether `notes-limit` is set or not, and fails where the selection refuses a line, with the exit status and message of `notes`, which are byte for byte the same, line number included.
Under a selection, a rendering that holds nothing is no failure of `check`, which says so in one line and goes on to its version rules, since such a section is the template a project keeps under `[Unreleased]`, and `notes` refuses it at the release, where it is a release without content.
Under a selection without `notes-limit` a passing check says so in one line, beside a notice for each group named in `notes-full-groups` that the section lacks, as `notes` writes it, and writes no summary line; with `notes-limit` and no selection, `check` renders the section whole.
A bound some thousand characters below 125,000 leaves room for the entries of the pull requests that are open at the same time, and for the difference that GitHub's count may make.

## Notes

- A stable version's baseline skips `-rcN` tags, since candidate markers reserve nothing; a pre-release version counts them.
- The version ladder is the `version` input, else Cargo.toml through `cargo metadata`.
- In `markdown` format inline code keeps `@tokens` such as `@import` from autolinking as @mentions in the release body.
- SemVer compares `rc9` and `rc10` lexically, so `rc10` orders below `rc9`; number candidates `-rc.9`, `-rc.10` when double digits are in reach.
- Build metadata (`+build`) is accepted and ignored for precedence.
