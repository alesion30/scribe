#!/usr/bin/env bash
# Builds the menu bar app into .build/Scribe.app.
#
# SwiftPM only produces the executable. macOS grants the microphone, the calendar
# and notifications to a signed bundle, so the bundle is put together here.

set -euo pipefail

cd "$(dirname "$0")/.."

PRODUCT="ScribeApp"
APP=".build/Scribe.app"
# The grants follow the signature, and an ad-hoc one changes with every build, so the fixed
# identity from scripts/create-signing-identity.sh is the default. Without it the build still
# works, signed ad-hoc, but macOS asks for every permission again after each rebuild.
IDENTITY="${SCRIBE_CODESIGN_IDENTITY:-Scribe Local Signing}"
if ! security find-certificate -c "$IDENTITY" > /dev/null 2>&1; then
    echo "No certificate named '$IDENTITY'; signing ad-hoc. Run scripts/create-signing-identity.sh to keep permissions across builds." >&2
    IDENTITY="-"
fi

# The app ships from the same source as the CLI, so it takes the CLI's version.
# Anchoring on the leading indent keeps the pattern off the inversion: flags further down the file.
VERSION="$(sed -nE 's/^[[:space:]]*version: "([^"]*)",$/\1/p' Sources/scribe/Scribe.swift)"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Could not read the version from Sources/scribe/Scribe.swift" >&2
    exit 1
fi

swift build -c release --product "$PRODUCT"
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/$PRODUCT" "$APP/Contents/MacOS/$PRODUCT"

# Each size is rendered from the SVG, not scaled down from one bitmap, so the small ones stay sharp.
ICONSET=".build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET" "$APP/Contents/Resources"
for size in 16 32 128 256 512; do
    sips -s format png -z "$size" "$size" assets/AppIcon.svg --out "$ICONSET/icon_${size}x${size}.png" > /dev/null
    sips -s format png -z $((size * 2)) $((size * 2)) assets/AppIcon.svg --out "$ICONSET/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# CFBundleIdentifier must stay the id the CLI looks for before it hands its notices to the app.
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.scribe.app</string>
    <key>CFBundleName</key>
    <string>Scribe</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleExecutable</key>
    <string>$PRODUCT</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>会議を録音するためにマイクを使います。</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>予定に合わせて録音を促すためにカレンダーを読みます。</string>
</dict>
</plist>
EOF

codesign --force --sign "$IDENTITY" "$APP"

echo "Built $APP (version $VERSION)"
