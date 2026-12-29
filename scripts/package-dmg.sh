#!/bin/bash
# Package the already tested Release app, without modifying or re-signing it.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-.build/Build/Products/Release/SenseArc.app}"
helper=Contents/Helpers/SenseArcFan
out="$PWD/.build/release"

if [[ ! -x "$app/Contents/MacOS/SenseArc" || ! -x "$app/$helper" ]]; then
    echo "Build the Release app first or pass the path to SenseArc.app." >&2
    exit 1
fi
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.desktop.StorageWidget ]]
codesign --verify --deep --strict --all-architectures "$app"
mkdir -p "$out"
work=$(mktemp -d "$out/staging.XXXXXXXX")
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        hdiutil detach "$work/volume" -quiet || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT

mkdir "$work/files" "$work/volume"
ditto "$app" "$work/files/SenseArc.app"
ln -s /Applications "$work/files/Applications"
hdiutil create -quiet -volname SenseArc -fs HFS+ -format UDZO \
    -srcfolder "$work/files" "$work/SenseArc.dmg"
hdiutil verify -quiet "$work/SenseArc.dmg"
hdiutil attach -quiet -nobrowse -noautoopen -readonly \
    -mountpoint "$work/volume" "$work/SenseArc.dmg"
mounted=true
copy="$work/volume/SenseArc.app"
[[ "$(readlink "$work/volume/Applications")" == /Applications ]]
codesign --verify --deep --strict --all-architectures "$copy"
cmp "$app/Contents/MacOS/SenseArc" "$copy/Contents/MacOS/SenseArc"
cmp "$app/$helper" "$copy/$helper"
hdiutil detach -quiet "$work/volume"
mounted=false
mv "$work/SenseArc.dmg" "$out/SenseArc.dmg"
(cd "$out" && shasum -a 256 SenseArc.dmg > SenseArc.dmg.sha256 && shasum -a 256 -c SenseArc.dmg.sha256)
echo "$out/SenseArc.dmg"
