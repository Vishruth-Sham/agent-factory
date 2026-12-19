#!/bin/sh
# Build "Agent Factory.app" from source (no Xcode needed: the Command Line Tools are enough).
#
#   scripts/build-app.sh            → build/Agent Factory.app (release, ad-hoc signed)
#   scripts/build-app.sh --debug    → debug build
#
# The app is not sandboxed (it runs tmux, python3, git and gh) and is signed ad hoc; for a
# Developer ID build, re-sign the bundle with your identity and notarize it.
set -eu
cd "$(dirname "$0")/.."
CONFIG=release
[ "${1:-}" = "--debug" ] && CONFIG=debug
swift build -c "$CONFIG" --product AgentFactory
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
APP="build/Agent Factory.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/AgentFactory" "$APP/Contents/MacOS/AgentFactory"
# SwiftPM resource bundles (SwiftTerm's) sit next to the binary
for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# app icon (scripts/make-icon.swift) and the bundled fonts (Inter, JetBrains Mono; OFL)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
VERSION="$(git describe --tags --always 2>/dev/null || echo dev)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Agent Factory</string>
  <key>CFBundleDisplayName</key><string>Agent Factory</string>
  <key>CFBundleIdentifier</key><string>dev.agent-factory.mac</string>
  <key>CFBundleExecutable</key><string>AgentFactory</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null
echo "built: $(pwd)/$APP"
