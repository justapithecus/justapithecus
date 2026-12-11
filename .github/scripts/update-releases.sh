#!/usr/bin/env bash
# Fill each `<!-- release:OWNER/REPO -->...<!-- /release -->` span in README.md
# with that repository's newest release, leaving out drafts and prereleases;
# a repository without one reads "unreleased". Needs gh, jq and GH_TOKEN.
set -euo pipefail

readme="${README:-README.md}"

# A damaged marker or a project without a span must never reach the API or
# rewrite the profile.
if ! repos="$(awk '
  /^## / { projects = ($0 == "## Selected Projects") }
  {
    # A complete marker holds spaces, which no tag can, so complete markers
    # are counted across the whole line. A generated label may hold other
    # marker-like text, so loose markers are counted outside the span.
    line = $0
    starts = gsub(/<!-- release:/, "&", line)
    ends = gsub(/<!-- \/release -->/, "&", line)
    if (match(line, /<!-- release:[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+ -->/)) {
      close_at = index(line, "<!-- /release -->")
      if (close_at > RSTART + RLENGTH) line = substr(line, 1, RSTART + RLENGTH - 1) substr(line, close_at)
    }
    loose = gsub(/<!--[ \t]*\/?[ \t]*release/, "&", line)
    if (loose == 0) {
      rule = $0
      gsub(/[ \t]/, "", rule)
      item = (/^[ \t]*([-*+]|[0-9]+[.)])[ \t]/ || /^[ \t]*([-*+]|[0-9]+[.)])$/) && rule !~ /^(\*\*\*+|---+)$/
      if (projects && item) bad = 1
      next
    }
    if (loose != 2 || starts != 1 || ends != 1) { bad = 1; next }
    if (!match($0, /<!-- release:[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+ -->/)) { bad = 1; next }
    if (index($0, "<!-- /release -->") < RSTART + RLENGTH) { bad = 1; next }
    print substr($0, RSTART + 13, RLENGTH - 17)
    spans++
  }
  END { exit (bad || spans == 0) }
' "$readme")"; then
  printf 'expected one well-formed release span on each project line of %s\n' "$readme" >&2
  exit 1
fi
unique="$(printf '%s\n' "$repos" | sort -u)"
[ -n "$unique" ] || exit 1

work="$(mktemp -d)"
# A sibling temporary file keeps replacement atomic and preserves the mode.
temp_readme="$(mktemp "${readme}.tmp.XXXXXX")"
trap 'rm -rf -- "$work" "$temp_readme"' EXIT

while read -r repo; do
  # Releases arrive newest first, so pages are read only until one holds a
  # stable release. The backticks belong to jq, not the shell.
  page=1
  while :; do
    # shellcheck disable=SC2016
    result="$(gh api "repos/${repo}/releases?per_page=100&page=${page}" --jq '
      def code: ([scan("`+") | length] | max // 0) as $run | ("`" * ($run + 1)) as $fence
        | if $run > 0 then $fence + " " + . + " " + $fence else $fence + . + $fence end;
      def destination: gsub("\\("; "%28") | gsub("\\)"; "%29") | gsub("<"; "%3C") | gsub(">"; "%3E");
      "\(length)\t" + ([.[] | select((.draft or .prerelease) | not)
        | "[\(.tag_name | code)](\(.html_url | destination)) <sub>\(.published_at[0:10])</sub>"]
        | first // "")
    ')" || exit 1
    span="${result#*$'\t'}"
    if [ -n "$span" ] || [ "${result%%$'\t'*}" -lt 100 ]; then break; fi
    page=$((page + 1))
  done
  printf '%s\t%s\n' "$repo" "${span:-<sub>unreleased</sub>}"
done <<< "$unique" > "$work/spans"
[ -s "$work/spans" ] || exit 1

cp -p "$readme" "$temp_readme"
# Replace each span's contents, keeping both markers and the rest of the line.
awk -F'\t' '
  FNR == NR { span[$1] = $2; next }
  match($0, /<!-- release:[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+ -->/) {
    repo = substr($0, RSTART + 13, RLENGTH - 17)
    head = substr($0, 1, RSTART + RLENGTH - 1)
    tail = substr($0, index($0, "<!-- /release -->"))
    print head span[repo] tail
    next
  }
  { print }
' "$work/spans" "$readme" > "$temp_readme"
mv "$temp_readme" "$readme"
