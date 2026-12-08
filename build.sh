#!/bin/sh
# Builds KA3005P.app into build/ and installs it in /Applications.
# Needs only the Xcode Command Line Tools (xcode-select --install); no Xcode, no packages.
#
#   ./build.sh               build, install, relaunch if it was running
#   ./build.sh --no-install  build only (build/KA3005P.app)
#   ./build.sh --force       install even while the supply's output is on
#   ./build.sh --release     universal (Apple silicon + Intel) build, zipped for a GitHub release
set -e
cd "$(dirname "$0")"

VERSION=3.2.0
BUILD_NUMBER=26

INSTALL=1
FORCE=0
RELEASE=0
for arg in "$@"; do
    case "$arg" in
        --no-install) INSTALL=0 ;;
        --force) FORCE=1 ;;
        --release) RELEASE=1; INSTALL=0 ;;
        *) echo "usage: $0 [--no-install] [--force] [--release]" >&2; exit 2 ;;
    esac
done

APP=build/KA3005P.app
DEST=/Applications/KA3005P.app
mkdir -p build

# Icon: render once, then reuse until make_icon.swift changes.
if [ ! -f build/AppIcon.icns ] || [ Tools/make_icon.swift -nt build/AppIcon.icns ]; then
    swiftc -O Tools/make_icon.swift -o build/make_icon
    rm -rf build/AppIcon.iconset
    build/make_icon build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$RELEASE" = 1 ]; then
    for arch in arm64 x86_64; do
        swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" Sources/*.swift -o "build/KA3005P-$arch"
    done
    lipo -create build/KA3005P-arm64 build/KA3005P-x86_64 -output "$APP/Contents/MacOS/KA3005P"
else
    # The same minimum macOS as the release build, so a call that needs a newer macOS fails here too.
    swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$APP/Contents/MacOS/KA3005P"
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The CLI and MCP server ship inside the app, so "Add" in Settings › Integrations can point at them.
cp ka3005p.py ka3005p_mcp.py "$APP/Contents/Resources/"
# Shown by the standard About window.
cp Resources/Credits.html "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>KA3005P</string>
    <key>CFBundleIdentifier</key><string>be.vmat.ka3005p</string>
    <key>CFBundleName</key><string>KA3005P</string>
    <key>CFBundleDisplayName</key><string>KA3005P</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>KA3005P recording or log</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.comma-separated-values-text</string></array>
        </dict>
    </array>
</dict>
</plist>
EOF

codesign --force -s - "$APP"
echo "Built $APP"

if [ "$RELEASE" = 1 ]; then
    ZIP="build/KA3005P-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"  # ditto keeps the signature intact
    echo "Release archive $ZIP ($(lipo -archs "$APP/Contents/MacOS/KA3005P"))"
    exit 0
fi

[ "$INSTALL" = 1 ] || exit 0

RUNNING=0
if pgrep -xq KA3005P; then
    RUNNING=1
    # Quitting the app leaves the supply's output as it is, but its soft limits and
    # cut-offs stop watching it until the new app is up. Don't do that unannounced.
    STATUS=$(curl -s --max-time 2 "http://127.0.0.1:${KA3005P_API_PORT:-53005}/status" || true)
    # In demo mode the output is a simulated one: nothing real to leave unwatched.
    if [ "$FORCE" = 0 ] && printf '%s' "$STATUS" | grep -q '"output" *: *true' &&
        ! printf '%s' "$STATUS" | grep -q '"demo" *: *true'; then
        echo "Not installed: KA3005P is running and the supply's output is ON." >&2
        echo "Turn the output off and run ./build.sh again, or use --force." >&2
        exit 1
    fi
    osascript -e 'quit app "KA3005P"'
    while pgrep -xq KA3005P; do sleep 0.2; done
fi

rm -rf "$DEST"
ditto "$APP" "$DEST"
echo "Installed $DEST"

if [ "$RUNNING" = 1 ]; then
    open "$DEST"
    echo "Relaunched"
fi
