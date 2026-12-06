#!/bin/sh
# Builds KA3005P.app next to this script. Needs only the Xcode Command Line Tools
# (xcode-select --install); no Xcode, no packages.
set -e
cd "$(dirname "$0")"

APP=KA3005P.app
mkdir -p build

# Icon: render once, then reuse.
if [ ! -f build/AppIcon.icns ]; then
    swiftc -O Tools/make_icon.swift -o build/make_icon
    rm -rf build/AppIcon.iconset
    build/make_icon build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -parse-as-library Sources/*.swift -o "$APP/Contents/MacOS/KA3005P"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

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
    <key>CFBundleShortVersionString</key><string>2.0</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force -s - "$APP"
echo "Built $APP"
