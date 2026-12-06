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

INSTALL_APP=false
OPEN_APP=false
PACKAGE_DMG=false
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --install)
      INSTALL_APP=true
      shift
      ;;
    --install-dir)
      if [[ $# -lt 2 ]]; then
        echo "Error: --install-dir requires a directory path" >&2
        exit 1
      fi
      INSTALL_DIR="$2"
      shift 2
      ;;
    --open)
      OPEN_APP=true
      shift
      ;;
    --dmg)
      PACKAGE_DMG=true
      shift
      ;;
    --version)
      if [[ $# -lt 2 ]]; then
        echo "Error: --version requires a version string" >&2
        exit 1
      fi
      VERSION="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: bash scripts/build-app.sh [--dmg] [--version <ver>] [--install] [--install-dir <dir>] [--open]"
      echo "  --dmg                Also package dist/LocalUsage-<ver>-<arch>.dmg and .sha256"
      echo "  --version <ver>      Override app/DMG version string (default: $VERSION)"
      echo "  --install            Install built app into \$INSTALL_DIR (default: ~/Applications)"
      echo "  --install-dir <dir>  Override installation directory (e.g. /Applications)"
      echo "  --open               Launch the app after building/installing"
      echo ""
      echo "Optional environment (or gitignored .env.local):"
      echo "  LOCALUSAGE_AGY_OAUTH_CLIENT_ID / LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

SWIFT_BUILD_ARGS=(-c release)
if [[ -z "${SDKROOT:-}" ]] && [[ ! -d "/Applications/Xcode.app" ]] && [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  SWIFT_BUILD_ARGS+=(--sdk "$SDKROOT")
  echo "Using CommandLineTools MacOSX26.5.sdk (avoids CLT MacOSX27 missing SwiftUIMacros plugin)"
fi

echo "[1/5] Building release binary..."
cd "$ROOT_DIR"
swift build "${SWIFT_BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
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
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh_CN</string>
    </array>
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
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# Load optional build-time AGY OAuth client config from .env.local only when neither env var is set.
if [[ -z "${LOCALUSAGE_AGY_OAUTH_CLIENT_ID:-}" && -z "${LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET:-}" && -f "$ROOT_DIR/.env.local" ]]; then
  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    line="${raw_line%$'\r'}"
    line="${line#export }"
    key="${line%%=*}"
    [[ "$key" == "$line" ]] && continue
    val="${line#*=}"
    case "$val" in
      \"*\") val="${val#\"}" ; val="${val%\"}" ;;
      \'*\') val="${val#\'}" ; val="${val%\'}" ;;
    esac
    case "$key" in
      LOCALUSAGE_AGY_OAUTH_CLIENT_ID) LOCALUSAGE_AGY_OAUTH_CLIENT_ID="$val" ;;
      LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET) LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET="$val" ;;
    esac
  done < "$ROOT_DIR/.env.local"
fi

if [[ -n "${LOCALUSAGE_AGY_OAUTH_CLIENT_ID:-}" && -n "${LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET:-}" ]]; then
  plutil -replace LocalUsageAntigravityOAuthClientID -string "$LOCALUSAGE_AGY_OAUTH_CLIENT_ID" "$CONTENTS_DIR/Info.plist"
  plutil -replace LocalUsageAntigravityOAuthClientSecret -string "$LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET" "$CONTENTS_DIR/Info.plist"
elif [[ -n "${LOCALUSAGE_AGY_OAUTH_CLIENT_ID:-}" || -n "${LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET:-}" ]]; then
  echo "Warning: only one of LOCALUSAGE_AGY_OAUTH_CLIENT_ID / LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET is set; skipping AGY OAuth injection." >&2
else
  echo "Note: LOCALUSAGE_AGY_OAUTH_CLIENT_ID/SECRET not set; AGY in-app sign-in disabled in this build."
fi

echo "[5/5] Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done! Built macOS app at: $APP_BUNDLE"
du -sh "$APP_BUNDLE"

if [[ "$PACKAGE_DMG" == true ]]; then
  ARCH="$(uname -m)"
  DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  DMG_STAGE="$ICON_WORK/dmg-stage"

  echo "[DMG] Creating $DMG_PATH..."
  rm -rf "$DMG_STAGE" "$DMG_PATH" "${DMG_PATH}.sha256"
  mkdir -p "$DMG_STAGE"
  ditto "$APP_BUNDLE" "$DMG_STAGE/$APP_NAME.app"
  ln -s /Applications "$DMG_STAGE/Applications"

  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

  (cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
  echo "Done! Packaged DMG at: $DMG_PATH"
  ls -lh "$DMG_PATH" "${DMG_PATH}.sha256"
fi

TARGET_APP="$APP_BUNDLE"

if [[ "$INSTALL_APP" == true ]]; then
  INSTALL_PATH="$INSTALL_DIR/$APP_NAME.app"
  echo "[Install] Installing to $INSTALL_PATH..."

  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in {1..10}; do
      pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
      sleep 0.2
    done
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
      pkill -x "$APP_NAME" || true
      sleep 0.2
    fi
  fi

  mkdir -p "$INSTALL_DIR"
  rm -rf "$INSTALL_PATH"
  ditto "$APP_BUNDLE" "$INSTALL_PATH"
  xattr -dr com.apple.quarantine "$INSTALL_PATH" >/dev/null 2>&1 || true
  codesign --verify --deep --strict "$INSTALL_PATH"

  LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$INSTALL_PATH"
  fi

  TARGET_APP="$INSTALL_PATH"
  echo "Installed macOS app at: $INSTALL_PATH"
  du -sh "$INSTALL_PATH"
fi

if [[ "$OPEN_APP" == true ]]; then
  open "$TARGET_APP"
fi
