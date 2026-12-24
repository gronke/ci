#!/usr/bin/env bash
# Keep a "Keep a Changelog" CHANGELOG.md coherent with the crate's declared
# version. Inputs arrive as env vars from action.yml; cargo and git run in the
# step's working-directory.
#   INPUT_MODE              "check" (PR gate), "cut" (release the section), or "notes"
#                           (render a released section as plain text for a tag/release)
#   INPUT_PACKAGE           package name (required for a multi-member workspace)
#   INPUT_CHANGELOG         changelog path, relative to the working directory
#   INPUT_VERSION           the version, any mode (else resolved from Cargo.toml; a repo
#                           without a crate needs it for cut, and check degrades gracefully)
#   INPUT_OUT               notes: file the rendered notes are written to (default release-notes.md)
#   INPUT_TITLE             notes: optional subject line led before the section (e.g. a git tag subject)
#   INPUT_FORMAT            notes: "plain" (default, de-Markdowned for a git tag message) or
#                           "markdown" (the section as authored, for the GitHub release body)
#   INPUT_BASELINE_VERSION  check: version the crate must exceed (else the greatest release
#                           tag, pre-releases included, by SemVer precedence)
#   INPUT_DATE              cut: date stamped on the released section (else today, UTC)
#   INPUT_NOTES_FULL_GROUPS notes, and check, which renders [Unreleased] under the selection
#                           and fails where the selection refuses a line:
#                           comma-separated group names the notes carry whole
#   INPUT_NOTES_FULL_MARKER notes, and check, which renders [Unreleased] under the selection
#                           and fails where the selection refuses a line:
#                           literal text; an entry holding it is carried whole
#   INPUT_NOTES_REST_URL    notes, and check, which renders [Unreleased] under the selection
#                           and fails where the selection refuses a line:
#                           where the entries the notes leave out are read;
#                           required with either of the two above, refused without them
#   INPUT_NOTES_LIMIT       check: the most characters, a positive whole number of at most nine
#                           digits, written without a leading zero, that [Unreleased] may
#                           render to as a release body
set -euo pipefail

source "$GITHUB_ACTION_PATH/../_lib/crate-version.sh"
source "$GITHUB_ACTION_PATH/../_lib/changelog-version.sh"
source "$GITHUB_ACTION_PATH/../_lib/semver.sh"

CHANGELOG="${INPUT_CHANGELOG:-CHANGELOG.md}"
if [ ! -f "$CHANGELOG" ]; then
  echo "::error::no changelog at $CHANGELOG"
  exit 1
fi

# The version ladder: the explicit input, else Cargo.toml. A repository
# without either still checks (section/tag coherence below) but cannot cut
# or render a version it does not know.
VERSION="${INPUT_VERSION:-}"
if [ -z "$VERSION" ] && [ -f Cargo.toml ]; then
  resolve_crate "${INPUT_PACKAGE:-}"
  VERSION="$CRATE_VERSION"
fi

# The [Unreleased] section body: everything between its heading and the next
# section heading or the link-definition block.
unreleased_body() {
  awk '/^## \[Unreleased\]/{grab=1; next} /^## /{grab=0} /^\[[^]]+\]: /{grab=0} grab' "$CHANGELOG"
}

# --- the selection -------------------------------------------------------------
# notes-full-groups, notes-full-marker and notes-rest-url select what the notes
# carry of a section; with all three blank the section is rendered whole.
#
# A section is read as follows. Every line from its heading to the next `## `
# heading or the link-definition block belongs to exactly one of these:
#   preamble   every line in front of the first `### ` heading; always kept whole.
#   heading    a `### <group>` line at column 0; it opens a group, which runs to
#              the next such line or the end of the section.
#   entry      a top-level list item of a group: a line at column 0 that starts
#              with `-`, `*` or `+`, or with a number and `.` or `)`, followed by a
#              blank or the end of the line, together with every following line
#              that is indented by a space or a tab (continuation lines, sub-items,
#              indented code), and with the blank lines between two of those. The
#              entry ends before the first other line at column 0, and before blank
#              lines that no indented line follows. A line at column 0 that CommonMark
#              reads as a thematic break, such as `- - -` or `* * *` (three or more
#              hyphens, or three or more asterisks, with blanks between and behind
#              them at most), is a note and no entry.
#   note       any other non-blank line of a group, for example an emphasised
#              paragraph between the heading and the list, or a `####` sub-heading;
#              a fence at column 0 (three or more backticks with no further
#              backtick on the opening line, or three or more tildes) makes every
#              line up to its closing fence part of the note, and the closing fence
#              is a run at column 0 of the same character at least as long, followed
#              by blanks at most.
#   separator  a blank line of a group outside an entry.
# Inside a fence that opens at column 0 in the preamble or in a note, a line is
# neither a heading nor an entry.
# A line is classified with a trailing carriage return taken off, so a changelog
# with Windows line endings reads as one with Unix line endings; every line is
# printed as authored.
# A non-blank line at column 0 that directly follows a line of an entry and is
# neither a list item nor a heading is refused with its line number. A paragraph
# line there can continue the entry in Markdown, while a fence, a block quote,
# most HTML blocks or a thematic break end it, and the selection cannot tell for
# every renderer which reading holds; indenting the line or setting a blank line
# in front of it settles it.
#
# An entry is kept when its group is named in notes-full-groups, or when any of
# its lines holds notes-full-marker as literal text, inside a code span and in a
# sub-item too; a kept entry is rendered with all of its lines. The selection
# leaves out entries, and the heading of a group not named in notes-full-groups
# that it leaves with neither a note nor a kept entry; every note stays, so the
# closing paragraph's count is the whole of what is missing. A group named in
# notes-full-groups is rendered whole, as authored, and any other group is
# rendered with its heading, its notes and its kept entries, so a group shows
# wherever it has a note or a kept entry. A left-out entry goes with the
# separators around it, and two kept lines that left-out entries stood between
# are set apart by the longest run of separators among them; where left-out
# entries stood between a note and a kept entry with no separator, one blank line
# sets them apart, so that the entry does not join the note's paragraph.
# Group names compare case-insensitively after the blanks around them are
# trimmed. A name the section has no group for draws a notice, in the order the
# names are given, and no error, since a release without, say, security entries
# is normal.
# When entries are left out, a closing paragraph gives their number and the rest
# URL, after one blank line; when none is, the paragraph is left out, since the
# notes then hold every entry and every note of the section.
SEL_GROUPS="${INPUT_NOTES_FULL_GROUPS:-}"
SEL_MARKER="${INPUT_NOTES_FULL_MARKER:-}"
SEL_URL="${INPUT_NOTES_REST_URL:-}"
[ -n "${SEL_GROUPS//[[:space:]]/}" ] || SEL_GROUPS=""
[ -n "${SEL_MARKER//[[:space:]]/}" ] || SEL_MARKER=""
[ -n "${SEL_URL//[[:space:]]/}" ] || SEL_URL=""
SELECTING=false
[ -z "$SEL_GROUPS$SEL_MARKER" ] || SELECTING=true

# Refuses a selection that cannot be rendered as stated.
validate_selection() {
  if [ "$SELECTING" = true ] && [ -z "$SEL_URL" ]; then
    echo "::error::notes-full-groups or notes-full-marker leave entries out, so notes-rest-url must say where they are read"
    exit 1
  fi
  if [ "$SELECTING" = false ] && [ -n "$SEL_URL" ]; then
    echo "::error::notes-rest-url is set, but neither notes-full-groups nor notes-full-marker selects anything; set one of them or drop the URL"
    exit 1
  fi
  [ "$SELECTING" = true ] || return 0
  if ! [[ "$SEL_URL" =~ ^https?://[^[:space:]\<\>\(\)]+$ ]]; then
    echo "::error::notes-rest-url must be an http(s) URL without blanks, angle brackets or parentheses (got '$SEL_URL')"
    exit 1
  fi
  if [[ "$SEL_MARKER" == *$'\n'* || "$SEL_MARKER" == *$'\r'* ]]; then
    echo "::error::notes-full-marker must be one line of text"
    exit 1
  fi
  if [ -n "$SEL_GROUPS" ]; then
    if [[ "$SEL_GROUPS" == *$'\n'* || "$SEL_GROUPS" == *$'\r'* ]]; then
      echo "::error::notes-full-groups must be one line of text"
      exit 1
    fi
    local name
    local -a names
    IFS=',' read -r -a names <<<"$SEL_GROUPS,"
    for name in "${names[@]}"; do
      if [ -z "${name//[[:space:]]/}" ]; then
        echo "::error::notes-full-groups holds an empty name (got '$SEL_GROUPS'); separate group names by single commas"
        exit 1
      fi
    done
  fi
}

# Applies the selection to a section body on stdin, as the comment above
# describes; SEL_OFFSET ($1) is the file line of the section heading, for the
# line numbers in a refusal. The first line of the output holds the number of
# left-out entries and the number of all entries; the selected body follows,
# without leading and trailing blank lines. Diagnostics go to stderr as
# workflow commands.
select_entries() {
  SEL_GROUPS="$SEL_GROUPS" SEL_MARKER="$SEL_MARKER" SEL_OFFSET="$1" awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function blank(s) { return s ~ /^[ \t\r]*$/ }
    function rule(s) { return s ~ /^-[ \t]*-[ \t]*-[- \t]*$/ || s ~ /^\*[ \t]*\*[ \t]*\*[* \t]*$/ }
    function item(s) { return s ~ /^([-*+]|[0-9]+[.)])([ \t]|$)/ && !rule(s) }
    function fencerun(s,   c, n) {
      c = substr(s, 1, 1)
      if (c != "`" && c != "~") return 0
      for (n = 1; substr(s, n + 1, 1) == c; n++) ;
      if (n < 3) return 0
      if (c == "`" && index(substr(s, n + 1), "`") > 0) return 0
      return n
    }
    function emit(s) { out[++o] = s }
    BEGIN {
      n = split(ENVIRON["SEL_GROUPS"], names, ",")
      for (i = 1; i <= n; i++) {
        name = trim(names[i])
        if (name != "" && !(tolower(name) in full)) { full[tolower(name)] = 1; asked[++asks] = name }
      }
      marker = ENVIRON["SEL_MARKER"]
    }
    { line[NR] = $0; s = $0; sub(/\r$/, "", s); bare[NR] = s }
    END {
      groups = 0; entries = 0; inentry = 0; fence = 0; fc = ""; pending = 0
      for (i = 1; i <= NR; i++) {
        s = bare[i]
        grp[i] = groups
        if (fence) {
          kind[i] = groups ? "note" : "preamble"
          if (substr(s, 1, 1) == fc && fencerun(s) >= fence && s ~ /^(`+|~+)[ \t]*$/) fence = 0
          continue
        }
        if (s ~ /^### /) {
          for (; pending > 0; pending--) kind[i - pending] = "separator"
          groups++; grp[i] = groups; kind[i] = "heading"; head[groups] = i; inentry = 0
          name = substr(s, 5); sub(/[ \t]+#+[ \t]*$/, "", name); name = tolower(trim(name))
          gname[groups] = name; present[name] = 1
          continue
        }
        if (groups == 0) { kind[i] = "preamble"; if (fence = fencerun(s)) fc = substr(s, 1, 1); continue }
        if (blank(s)) { pending++; continue }
        if (s ~ /^[ \t]/) {
          for (; pending > 0; pending--) {
            kind[i - pending] = inentry ? "entry" : "separator"
            if (inentry) ent[i - pending] = entries
          }
          if (inentry) { kind[i] = "entry"; ent[i] = entries } else { kind[i] = "note"; noted[groups] = 1 }
          continue
        }
        if (inentry && pending == 0 && !item(s) && s !~ /^#+([ \t]|$)/) {
          printf "::error::line %d of the changelog stands at column 0 directly behind a line of an entry; a paragraph line there can continue the entry in Markdown, while a fence, a block quote, most HTML blocks or a thematic break end it, and the selection cannot tell for every renderer which reading holds; indent the line, or set a blank line in front of it\n", ENVIRON["SEL_OFFSET"] + i > "/dev/stderr"
          exit 2
        }
        for (; pending > 0; pending--) kind[i - pending] = "separator"
        if (item(s)) {
          entries++; inentry = 1; kind[i] = "entry"; ent[i] = entries; egrp[entries] = groups
        } else {
          inentry = 0; kind[i] = "note"; noted[groups] = 1
          if (fence = fencerun(s)) fc = substr(s, 1, 1)
        }
      }
      for (; pending > 0; pending--) kind[NR + 1 - pending] = "separator"
      for (i = 1; i <= NR; i++)
        if (kind[i] == "entry" && marker != "" && index(line[i], marker) > 0) marked[ent[i]] = 1
      kept = 0
      for (e = 1; e <= entries; e++) {
        keep[e] = (gname[egrp[e]] in full) || (e in marked)
        if (keep[e]) { kept++; gkept[egrp[e]]++ }
      }
      for (k = 1; k <= asks; k++)
        if (!(tolower(asked[k]) in present))
          printf "::notice::notes-full-groups names %s, a group this section does not have\n", asked[k] > "/dev/stderr"
      for (i = 1; i <= (groups ? head[1] - 1 : NR); i++) emit(line[i])
      for (g = 1; g <= groups; g++) {
        last = (g < groups) ? head[g + 1] - 1 : NR
        if (gname[g] in full) {
          for (i = head[g]; i <= last; i++) emit(line[i])
          continue
        }
        if (!(g in gkept) && !(g in noted)) continue
        emit(line[head[g]])
        emit("")
        started = 0; run = 0; gap = 0; dropped = 0; prev = ""
        for (i = head[g] + 1; i <= last; i++) {
          if (kind[i] == "separator") { run++; continue }
          if (run > gap) gap = run
          run = 0
          if (kind[i] == "entry" && !keep[ent[i]]) { dropped = 1; continue }
          if (started && gap == 0 && dropped && prev == "note" && kind[i] == "entry") gap = 1
          if (started) for (; gap > 0; gap--) emit("")
          gap = 0; dropped = 0; started = 1; prev = kind[i]
          emit(line[i])
        }
        if (run > gap) gap = run
        for (; gap > 0; gap--) emit("")
      }
      for (b = 1; b <= o && blank(out[b]); b++) ;
      while (o > b && blank(out[o])) o--
      printf "%d %d\n", entries - kept, entries
      for (i = b; i <= o; i++) print out[i]
    }'
}

# The body of the section under heading $1 (`## [X.Y.Z]` or `## [Unreleased]`),
# rendered in format $2 with the selection applied, into RENDERED: the heading and
# the link block excluded, leading and trailing blank lines trimmed, no title.
#   plain: de-Markdowned for a plain-text git tag message: ** and backticks
#     dropped, ### Group -> Group:, single * / _ and the wrapping left alone.
#     This is the text that lands in git history.
#   markdown: the section as authored, for the GitHub release body; GFM renders
#     it, and inline code keeps @tokens (e.g. `@import`, `@v0`) from autolinking
#     as bogus @mentions.
# The closing paragraph of a selection is set behind the plain step, so that the
# rest URL reaches the plain text byte for byte.
render_section() {
  local heading="$1" format="$2" body offset selected left=0 total=0 closing
  body="$(awk -v h="$heading" 'index($0, h) == 1 {grab=1; next} /^## /{grab=0} /^\[[^]]+\]: /{grab=0} grab' "$CHANGELOG")"
  if [ "$SELECTING" = true ]; then
    offset="$(awk -v h="$heading" 'index($0, h) == 1 {print NR; exit}' "$CHANGELOG")"
    { selected="$(printf '%s\n' "$body" | select_entries "$offset" 2>&3)"; } 3>&1
    read -r left total <<<"${selected%%$'\n'*}"
    body=""
    [[ "$selected" != *$'\n'* ]] || body="${selected#*$'\n'}"
  fi
  if [ "$format" = plain ]; then
    body="$(printf '%s\n' "$body" | sed -E 's/`//g; s/\*\*//g; s/^### (.+)/\1:/')"
  fi
  RENDERED="$(printf '%s\n' "$body" | awk 'NF && !first {first=NR} NF{last=NR} {line[NR]=$0} END{for (i = first; i <= last; i++) print line[i]}')"
  if [ "$left" -gt 0 ]; then
    if [ "$format" = plain ]; then
      closing="These notes leave out $left of $total entries; the changelog holds every entry: $SEL_URL"
    else
      closing="These notes leave out $left of $total entries; [the changelog]($SEL_URL) holds every entry."
    fi
    if [ -n "$RENDERED" ]; then
      RENDERED="$RENDERED"$'\n\n'"$closing"
    else
      RENDERED="$closing"
    fi
  fi
}

# The number of characters of $1 into CHARS, counted as Unicode code points
# under the C.UTF-8 locale (as `wc -m` counts them), not as bytes. Where the
# runner has no C.UTF-8 locale, bash counts bytes, which is never less, and says so.
count_chars() {
  local LC_ALL=C.UTF-8 probe=$'\xc3\xa4'
  if [ "${#probe}" -ne 1 ]; then
    echo "::warning::no C.UTF-8 locale on this runner; the size is counted in bytes, which is at least the number of characters"
  fi
  CHARS="${#1}"
}

# SemVer precedence (semver_gt from _lib) decides order; the numeric components
# feed the breaking-bump rule (a prerelease suffix on a component is ignored there).
ver_part() {
  local part
  part="$(printf '%s' "$1" | cut -d. -f"$2" | grep -o '^[0-9]*' || true)"
  printf '%s' "${part:-0}"
}

case "${INPUT_MODE:-}" in
  check)
    validate_selection
    LIMIT="${INPUT_NOTES_LIMIT:-}"
    if [ -n "$LIMIT" ] && ! [[ "$LIMIT" =~ ^[1-9][0-9]{0,8}$ ]]; then
      echo "::error::notes-limit must be a number of characters, a positive whole number of at most nine digits, written without a leading zero (got '$LIMIT')"
      exit 1
    fi
    if ! grep -q '^## \[Unreleased\]' "$CHANGELOG"; then
      echo "✓ no [Unreleased] section in $CHANGELOG; nothing to check"
      exit 0
    fi
    BODY="$(unreleased_body)"
    if [ -z "$(printf '%s' "$BODY" | tr -d '[:space:]')" ]; then
      echo "✓ [Unreleased] is empty; nothing to check"
      exit 0
    fi
    HOLDS_NOTHING=false
    if [ "$SELECTING" = true ] || [ -n "$LIMIT" ]; then
      # [Unreleased] rendered as notes mode writes the release body (markdown, the
      # selection applied); under a selection, a line the selection cannot classify
      # fails here with notes' exit status and message, and a rendering that holds
      # nothing is no failure: one line says so, and the version rules below decide.
      render_section "## [Unreleased]" markdown
      if [ "$SELECTING" = true ] && [ -z "$(printf '%s' "$RENDERED" | tr -d '[:space:]')" ]; then
        HOLDS_NOTHING=true
        echo "✓ [Unreleased] holds nothing that a release body carries under the selection of notes-full-groups and notes-full-marker"
      fi
    fi
    if [ -n "$LIMIT" ]; then
      # The bound: the rendering with its trailing newline, counted in characters.
      count_chars "$RENDERED"$'\n'
      SHAPE="whole"
      [ "$SELECTING" = false ] || SHAPE="under the selection of notes-full-groups and notes-full-marker"
      if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        # shellcheck disable=SC2016  # the backticks are Markdown, not a subshell
        printf 'The release body of `[Unreleased]`, rendered %s, holds %d characters; notes-limit is %d.\n' \
          "$SHAPE" "$CHARS" "$LIMIT" >> "$GITHUB_STEP_SUMMARY"
      fi
      if [ "$CHARS" -gt "$LIMIT" ]; then
        echo "::error::the release body of [Unreleased], rendered $SHAPE, holds $CHARS characters, more than notes-limit ($LIMIT); shorten entries, or carry less of the section with notes-full-groups and notes-full-marker"
        exit 1
      fi
      echo "✓ the release body of [Unreleased], rendered $SHAPE, holds $CHARS characters, within notes-limit ($LIMIT)"
    elif [ "$SELECTING" = true ] && [ "$HOLDS_NOTHING" = false ]; then
      echo "✓ the release body of [Unreleased] renders under the selection of notes-full-groups and notes-full-marker; without notes-limit its size is not bounded"
    fi
    if [ -z "$VERSION" ]; then
      # No crate and no version input: the bump rule needs the next version,
      # which only exists at dispatch time here. Check what the changelog
      # itself declares instead: the newest released section must be tagged
      # (a warning when not: a cut may be in flight before its merge-back).
      resolve_changelog_version "$CHANGELOG"
      if [ -z "$CHANGELOG_LATEST" ]; then
        echo "✓ [Unreleased] carries entries and nothing is released yet; the version arrives at cut time"
      elif [ -n "$(git tag -l "v${CHANGELOG_LATEST}" 2>/dev/null)" ]; then
        echo "✓ [Unreleased] carries entries and the newest released section (v${CHANGELOG_LATEST}) is tagged; the version arrives at cut time"
      else
        echo "::warning::the newest released section (${CHANGELOG_LATEST}) has no v${CHANGELOG_LATEST} tag; a release may be in flight, or was never finished"
      fi
      exit 0
    fi
    if ! semver_valid "$VERSION"; then
      echo "::error::the declared version ($VERSION) is not a MAJOR.MINOR.PATCH[-prerelease] version"
      exit 1
    fi
    BASE="${INPUT_BASELINE_VERSION:-}"
    if [ -z "$BASE" ]; then
      # The greatest release tag by SemVer precedence, pre-release tags included:
      # a v1.0.0 final outranks its v1.0.0-rcN candidates, unlike `sort -V`.
      # Candidate markers (vX.Y.Z-rcN) reserve nothing: a stable version is
      # measured against released tags only, a release-candidate version also
      # against earlier candidates of any release.
      STABLE_VERSION=true
      [ -z "$(semver_prerelease "$VERSION")" ] || STABLE_VERSION=false
      for TAG in $(git tag -l 'v*' 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$' || true); do
        TAG="${TAG#v}"
        if [ "$STABLE_VERSION" = true ] && [[ "$TAG" =~ -rc[0-9]+$ ]]; then
          continue
        fi
        if [ -z "$BASE" ] || semver_gt "$TAG" "$BASE"; then
          BASE="$TAG"
        fi
      done
    fi
    if [ -z "$BASE" ]; then
      BASE="0.0.0"
      echo "::notice::no baseline-version input and no release tag in the checkout; using 0.0.0"
    fi
    if ! semver_gt "$VERSION" "$BASE"; then
      echo "::error::[Unreleased] carries entries, but the crate version ($VERSION) does not exceed the last release ($BASE); bump the version in Cargo.toml"
      exit 1
    fi
    # A release-candidate version is for stabilizing exactly that release: feature
    # content resets the version out of rc-space.
    if [ -n "$(semver_prerelease "$VERSION")" ]; then
      if printf '%s' "$BODY" | grep -Eq '^### (Added|Removed)|\*\*Breaking'; then
        echo "::error::the crate version ($VERSION) is a pre-release, but [Unreleased] carries feature content (### Added, ### Removed, or a **Breaking entry); feature work resets the version to the next regular release"
        exit 1
      fi
    fi
    if printf '%s' "$BODY" | grep -q '\*\*Breaking'; then
      base_major="$(ver_part "$BASE" 1)"; base_minor="$(ver_part "$BASE" 2)"
      major="$(ver_part "$VERSION" 1)"; minor="$(ver_part "$VERSION" 2)"
      bumped=false
      if [ "$major" -gt "$base_major" ]; then
        bumped=true
      elif [ "$major" -eq "$base_major" ] && [ "$major" -eq 0 ] && [ "$minor" -gt "$base_minor" ]; then
        bumped=true
      fi
      if [ "$bumped" != "true" ]; then
        echo "::error::[Unreleased] marks a breaking change; $VERSION over $BASE needs at least a minor bump (0.x) or a major bump (1.x and up)"
        exit 1
      fi
    fi
    echo "✓ changelog and version are coherent ($VERSION over $BASE)"
    ;;

  cut)
    if [ -z "$VERSION" ]; then
      echo "::error::cut needs a version: none given and no Cargo.toml declares one"
      exit 1
    fi
    HEADINGS="$(grep -c '^## \[Unreleased\]' "$CHANGELOG" || true)"
    if [ "$HEADINGS" -eq 0 ]; then
      echo "::error::no [Unreleased] section to cut in $CHANGELOG"
      exit 1
    fi
    if [ "$HEADINGS" -ne 1 ]; then
      echo "::error::$CHANGELOG carries $HEADINGS [Unreleased] headings; expected exactly one"
      exit 1
    fi
    BODY="$(unreleased_body)"
    if [ -z "$(printf '%s' "$BODY" | tr -d '[:space:]')" ]; then
      echo "::error::[Unreleased] is empty; nothing to release"
      exit 1
    fi
    if grep -q "^## \[$VERSION\]" "$CHANGELOG"; then
      echo "::error::$CHANGELOG already carries a [$VERSION] section"
      exit 1
    fi
    DATE="${INPUT_DATE:-$(date -u +%F)}"
    sed -i "s|^## \[Unreleased\].*|## [$VERSION] - $DATE|" "$CHANGELOG"
    # Link block: the [Unreleased] compare link becomes the released one.
    if grep -qE '^\[Unreleased\]: ' "$CHANGELOG"; then
      LINK="$(grep -E '^\[Unreleased\]: ' "$CHANGELOG" | head -n1)"
      if [[ "$LINK" =~ ^\[Unreleased\]:\ (.*)/compare/(.*)\.\.\.HEAD$ ]]; then
        base="${BASH_REMATCH[1]}"
        prev="${BASH_REMATCH[2]}"
        sed -i "s|^\[Unreleased\]: .*|[$VERSION]: $base/compare/$prev...v$VERSION|" "$CHANGELOG"
      else
        echo "::error::the [Unreleased] link is not a .../compare/<prev>...HEAD URL; fix or drop it"
        exit 1
      fi
    else
      echo "::notice::no [Unreleased] link line; only the heading was rewritten"
    fi
    if [ -n "${GITHUB_ENV:-}" ]; then
      echo "CHANGELOG_VERSION=$VERSION" >> "$GITHUB_ENV"
    fi
    echo "✓ cut [$VERSION] - $DATE from [Unreleased]"
    ;;

  notes)
    if [ -z "$VERSION" ]; then
      # The newest released section is what a release branch renders.
      resolve_changelog_version "$CHANGELOG"
      VERSION="$CHANGELOG_LATEST"
      if [ -z "$VERSION" ]; then
        echo "::error::notes needs a version: none given, no Cargo.toml, and no released section"
        exit 1
      fi
    fi
    OUT="${INPUT_OUT:-release-notes.md}"
    if ! grep -q "^## \[$VERSION\]" "$CHANGELOG"; then
      echo "::error::no [$VERSION] section in $CHANGELOG"
      exit 1
    fi
    validate_selection
    # Two renderings, selected by INPUT_FORMAT; render_section describes both.
    FORMAT="${INPUT_FORMAT:-plain}"
    case "$FORMAT" in
      markdown | plain) ;;
      *) echo "::error::notes format must be 'markdown' or 'plain' (got '$FORMAT')"; exit 1 ;;
    esac
    render_section "## [$VERSION]" "$FORMAT"
    SECTION="$RENDERED"
    if [ -z "$(printf '%s' "$SECTION" | tr -d '[:space:]')" ]; then
      echo "::error::rendered notes for $VERSION are empty"
      exit 1
    fi
    # A title leads as the first line (the git tag subject) for the plain render,
    # then a blank line, then the section. The GitHub release body (markdown) shows
    # its title separately, so it omits the line rather than repeat the release name.
    if [ -n "${INPUT_TITLE:-}" ] && [ "$FORMAT" = plain ]; then
      printf '%s\n\n%s\n' "$INPUT_TITLE" "$SECTION" > "$OUT"
    else
      printf '%s\n' "$SECTION" > "$OUT"
    fi
    echo "::group::rendered notes → $OUT"
    cat "$OUT"
    echo "::endgroup::"
    ;;

  *)
    echo "::error::mode must be 'check', 'cut', or 'notes' (got '${INPUT_MODE:-}')"
    exit 1
    ;;
esac
