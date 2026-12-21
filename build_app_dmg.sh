#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="SystemDataManager.app"
APP_DIR="$DIST_DIR/$APP_NAME"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RESOURCES_DIR="$APP_DIR/Contents/Resources"
PLIST_PATH="$APP_DIR/Contents/Info.plist"
DMG_STAGE="$DIST_DIR/dmg-stage"
DMG_PATH="$DIST_DIR/SystemDataManager.dmg"

# Minimum macOS 13 for both executables, on the architecture of this machine (not universal).
# Without an explicit target, swiftc would require the macOS version of the build machine.
# Must match LSMinimumSystemVersion in the Info.plist below.
SWIFT_TARGET="$(uname -m)-apple-macosx13.0"

mkdir -p "$DIST_DIR"

# Build CLI executable
swiftc -target "$SWIFT_TARGET" "$ROOT_DIR/SystemDataManager.swift" -o "$ROOT_DIR/SystemDataManager"

# Create .app bundle
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$ROOT_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

# Build GUI executable: -D GUI leaves out the CLI entry point, the app provides @main.
swiftc -O -parse-as-library -D GUI \
    -target "$SWIFT_TARGET" \
    "$ROOT_DIR/SystemDataManager.swift" "$ROOT_DIR/SystemDataManagerApp.swift" \
    -o "$MACOS_DIR/SystemDataManager"
chmod 755 "$MACOS_DIR/SystemDataManager"

cat > "$PLIST_PATH" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>pt-PT</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>pt-PT</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>SystemDataManager</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.eduardo.systemdatamanager</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SystemDataManager</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.1</string>
    <key>CFBundleVersion</key>
    <string>0.3.1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Ad-hoc sign the finished bundle; any later change to it invalidates the signature.
# This is not notarization: Gatekeeper still asks for confirmation on downloaded copies.
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

# Build DMG with app + Applications shortcut
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_DIR" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

rm -f "$DMG_PATH"
hdiutil create -fs HFS+ -volname "SystemDataManager" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null

echo "APP: $APP_DIR"
echo "DMG: $DMG_PATH"
