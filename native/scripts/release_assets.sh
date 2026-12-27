#!/bin/sh
# Writes the release files for a built, signed `mint-blood-alpha.app` into OUT_DIR, as the Electron
# app's release ships a dmg and a zip, and checks each one the way it will be used.
#
#   scripts/release_assets.sh APP VERSION ARCH OUT_DIR [NOTES_FILE]
#
#   mint-blood-alpha-<version>-mac-<arch>.zip  the bundle at the top of the zip, made with ditto;
#                                              what the native updater downloads.
#   latest-native-mac.yml                      the update feed for that zip (scripts/feed.sh).
#   mint-blood-alpha-<version>-mac-<arch>.dmg  the bundle beside a link to /Applications, for a
#                                              first install by dragging. The updater never reads it.
#
# scripts/bundle.sh --release calls it. The dmg check attaches the image without browsing it, so
# no Finder window opens.
set -eu

if [ "$#" -lt 4 ] || [ "$#" -gt 5 ]; then
  echo "usage: scripts/release_assets.sh APP VERSION ARCH OUT_DIR [NOTES_FILE]" >&2
  exit 2
fi
app="$1"
version="$2"
arch="$3"
rel="$4"
notes="${5:-}"

here=$(cd "$(dirname "$0")" && pwd)
die() { printf 'release_assets: %s\n' "$*" >&2; exit 1; }
step() { printf 'bundle: %s\n' "$*"; }

name=mint-blood-alpha.app
[ "$(basename "$app")" = "$name" ] || die "$app is not $name: the updater installs that name"
[ -d "$app" ] || die "no app at $app"
case "$arch" in
  arm64 | x64) ;;
  *) die "unknown architecture $arch" ;;
esac
app=$(cd "$app" && pwd)
parent=$(dirname "$app")
mkdir -p "$rel"
rel=$(cd "$rel" && pwd)
base="$rel/mint-blood-alpha-$version-mac-$arch"
zip="$base.zip"
dmg="$base.dmg"

# A bundle holding a version other than VERSION would make the feed lie about what it serves.
check_bundle() {
  found=$(plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist")
  [ "$found" = "$version" ] || die "$2 holds version $found, expected $version"
  codesign --verify --deep --strict "$1" || die "the signature of $2 is broken"
}

work=$(mktemp -d -t mint-release)
mounted=""
cleanup() {
  if [ -n "$mounted" ]; then
    hdiutil detach -quiet -force "$mounted" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

check_bundle "$app" "$app"

step "writing $zip"
rm -f "$zip"
# ditto keeps the signature's extended layout intact, and the updater unpacks with ditto too.
(cd "$parent" && ditto -c -k --sequesterRsrc --keepParent "$name" "$zip")
if [ -n "$notes" ]; then
  sh "$here/feed.sh" "$zip" "$version" "$notes" > "$rel/latest-native-mac.yml"
else
  sh "$here/feed.sh" "$zip" "$version" > "$rel/latest-native-mac.yml"
fi

# What `mint.platform.stage_update` checks after a download: the zip holds mint-blood-alpha.app at its top,
# with this version, and the signature holds.
step "checking the zip as the updater will"
ditto -x -k "$zip" "$work/unpacked"
check_bundle "$work/unpacked/$name" "the zipped bundle"

step "writing $dmg"
# The layout electron-builder gives the Electron app's dmg: the app and a link to drop it on.
stage="$work/dmg"
mkdir -p "$stage"
ditto "$app" "$stage/$name"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "mint-blood-alpha $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"

step "checking the dmg"
mounted="$work/mount"
mkdir -p "$mounted"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mounted" "$dmg"
check_bundle "$mounted/$name" "the dmg's bundle"
[ "$(readlink "$mounted/Applications")" = /Applications ] || die "the dmg has no link to /Applications"
hdiutil detach -quiet "$mounted"
mounted=""

step "feed $rel/latest-native-mac.yml"
