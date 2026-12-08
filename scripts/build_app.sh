#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="IntuosProDriver"
BUNDLE_ID="com.infinition.IntuosProDriver"
DIST_APP="$ROOT_DIR/dist/${APP_NAME}.app"
INSTALL_APP="/Applications/${APP_NAME}.app"

cd "$ROOT_DIR"

echo "Building release binary..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [ ! -x "$BIN_PATH" ]; then
    echo "Error: compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "Packaging ${DIST_APP}..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS"
mkdir -p "$DIST_APP/Contents/Resources/locales"

cp "$BIN_PATH" "$DIST_APP/Contents/MacOS/${APP_NAME}"
cp "$ROOT_DIR/locales/"*.json "$DIST_APP/Contents/Resources/locales/"

cat > "$DIST_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>fr</string>
    <key>CFBundleDisplayName</key>
    <string>Intuos Pro Driver</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# Ad-hoc sign with fixed designated requirement identifier so TCC Accessibility permissions stay bound
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$DIST_APP"

if [ "${1:-}" = "--install" ]; then
    echo "Installing to ${INSTALL_APP}..."
    rm -rf "$INSTALL_APP"
    cp -R "$DIST_APP" "$INSTALL_APP"
    echo "Installed: ${INSTALL_APP}"
else
    echo "Built: ${DIST_APP}"
fi
