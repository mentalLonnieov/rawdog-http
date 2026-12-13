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

# Generate clean macOS AppIcon.icns directly (no external iconutil dependency)
ICNS_PATH="$APP_BUNDLE/Contents/Resources/AppIcon.icns"

swift -module-cache-path "$MODULE_CACHE" - "$ICNS_PATH" <<'EOF'
import AppKit

let outPath = CommandLine.arguments[1]
let chunksSpec: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

func renderIconPNG(px: Int) -> Data? {
    let size = NSSize(width: px, height: px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    rep.size = size

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(origin: .zero, size: size)
    let inset = CGFloat(px) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(px) * 0.21
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.99, green: 0.45, blue: 0.20, alpha: 1.0),
        NSColor(calibratedRed: 0.91, green: 0.27, blue: 0.34, alpha: 1.0)
    ])!
    gradient.draw(in: path, angle: -55)

    if let sym = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.44, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let configured = sym.withSymbolConfiguration(cfg) {
            let symSize = configured.size
            let drawRect = NSRect(
                x: (CGFloat(px) - symSize.width) / 2 - CGFloat(px) * 0.015,
                y: (CGFloat(px) - symSize.height) / 2 - CGFloat(px) * 0.015,
                width: symSize.width,
                height: symSize.height
            )
            configured.draw(in: drawRect)
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    data.append(Data(bytes: &be, count: 4))
}

var body = Data()
for (ostype, px) in chunksSpec {
    if let png = renderIconPNG(px: px) {
        body.append(Data(ostype.utf8))
        appendUInt32BE(UInt32(8 + png.count), to: &body)
        body.append(png)
    }
}

var icns = Data("icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outPath))
EOF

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
