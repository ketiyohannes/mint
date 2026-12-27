#!/bin/sh
# Writes the update feed of the native app (`latest-native-mac.yml`) to stdout, in the shape
# electron-builder publishes and `mint.platform.parse_feed` reads: the version, the zip with its
# base64 SHA-512 and size, and optional release notes as a block scalar.
#
#   scripts/feed.sh ZIP VERSION [NOTES_FILE]
#
# The zip's file name is the feed's `url`: the updater fetches it from the same GitHub release
# (or from beside a feed chosen with MINT_UPDATE_FEED), and picks it by the `-arm64.` or `-x64.`
# in its name.
set -eu

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: scripts/feed.sh ZIP VERSION [NOTES_FILE]" >&2
  exit 2
fi
zip="$1"
version="$2"
notes="${3:-}"

if [ ! -f "$zip" ]; then
  echo "feed.sh: no zip at $zip" >&2
  exit 1
fi
case "$zip" in
  *.zip) ;;
  *) echo "feed.sh: $zip is not a .zip" >&2; exit 1 ;;
esac
if [ -n "$notes" ] && [ ! -f "$notes" ]; then
  echo "feed.sh: no notes file at $notes" >&2
  exit 1
fi

name=$(basename "$zip")
sha512=$(/usr/bin/openssl dgst -sha512 -binary "$zip" | /usr/bin/base64 | tr -d '\n')
size=$(wc -c < "$zip" | tr -d ' ')
date=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)

printf 'version: %s\n' "$version"
printf 'files:\n'
printf '  - url: %s\n' "$name"
printf '    sha512: %s\n' "$sha512"
printf '    size: %s\n' "$size"
printf 'path: %s\n' "$name"
printf 'sha512: %s\n' "$sha512"
printf "releaseDate: '%s'\n" "$date"
if [ -n "$notes" ] && [ -s "$notes" ]; then
  printf 'releaseNotes: |\n'
  # Every line indented, blank ones left empty, so the block ends only at the end of the file.
  sed -e 's/\r$//' -e 's/^\(.\)/  \1/' "$notes"
  # A notes file without a final newline still ends its last line.
  [ -z "$(tail -c 1 "$notes")" ] || printf '\n'
fi
