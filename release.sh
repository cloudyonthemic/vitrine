#!/bin/sh
# Makes a release in build/release, signed with the keys from keys.sh.
#
#   ./release.sh            Vitrine.dmg, its fingerprint, the list of versions that the app reads, and the notes
#   ./release.sh publish    puts what the first command made on GitHub, which offers it to everyone
#
# The version is in assets/Info.plist, and the notes are that version's part of CHANGELOG.md. It isn't signed
# with an Apple developer account, so macOS blocks the first launch of a new install until the user allows it.
set -eu
cd "$(dirname "$0")"

out=build/release
plist() { /usr/libexec/PlistBuddy -c "Print $1" assets/Info.plist; }
version=$(plist CFBundleShortVersionString)
page=https://github.com/cloudyonthemic/vitrine/releases
sparkle=build/sparkle-2.11.1

if [ "${1:-}" = publish ]; then
    [ "$(git branch --show-current)" = main ] && [ -z "$(git status --porcelain)" ] || { echo "Publish from main, with everything committed." >&2; exit 1; }
    git fetch -q origin main
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main isn't the same on GitHub." >&2; exit 1; }
    [ "$(cat "$out/made-from")" = "$(git rev-parse HEAD)" ] || { echo "build/release was made from another commit. Run ./release.sh again." >&2; exit 1; }
    grep -q "<sparkle:shortVersionString>$version<" "$out/appcast.xml"
    (cd "$out" && shasum -a 256 -c Vitrine.dmg.sha256)
    # The app reads the newest release's appcast.xml, so a release without one would stop updates.
    gh release create "v$version" "$out/Vitrine.dmg" "$out/Vitrine.dmg.sha256" "$out/appcast.xml" --target "$(git rev-parse HEAD)" --title "Vitrine $version" --notes-file "$out/notes.md"
    exit
fi

rm -rf "$out"
mkdir -p "$out/disk"
awk -v v="## $version " 'index($0, v) == 1 { on = 1; next } /^## / { on = 0 } on' CHANGELOG.md > "$out/changes.md"
grep -q '^- ' "$out/changes.md" || { echo "CHANGELOG.md says nothing about $version." >&2; exit 1; }
[ "$(./keys.sh public)" = "$(plist SUPublicEDKey)" ] || { echo "The update key isn't the one in assets/Info.plist." >&2; exit 1; }

./keys.sh unlock
SIGN_ID=$(./keys.sh identity) SIGN_KEYCHAIN=$(./keys.sh chain) OUT="$out/disk" ./build.sh
codesign --verify --strict --deep "$out/disk/Vitrine.app"
# dmgbuild arranges the window without opening Finder.
tools=build/tools
[ -x "$tools/bin/dmgbuild" ] || { /usr/bin/python3 -m venv "$tools"; "$tools/bin/pip" -q install dmgbuild==1.6.5; }
"$tools/bin/dmgbuild" -s assets/disk.settings.py -D app="$out/disk/Vitrine.app" Vitrine "$out/Vitrine.dmg" >/dev/null
rm -rf "$out/disk"
(cd "$out" && shasum -a 256 Vitrine.dmg | tee Vitrine.dmg.sha256)

# The list has only the newest version. Its signature is checked too, so that nobody else can change it.
signed=$(./keys.sh update | "$sparkle/bin/sign_update" --ed-key-file - "$out/Vitrine.dmg")
{
    cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>Vitrine</title>
<item>
<title>$version</title>
<pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
<link>$page/tag/v$version</link>
<sparkle:version>$(plist CFBundleVersion)</sparkle:version>
<sparkle:shortVersionString>$version</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>$(plist LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
<description sparkle:format="plain-text"><![CDATA[
$(grep '^- ' "$out/changes.md" | sed 's/\*\*//g')
]]></description>
<enclosure url="${UPDATE_FROM:-$page/download/v$version}/Vitrine.dmg" $signed type="application/octet-stream"/>
</item>
</channel>
</rss>
XML
} > "$out/appcast.xml"
./keys.sh update | "$sparkle/bin/sign_update" --ed-key-file - "$out/appcast.xml"
./keys.sh update | "$sparkle/bin/sign_update" --verify --ed-key-file - "$out/appcast.xml"

{
    cat "$out/changes.md"
    cat <<MD

## Install

**[Download Vitrine.dmg]($page/download/v$version/Vitrine.dmg)** and drag Vitrine to Applications. You need Apple silicon and macOS 26 or later. macOS blocks the first launch, because Vitrine doesn't have a paid Apple Developer ID: [here's how to open it](https://cloudyonthemic.github.io/vitrine/docs/install/).

If you have version 0.3 or later, choose **Check for Updates…** in Vitrine instead.
MD
} > "$out/notes.md"
rm "$out/changes.md"
git rev-parse HEAD > "$out/made-from"
echo "Made Vitrine $version in $out. ./release.sh publish puts it on GitHub."
