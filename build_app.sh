#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Shown in the menu bar and Finder; the executable inside keeps a name without spaces.
DISPLAY_NAME="Rawdog HTTP"
APP_NAME="Rawdog"
BUNDLE_ID="local.personal.rawdog-http"
APP_BUNDLE="$ROOT_DIR/$DISPLAY_NAME.app"
SCRATCH_DIR="${SCRATCH_DIR:-/tmp/rawdog-release-build}"
MODULE_CACHE="${MODULE_CACHE:-/tmp/swift-cache}"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="${TMPDIR:-/tmp}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-cache}"

echo "Building $DISPLAY_NAME (release)..."
swift build \
  --package-path "$ROOT_DIR" \
  -c release \
  --disable-sandbox \
  --scratch-path "$SCRATCH_DIR" \
  -Xswiftc -module-cache-path -Xswiftc "$MODULE_CACHE"

BIN_PATH="$(swift build \
  --package-path "$ROOT_DIR" \
  -c release \
  --disable-sandbox \
  --scratch-path "$SCRATCH_DIR" \
  --show-bin-path)/$APP_NAME"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# The app draws its own icon (the mascot, see HotDogMascot.swift) as AppIcon.icns.
ICNS_PATH="$APP_BUNDLE/Contents/Resources/AppIcon.icns"
"$BIN_PATH" --render-icon "$ICNS_PATH" || echo "Warning: couldn't render the app icon" >&2

if [[ -f "$ICNS_PATH" ]]; then
  ICON_ENTRY="<key>CFBundleIconFile</key><string>AppIcon</string>"
else
  ICON_ENTRY=""
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    $ICON_ENTRY
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built $APP_BUNDLE successfully!"
ls -lh "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
