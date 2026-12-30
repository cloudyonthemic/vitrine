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

# Sparkle, which updates the app. The checksum is the one in its own Package.swift.
sparkle=build/sparkle-2.11.1
if [ ! -d "$sparkle" ]; then
    mkdir -p build
    curl -fsSL -o build/sparkle.zip https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip
    echo "a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628  build/sparkle.zip" | shasum -a 256 -c - >/dev/null
    rm -rf "$sparkle.part"
    ditto -x -k build/sparkle.zip "$sparkle.part"
    mv "$sparkle.part" "$sparkle"
    rm build/sparkle.zip
fi
kits=$sparkle/Sparkle.xcframework/macos-arm64_x86_64
updater=build/libVitrineUpdater.dylib
if [ ! -f "$updater" ] || [ engine/Updater/Updater.swift -nt "$updater" ]; then
    $swift -parse-as-library -emit-library -module-name VitrineUpdater -F "$kits" -framework Sparkle engine/Updater/Updater.swift \
        -Xlinker -install_name -Xlinker @rpath/libVitrineUpdater.dylib -Xlinker -rpath -Xlinker @loader_path -o "$updater"
fi

app=${OUT:-build}/Vitrine.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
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
cp "$updater" "$app/Contents/Frameworks/"
framework=$app/Contents/Frameworks/Sparkle.framework
rm -rf "$framework"
ditto --arch arm64 "$kits/Sparkle.framework" "$framework"
# These are only for sandboxed apps and for building against it.
for f in XPCServices Headers PrivateHeaders Modules; do rm -rf "$framework/$f" "$framework/Versions/B/$f"; done
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle licence.txt"

# macOS ties the Screen Recording permission to the signature. A development certificate keeps it
# across rebuilds; with ad-hoc signing (-) it has to be allowed again each time.
id=${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')}
sign() { codesign --force --options runtime --sign "${id:--}" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$@"; }
# From the inside out, as each signature covers what it holds.
sign "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" "$app/Contents/Frameworks/libVitrineUpdater.dylib"
sign --entitlements assets/Vitrine.entitlements "$app"
echo "Built $app"
