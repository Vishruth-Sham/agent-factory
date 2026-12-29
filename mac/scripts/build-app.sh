#!/bin/sh
# Build "Agent Factory.app" from source (no Xcode needed: the Command Line Tools are enough).
#
#   scripts/build-app.sh            → build/out.noindex/Agent Factory.app (release, ad-hoc signed)
#   scripts/build-app.sh --debug    → debug build
#   scripts/build-app.sh --install  → move it to /Applications (or ~/Applications) and open it
#
# The app is not sandboxed (it runs tmux, python3, git and gh) and is signed ad hoc; for a
# Developer ID build, re-sign the bundle with your identity and notarize it.
set -eu
cd "$(dirname "$0")/.."
CONFIG=release
INSTALL=0
for a in "$@"; do
  case "$a" in --debug) CONFIG=debug ;; --install) INSTALL=1 ;; esac
done
swift build -c "$CONFIG" --product AgentFactory
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
# .noindex keeps Spotlight from listing the build next to the installed app
APP="build/out.noindex/Agent Factory.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/AgentFactory" "$APP/Contents/MacOS/AgentFactory"
# SwiftPM resource bundles (SwiftTerm's) sit next to the binary
for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# app icon (scripts/make-icon.swift) and the bundled fonts (Inter, JetBrains Mono; OFL)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
# agent-factory itself: the app installs it into ~/.agent-factory at every launch. Agents never run
# it from inside the bundle, which can be moved or replaced while they run.
mkdir -p "$APP/Contents/Resources/agent-factory"
cp ../install.py "$APP/Contents/Resources/agent-factory/install.py"
rsync -a --exclude __pycache__ --exclude '*.pyc' --exclude .DS_Store ../harness "$APP/Contents/Resources/agent-factory/"
VERSION="$(git describe --tags --always 2>/dev/null || echo dev)"
SHORT_VERSION="$(cat ../harness/VERSION)"  # the app reports the harness version it ships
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
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null
echo "built: $(pwd)/$APP"

if [ "$INSTALL" = 1 ]; then
  DEST=/Applications
  [ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
  osascript -e 'quit app id "dev.agent-factory.mac"' >/dev/null 2>&1 || true
  rm -rf "$DEST/Agent Factory.app"
  cp -R "$APP" "$DEST/Agent Factory.app"
  # keep only the installed copy, so the Mac never lists Agent Factory twice (the second path is where
  # older versions of this script left the app)
  for old in "$APP" "build/Agent Factory.app"; do
    [ -e "$old" ] || continue
    "$LSREGISTER" -u "$(pwd)/$old" >/dev/null 2>&1 || true
    rm -rf "$old"
  done
  # register with Launch Services so Spotlight, Launchpad and the Dock pick up the icon at once
  "$LSREGISTER" -f "$DEST/Agent Factory.app" >/dev/null 2>&1 || true
  echo "installed: $DEST/Agent Factory.app"
  open "$DEST/Agent Factory.app"
fi
