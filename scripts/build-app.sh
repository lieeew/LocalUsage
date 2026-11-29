#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="LocalUsage"
BUNDLE_ID="com.localusage.macos"
VERSION="1.0.0"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

SDK_FLAGS=()
if [[ -z "${SDKROOT:-}" ]] && [[ ! -d "/Applications/Xcode.app" ]] && [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  SDK_FLAGS=(--sdk "$SDKROOT")
  echo "Using CommandLineTools MacOSX26.5.sdk (avoids CLT MacOSX27 missing SwiftUIMacros plugin)"
fi

echo "[1/5] Building release binary..."
cd "$ROOT_DIR"
swift build -c release "${SDK_FLAGS[@]}"

BIN_DIR="$(swift build -c release "${SDK_FLAGS[@]}" --show-bin-path)"
EXECUTABLE_PATH="$BIN_DIR/$APP_NAME"
RESOURCE_BUNDLE_PATH="$BIN_DIR/${APP_NAME}_LocalUsageCore.bundle"

if [[ ! -f "$EXECUTABLE_PATH" ]]; then
  echo "Error: executable not found at $EXECUTABLE_PATH" >&2
  exit 1
fi

echo "[2/5] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$EXECUTABLE_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# Copy SwiftPM resource bundle + raw pricing JSON fallbacks so Bundle.module and Bundle.main both succeed.
if [[ -d "$RESOURCE_BUNDLE_PATH" ]]; then
  cp -R "$RESOURCE_BUNDLE_PATH" "$RESOURCES_DIR/"
fi
cp "$ROOT_DIR/Sources/LocalUsageCore/Resources/pricing_supplement.json" "$RESOURCES_DIR/"
cp "$ROOT_DIR/Sources/LocalUsageCore/Resources/pricing_litellm_snapshot.json" "$RESOURCES_DIR/"

echo "[3/5] Generating AppIcon.icns..."
ICON_WORK="$(mktemp -d)"
trap 'rm -rf "$ICON_WORK"' EXIT
ICONSET_DIR="$ICON_WORK/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICON_WORK/icon_1024.png" <<'SWIFT'
import AppKit

let outPath = CommandLine.arguments[1]
let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()

// Rounded dark macOS squircle background
let bgRect = NSRect(x: 64, y: 64, width: 896, height: 896)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 210, yRadius: 210)
let grad = NSGradient(
    starting: NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0),
    ending: NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
)
grad?.draw(in: bgPath, angle: -90)

NSColor(calibratedWhite: 1.0, alpha: 0.12).setStroke()
bgPath.lineWidth = 8
bgPath.stroke()

// Rising rounded bars in signature teal + accent glow
let heights: [CGFloat] = [210, 320, 260, 440, 380, 540, 480]
let barWidth: CGFloat = 68
let gap: CGFloat = 28
let totalW = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
let startX = (1024 - totalW) / 2.0
let baseY: CGFloat = 210

for (idx, h) in heights.enumerated() {
    let x = startX + CGFloat(idx) * (barWidth + gap)
    let rect = NSRect(x: x, y: baseY, width: barWidth, height: h)
    let path = NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24)
    let alpha: CGFloat = 0.52 + 0.48 * CGFloat(idx) / CGFloat(heights.count - 1)
    NSColor(calibratedRed: 0.20, green: 0.62, blue: 0.78, alpha: alpha).setFill()
    path.fill()
}

// Smooth consumption curve overlay across the bars
let curve = NSBezierPath()
for (idx, h) in heights.enumerated() {
    let cx = startX + CGFloat(idx) * (barWidth + gap) + barWidth / 2.0
    let cy = baseY + h + 46
    if idx == 0 {
        curve.move(to: NSPoint(x: cx, y: cy))
    } else {
        curve.line(to: NSPoint(x: cx, y: cy))
    }
}
curve.lineWidth = 22
curve.lineCapStyle = .round
curve.lineJoinStyle = .round
NSColor(calibratedRed: 0.94, green: 0.66, blue: 0.36, alpha: 0.96).setStroke()
curve.stroke()

image.unlockFocus()

if let tiff = image.tiffRepresentation,
   let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    try png.write(to: URL(fileURLWithPath: outPath))
}
SWIFT

for sz in 16 32 128 256 512; do
  sips -z "$sz" "$sz" "$ICON_WORK/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z "$sz2" "$sz2" "$ICON_WORK/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

echo "[4/5] Writing Info.plist..."
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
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
PLIST

echo "[5/5] Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done! Built macOS app at: $APP_BUNDLE"
du -sh "$APP_BUNDLE"
