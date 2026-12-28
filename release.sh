#!/bin/sh
# Makes the download, a disk image in build/release. It isn't signed with an Apple developer account,
# so macOS blocks the first launch until the user allows it. The README says how.
set -eu
cd "$(dirname "$0")"

out=build/release
rm -rf "$out"
mkdir -p "$out/disk"
SIGN_ID=- OUT="$out/disk" ./build.sh
codesign --verify --strict --deep "$out/disk/Vitrine.app"
# dmgbuild arranges the window without opening Finder.
tools=build/tools
[ -x "$tools/bin/dmgbuild" ] || { /usr/bin/python3 -m venv "$tools"; "$tools/bin/pip" -q install dmgbuild==1.6.5; }
"$tools/bin/dmgbuild" -s assets/disk.settings.py -D app="$out/disk/Vitrine.app" Vitrine "$out/Vitrine.dmg" >/dev/null
rm -rf "$out/disk"
(cd "$out" && shasum -a 256 "Vitrine.dmg" | tee "Vitrine.dmg.sha256")
