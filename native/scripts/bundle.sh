#!/bin/sh
# Builds the native app into a self-contained, ad-hoc signed `out/mint-blood-alpha.app`, checks it the way the
# updater will, and with --release writes the release zip and its feed into `out/release/`.
#
#   scripts/bundle.sh [--release] [--notes FILE] [--skip-smoke]
#
#   --release      also write out/release/mint-blood-alpha-<version>-mac-<arch>.zip and
#                  out/release/latest-native-mac.yml (scripts/feed.sh), the two assets the
#                  native updater reads from a GitHub release.
#   --notes FILE   release notes (HTML, as GitHub releases write them) for the feed.
#   --skip-smoke   do not run `mint-blood-alpha.app/Contents/MacOS/mint --smoke`.
#
# The diagram sandbox needs its generated runtimes (`resources/diagram-sandbox/vendor` and
# `pyodide`): run `npm run prepare-runtimes` in the repository root first. The script never opens
# a window: the smoke run is headless.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
native=$(dirname "$here")
repo=$(dirname "$native")
out="$native/out"
app="$out/mint-blood-alpha.app"

release=0
notes=""
smoke=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    --release) release=1 ;;
    --notes) shift; notes="${1:?--notes needs a file}" ;;
    --skip-smoke) smoke=0 ;;
    -h | --help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "bundle.sh: unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
if [ -n "$notes" ]; then
  notes=$(cd "$(dirname "$notes")" && pwd)/$(basename "$notes")
fi

step() { printf 'bundle: %s\n' "$*"; }
die() { printf 'bundle: %s\n' "$*" >&2; exit 1; }

blood=$(command -v blood || true)
[ -n "$blood" ] || blood="$HOME/.blood/bin/blood"
[ -x "$blood" ] || die "the Blood toolchain is not installed (looked for blood on PATH and in ~/.blood/bin)"

# The version lives in platform/updater.blood; a unit test keeps package.blood in step with it.
version=$(sed -n 's/^pub const NATIVE_VERSION: str = "\(.*\)"$/\1/p' "$native/platform/updater.blood")
[ -n "$version" ] || die "NATIVE_VERSION not found in platform/updater.blood"
grep -q "version: \"$version\"" "$native/package.blood" || die "package.blood's version is not $version"

case "$(uname -m)" in
  x86_64) arch=x64 ;;
  *) arch=arm64 ;;
esac

sandbox="$repo/resources/diagram-sandbox"
for f in index.html runner.html runtime.js vendor/p5.min.js vendor/three.iife.js \
  pyodide/pyodide.js pyodide/pyodide.asm.mjs pyodide/pyodide.asm.wasm pyodide/python_stdlib.zip pyodide/pyodide-lock.json; do
  [ -f "$sandbox/$f" ] || die "resources/diagram-sandbox/$f is missing: run npm run prepare-runtimes in $repo"
done
icon="$repo/build/icon.icns"
[ -f "$icon" ] || die "build/icon.icns is missing"

step "building mint $version ($arch, release)"
stage="$out/bundle-stage"
rm -rf "$stage"
mkdir -p "$stage"
(cd "$native" && "$blood" build mint.main --release -o "$stage/mint") >/dev/null

# The deployment target the toolchain linked for, so the bundle never claims an older macOS.
minos=$(otool -l "$stage/mint" | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "minos" { print $2; exit }')
[ -n "$minos" ] || die "could not read the binary's minimum macOS version"

step "assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/fonts" "$app/Contents/Resources/diagram-sandbox"
mv "$stage/mint" "$app/Contents/MacOS/mint"
rm -rf "$stage"
sed -e "s/@VERSION@/$version/g" -e "s/@MINOS@/$minos/g" "$here/Info.plist.in" > "$app/Contents/Info.plist"
printf 'APPL????' > "$app/Contents/PkgInfo"
cp "$icon" "$app/Contents/Resources/mint.icns"
cp "$native"/assets/fonts/*.ttf "$native"/assets/fonts/LICENSE-*.txt "$app/Contents/Resources/fonts/"
# Everything the Electron app ships from the sandbox folder, generated runtimes included.
(cd "$sandbox" && find . -type f ! -name .DS_Store | cpio -pdm --quiet "$app/Contents/Resources/diagram-sandbox")
cp "$repo/LICENSE" "$app/Contents/Resources/LICENSE"
# A copy made with extended attributes (quarantine, Finder info) would not sign.
xattr -cr "$app"

step "checking Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null

step "signing (ad hoc)"
codesign --force --deep --sign - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"

if [ "$smoke" = 1 ]; then
  step "smoke run from outside the checkout"
  log=$(mktemp -t mint-bundle-smoke)
  # Another working directory, so resources can only be found through the bundle.
  if ! (cd "${TMPDIR:-/tmp}" && "$app/Contents/MacOS/mint" --smoke) > "$log" 2>&1; then
    cat "$log" >&2
    rm -f "$log"
    die "the smoke run failed"
  fi
  grep -q "^smoke: resources fonts $app/Contents/Resources/fonts " "$log" \
    || { cat "$log" >&2; rm -f "$log"; die "the smoke run did not find the fonts in the bundle"; }
  grep -q "sandbox $app/Contents/Resources/diagram-sandbox" "$log" \
    || { cat "$log" >&2; rm -f "$log"; die "the smoke run did not find the diagram sandbox in the bundle"; }
  tail -n 1 "$log" | grep -qx "smoke: ok" || { cat "$log" >&2; rm -f "$log"; die "the smoke run did not end with smoke: ok"; }
  grep "^smoke: resources" "$log"
  rm -f "$log"
fi

if [ "$release" = 1 ]; then
  rel="$out/release"
  zip="$rel/mint-blood-alpha-$version-mac-$arch.zip"
  step "writing $zip"
  rm -rf "$rel"
  mkdir -p "$rel"
  # ditto keeps the signature's extended layout intact, and the updater unpacks with ditto too.
  (cd "$out" && ditto -c -k --sequesterRsrc --keepParent mint-blood-alpha.app "$zip")
  if [ -n "$notes" ]; then
    sh "$here/feed.sh" "$zip" "$version" "$notes" > "$rel/latest-native-mac.yml"
  else
    sh "$here/feed.sh" "$zip" "$version" > "$rel/latest-native-mac.yml"
  fi

  # What `mint.platform.stage_update` checks after a download: the zip holds mint-blood-alpha.app at its top,
  # with this version, and the signature holds.
  step "checking the zip as the updater will"
  check=$(mktemp -d -t mint-bundle-zip)
  ditto -x -k "$zip" "$check/unpacked"
  found=$(plutil -extract CFBundleShortVersionString raw -o - "$check/unpacked/mint-blood-alpha.app/Contents/Info.plist")
  [ "$found" = "$version" ] || { rm -rf "$check"; die "the zip holds version $found, expected $version"; }
  codesign --verify --deep --strict "$check/unpacked/mint-blood-alpha.app" || { rm -rf "$check"; die "the zipped bundle's signature is broken"; }
  rm -rf "$check"
  step "feed $rel/latest-native-mac.yml"
fi

size=$(du -sh "$app" | cut -f1)
step "done: $app ($size)"
