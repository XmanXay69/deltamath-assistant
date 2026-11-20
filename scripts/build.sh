#!/bin/zsh
# Builds "DeltaMath Assistant.app" (the same setup as AutoWriter's build.sh). Run from anywhere:
#   scripts/build.sh            builds dist/DeltaMath Assistant.app
#   scripts/build.sh --install  installs it in /Applications, signed with your
#                               Apple Development certificate so the Screen
#                               Recording and Accessibility permissions survive updates
#   scripts/build.sh --dmg      makes dist/DeltaMathAssistant.dmg to share
#
# AutoWriter's folder must sit next to this one (../AutoWriter): the app is
# built with AutoWriter's own typing and window files.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f ../AutoWriter/App/Mac/Keyboard.swift ]; then
    echo "AutoWriter isn't next to this folder (../AutoWriter). DeltaMath Assistant is built with its files."
    exit 1
fi

VERSION=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)
NAME="DeltaMath Assistant"
APP="dist/$NAME.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister

# Extra copies of the app confuse macOS's permission check: a switch can end up
# recorded for a leftover build copy instead of the one in Applications. This
# makes macOS forget a copy and deletes it.
forget_copy() {
    if [ -d "$1" ]; then
        "$LSREGISTER" -u "$1" 2>/dev/null || true
        rm -rf "$1"
    fi
}

# XcodeGen makes the Xcode project from project.yml; xcodebuild compiles it.
xcodegen generate --quiet
mkdir -p build
if ! xcodebuild -project DeltaMathAssistant.xcodeproj -scheme DeltaMathAssistant -configuration Release \
        -derivedDataPath build -destination 'platform=macOS' build > build/build.log 2>&1; then
    grep -E "error:" build/build.log | sort -u || tail -30 build/build.log
    echo "Build failed (full log: build/build.log)"
    exit 1
fi
grep -E "warning:" build/build.log | grep -v "appintents" | sort -u || true
forget_copy "$PWD/$APP"
mkdir -p dist
ditto "build/Build/Products/Release/$NAME.app" "$APP"
forget_copy "$PWD/build/Build/Products/Release/$NAME.app"

if [ "${1:-}" = "--install" ]; then
    # Your free "Apple Development" certificate (from signing into Xcode) gives
    # every build the same identity, so you grant the permissions once. Its name
    # contains your Apple ID email, so these builds stay on your Mac.
    IDENTITY=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | awk '{print $2}' || true)
    if [ -n "$IDENTITY" ]; then
        codesign --force --deep --sign "$IDENTITY" "$APP"
    else
        echo "No Apple Development certificate found, so signing ad hoc."
        echo "You'll need to turn the permissions on again after each update."
        codesign --force --deep --sign - "$APP"
    fi
    codesign --verify --deep --strict "$APP"
    # Close the running copy (if there is one), then replace it.
    if pgrep -qf "$NAME.app/Contents/MacOS/$NAME"; then
        osascript -e "quit app \"$NAME\"" 2>/dev/null || true
        sleep 1
        pkill -f "$NAME.app/Contents/MacOS/$NAME" 2>/dev/null || true
    fi
    rm -rf "/Applications/$NAME.app"
    ditto "$APP" "/Applications/$NAME.app"
    forget_copy "$PWD/$APP"  # only the copy in Applications should exist
    "$LSREGISTER" -f "/Applications/$NAME.app"
    echo "Installed /Applications/$NAME.app ($VERSION)"
    exit 0
fi

# For sharing: "ad hoc" signing needs no certificate and holds no personal info.
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

if [ "${1:-}" = "--dmg" ]; then
    STAGE=$(mktemp -d)
    ditto "$APP" "$STAGE/$NAME.app"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO dist/DeltaMathAssistant.dmg > /dev/null
    rm -rf "$STAGE"
    echo "Built dist/DeltaMathAssistant.dmg ($VERSION)"
else
    echo "Built $APP ($VERSION)"
fi
