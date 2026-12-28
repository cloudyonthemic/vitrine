#!/bin/sh
# Builds build/Vitrine.app. Needs Blood 0.0.25 and Xcode 26 or newer.
#
#   ./build.sh        the app
#   ./build.sh cli    build/vt, the engine as a command line tool
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.blood/bin:$PATH"
swift="xcrun swiftc -swift-version 5 -O -target arm64-apple-macos26.0"

if [ "${1:-}" = cli ]; then
    mkdir -p build
    $swift engine/Sources/*.swift engine/cli/main.swift -o build/vt
    echo "Built build/vt"
    exit
fi

lib=app/vendor/lib/libVitrineKit.a
if [ ! -f "$lib" ] || [ -n "$(find engine/Sources -newer "$lib" -name '*.swift')" ]; then
    mkdir -p app/vendor/lib
    $swift -parse-as-library -static -emit-library -module-name VitrineKit engine/Sources/*.swift -o "$lib"
fi

# The interface library, which package.lock names. This only downloads it the first time.
blood pkg fetch

app=${OUT:-build}/Vitrine.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
blood build vitrine.main -o "$app/Contents/MacOS/vitrine"
cp assets/Info.plist "$app/Contents/Info.plist"
cp assets/art/*.png "$app/Contents/Resources/"
# The icon is a layered Icon Composer document, which macOS lights by itself.
icon=build/icon
if [ ! -f "$icon/Assets.car" ] || [ -n "$(find assets/AppIcon.icon -newer "$icon/Assets.car" -type f)" ]; then
    mkdir -p "$icon"
    xcrun actool assets/AppIcon.icon --compile "$icon" --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist "$icon/icon.plist" >/dev/null
fi
cp "$icon/Assets.car" "$icon/AppIcon.icns" "$app/Contents/Resources/"

# macOS ties the Screen Recording permission to the signature. A development certificate keeps it
# across rebuilds; with ad-hoc signing (-) it has to be allowed again each time.
id=${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')}
codesign --force --options runtime --entitlements assets/Vitrine.entitlements --sign "${id:--}" "$app"
echo "Built $app"
