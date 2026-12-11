#!/usr/bin/env bash
# Exercise the updater offline with real jq and a mock gh executable.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
updater="$script_dir/update-releases.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/bin"

export PATH="$work/bin:$PATH" GH_TOKEN=offline-test
export README="$work/Profile README.md" MOCK_DATA="$work/data.json"
export MOCK_LOG="$work/calls" MOCK_FAIL='' MOCK_EMPTY=0

# Each repository maps to its release pages, newest release first.
jq -n '
  def release($name; $tag; $date): {
    draft: false, prerelease: false, tag_name: $tag,
    published_at: ($date + "T12:00:00Z"),
    html_url: ("https://example.test/" + $name + "/" + $tag)
  };
  {
    newest: [[
      (release("newest"; "v3.0.0"; "2025-06-01") | .draft = true),
      (release("newest"; "v3.0.0-rc.1"; "2025-05-01") | .prerelease = true),
      release("newest"; "v2.1.0"; "2025-04-01"),
      release("newest"; "v2.0.0"; "2025-01-01")
    ]],
    paged: [
      [range(100) | release("paged"; "v2.0.0-rc.\(.)"; "2025-02-01") | .prerelease = true],
      [release("paged"; "v1.9.0"; "2024-12-01")]
    ],
    ticks: [[release("ticks"; "v2``rc(1)"; "2025-02-15")]],
    literal: [[release("literal"; "v1<!--release"; "2025-02-10")]],
    fullstable: [
      [release("fullstable"; "v5.0.0"; "2025-03-15")]
        + [range(99) | release("fullstable"; "v5.0.0-rc.\(.)"; "2025-03-01") | .prerelease = true],
      [release("fullstable"; "v4.0.0"; "2025-01-15")]
    ],
    none: [[]],
    drafts: [[(release("drafts"; "v1.0.0"; "2025-02-01") | .draft = true)]]
  }
' > "$MOCK_DATA"

# The mock serves one page for each request, as the releases API does.
cat > "$work/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MOCK_LOG"
[[ $# == 4 && "$1" == api && "$3" == --jq ]] || exit 64
endpoint="$2"
filter="$4"
[[ "$endpoint" != "$MOCK_FAIL" ]] || exit 1
case "$endpoint" in
  repos/fixture/*/releases\?per_page=100\&page=*)
    name="${endpoint#repos/fixture/}"
    name="${name%%/*}"
    page="${endpoint##*page=}"
    if [[ "$MOCK_EMPTY" == 1 ]]; then
      printf '[]\n'
    else
      jq -e --arg name "$name" --argjson page "$page" \
        '(.[$name] // error("unexpected repository")) | .[$page - 1] // []' "$MOCK_DATA"
    fi
    ;;
  *) exit 64 ;;
esac | jq -r "$filter"
MOCK
chmod +x "$work/bin/gh"

cat > "$work/original" <<'README'
Profile introduction.

## Selected Projects

- **Newest** · <!-- release:fixture/newest -->stale<!-- /release -->
  Newest description.
- **Paged** · <!-- release:fixture/paged --><!-- /release --> trailing text
- **Ticks** · <!-- release:fixture/ticks -->x<!-- /release -->
  1. **Literal** · <!-- release:fixture/literal -->y<!-- /release -->
- **None** · <!-- release:fixture/none -->[`v9`](https://example.test/old) <sub>2020-01-01</sub><!-- /release -->
- **Drafts** <!-- release:fixture/drafts -->x<!-- /release -->
- **Full** · <!-- release:fixture/fullstable -->z<!-- /release -->

* * *

- **Newest again** · <!-- release:fixture/newest -->old<!-- /release -->

## Elsewhere

- A list item without a span.
README

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  cat "$work/output" >&2
  exit 1
}

run_updater() {
  "$updater" > "$work/output" 2>&1
}

expect_failure() {
  cp "$README" "$work/before"
  if run_updater; then fail "$1 unexpectedly succeeded"; fi
  cmp -s "$README" "$work/before" || fail "$1 changed the README"
}

cp "$work/original" "$README"
chmod 640 "$README"
: > "$MOCK_LOG"
run_updater || fail 'ordinary update'
cat > "$work/expected" <<'README'
Profile introduction.

## Selected Projects

- **Newest** · <!-- release:fixture/newest -->[`v2.1.0`](https://example.test/newest/v2.1.0) <sub>2025-04-01</sub><!-- /release -->
  Newest description.
- **Paged** · <!-- release:fixture/paged -->[`v1.9.0`](https://example.test/paged/v1.9.0) <sub>2024-12-01</sub><!-- /release --> trailing text
- **Ticks** · <!-- release:fixture/ticks -->[``` v2``rc(1) ```](https://example.test/ticks/v2``rc%281%29) <sub>2025-02-15</sub><!-- /release -->
  1. **Literal** · <!-- release:fixture/literal -->[`v1<!--release`](https://example.test/literal/v1%3C!--release) <sub>2025-02-10</sub><!-- /release -->
- **None** · <!-- release:fixture/none --><sub>unreleased</sub><!-- /release -->
- **Drafts** <!-- release:fixture/drafts --><sub>unreleased</sub><!-- /release -->
- **Full** · <!-- release:fixture/fullstable -->[`v5.0.0`](https://example.test/fullstable/v5.0.0) <sub>2025-03-15</sub><!-- /release -->

* * *

- **Newest again** · <!-- release:fixture/newest -->[`v2.1.0`](https://example.test/newest/v2.1.0) <sub>2025-04-01</sub><!-- /release -->

## Elsewhere

- A list item without a span.
README
cmp -s "$README" "$work/expected" || fail 'newest stable release in each span and surrounding text'
[[ "$(grep -c '^api ' "$MOCK_LOG")" == 8 ]] || fail 'one request for each page that a distinct repository needs'
! grep -q 'fullstable/releases?per_page=100&page=2' "$MOCK_LOG" || fail 'a full page with a stable release ends the search'
mode="$(stat -c '%a' "$README" 2>/dev/null || stat -f '%Lp' "$README")"
[[ "$mode" == 640 ]] || fail 'README mode preservation'
run_updater || fail 'second update'
cmp -s "$README" "$work/expected" || fail 'idempotence'

cp "$work/original" "$README"
MOCK_EMPTY=1 run_updater || fail 'empty release lists'
grep -q 'release:fixture/newest --><sub>unreleased</sub><!--' "$README" ||
  fail 'empty release lists read unreleased'

cp "$work/original" "$README"
for MOCK_FAIL in \
  'repos/fixture/newest/releases?per_page=100&page=1' \
  'repos/fixture/paged/releases?per_page=100&page=2'; do
  expect_failure "API failure at $MOCK_FAIL"
done
MOCK_FAIL=''

start='<!-- release:fixture/newest -->'
end='<!-- /release -->'
valid="- **Newest** · ${start}a${end}"
for marker_case in none missing-end missing-start two-spans reversed bad-name split-lines \
  loose-beside-valid project-without-span star-project-without-span ordered-project-without-span \
  bare-project-without-span nested-opener; do
  case "$marker_case" in
    none) printf 'No spans here.\n' ;;
    missing-end) printf '%s\n' "$valid" "- $start v1" ;;
    missing-start) printf '%s\n' "$valid" "- v1 $end" ;;
    two-spans) printf '%s\n' "- $start a$end $start b$end" ;;
    reversed) printf '%s\n' "$valid" "- $end a $start" ;;
    bad-name) printf '%s\n' "$valid" "- <!-- release:fixture -->a$end" ;;
    split-lines) printf '%s\n' "$valid" "- $start a" "$end" ;;
    loose-beside-valid) printf '%s\n' "$valid" '- <!--release:fixture/paged -->old<!--/release -->' ;;
    project-without-span) printf '%s\n' '## Selected Projects' '' "$valid" '- **Bare** project' ;;
    star-project-without-span) printf '%s\n' '## Selected Projects' '' "$valid" '* **Bare** project' ;;
    ordered-project-without-span) printf '%s\n' '## Selected Projects' '' "$valid" '  2) **Bare** project' ;;
    bare-project-without-span) printf '%s\n' '## Selected Projects' '' "$valid" '+' '  **Bare** project' ;;
    nested-opener) printf '%s\n' "- ${start}a ${start}b${end}" ;;
  esac > "$README"
  : > "$MOCK_LOG"
  expect_failure "$marker_case markers"
  [[ ! -s "$MOCK_LOG" ]] || fail "$marker_case markers reached gh"
done

printf 'PASS: span rendering, pagination, escaping, idempotence, mode, API errors and marker guards\n'
