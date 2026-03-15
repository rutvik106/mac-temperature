#!/bin/bash
set -e

APP_NAME="MacTemp"
APP_BUNDLE="$APP_NAME.app"
DMG_NAME="$APP_NAME.dmg"
STAGING_DIR="dmg_staging"

echo "==> Building $APP_NAME..."
swiftc \
    -framework Cocoa \
    -framework IOKit \
    -framework ServiceManagement \
    -O \
    Sources/main.swift \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "==> Staging DMG contents..."
rm -rf "$STAGING_DIR"
mkdir "$STAGING_DIR"
cp -R "$APP_BUNDLE" "$STAGING_DIR/"
# Add a symlink to /Applications so users can drag-install
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Creating $DMG_NAME..."
rm -f "$DMG_NAME"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -fs HFS+ \
    "$DMG_NAME"

rm -rf "$STAGING_DIR"

echo ""
echo "Done! → $DMG_NAME"
echo ""
echo "Note: Since the app is unsigned, your friend must right-click → Open"
echo "the first time to bypass Gatekeeper."
