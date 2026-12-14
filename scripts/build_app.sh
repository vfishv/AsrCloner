#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
ARCH_MODE="native"
MAKE_DMG=0
APP_VERSION="1.0.0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --universal)
      ARCH_MODE="universal"
      shift
      ;;
    --arch)
      ARCH_MODE="${2:-}"
      shift 2
      ;;
    --arch=*)
      ARCH_MODE="${1#--arch=}"
      shift
      ;;
    --version)
      APP_VERSION="${2#v}"
      shift 2
      ;;
    --version=*)
      APP_VERSION="${1#--version=}"
      APP_VERSION="${APP_VERSION#v}"
      shift
      ;;
    --output-dir)
      DIST_DIR="${2:-}"
      shift 2
      ;;
    --output-dir=*)
      DIST_DIR="${1#--output-dir=}"
      shift
      ;;
    --dmg)
      MAKE_DMG=1
      shift
      ;;
    -h|--help)
      echo "Usage: build_app.sh [--arch native|arm64|x86_64|universal] [--universal] [--version 1.0.0] [--output-dir dist] [--dmg]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

mkdir -p "$DIST_DIR"
APP_BUNDLE="$DIST_DIR/AsrCloner.app"

echo "==> Building AsrCloner v$APP_VERSION ($ARCH_MODE, macOS 11.0+ compatible)..."
cd "$ROOT_DIR"

case "$ARCH_MODE" in
  native)
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
    ARCH_LABEL="$(uname -m)"
    ;;
  arm64)
    swift build -c release --arch arm64
    BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
    ARCH_LABEL="arm64"
    ;;
  x86_64)
    swift build -c release --arch x86_64
    BIN_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"
    ARCH_LABEL="x86_64"
    ;;
  universal)
    echo "==> Compiling Universal Binary (arm64 + x86_64)..."
    swift build -c release --arch arm64 --arch x86_64
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
    ARCH_LABEL="universal"
    ;;
  *)
    echo "Unsupported --arch value: $ARCH_MODE (expected native|arm64|x86_64|universal)" >&2
    exit 1
    ;;
esac

echo "==> Assembling $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/AsrClonerApp" "$APP_BUNDLE/Contents/MacOS/AsrClonerApp"
cp "$BIN_DIR/asrcloner" "$APP_BUNDLE/Contents/Helpers/asrcloner"
cp "$BIN_DIR/asrcloner" "$DIST_DIR/asrcloner"
chmod +x "$APP_BUNDLE/Contents/MacOS/AsrClonerApp" "$APP_BUNDLE/Contents/Helpers/asrcloner" "$DIST_DIR/asrcloner"

echo "==> Generating macOS AppIcon.icns..."
ICONSET_DIR="$ROOT_DIR/.build/AppIcon-$ARCH_LABEL.iconset"
rm -rf "$ICONSET_DIR"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ICONSET_DIR/icon_512x512.png" "$DIST_DIR/AppIcon-preview.png"
rm -rf "$ICONSET_DIR"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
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
        <string>zh_TW</string>
        <string>zh_HK</string>
        <string>ja</string>
        <string>ko</string>
        <string>de</string>
        <string>fr</string>
        <string>es</string>
        <string>it</string>
        <string>nl</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>AsrClonerApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.folderv.asrcloner</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AsrCloner</string>
    <key>CFBundleDisplayName</key>
    <string>AsrCloner</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>AsrCloner 需要访问外置磁盘与可移动卷，以读取容量信息并执行 macOS 系统克隆或数据同步。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>AsrCloner 需要通过系统授权对话框获取管理员权限以调用 /usr/sbin/asr，并在克隆完成后发送桌面通知。</string>
    <key>NSSystemAdministrationUsageDescription</key>
    <string>AsrCloner 需要管理员权限以调用 /usr/sbin/asr 执行 APFS 卷组可启动克隆与快照管理。</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>AsrCloner 在执行用户数据同步模式时需要读取或备份桌面文件夹。</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>AsrCloner 在执行用户数据同步模式时需要读取或备份文稿文件夹。</string>
</dict>
</plist>
PLIST

plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null

# Ad-hoc code sign (replaced by Developer ID signature in signed releases if configured)
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Verifying binary architectures:"
lipo -info "$APP_BUNDLE/Contents/MacOS/AsrClonerApp"
lipo -info "$APP_BUNDLE/Contents/Helpers/asrcloner"

if [[ "$MAKE_DMG" -eq 1 ]]; then
  DMG_NAME="AsrCloner-v${APP_VERSION}-${ARCH_LABEL}.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  STAGING_DIR="$ROOT_DIR/.build/dmg-staging-$ARCH_LABEL"

  echo "==> Packaging DMG: $DMG_PATH ..."
  rm -rf "$STAGING_DIR" "$DMG_PATH"
  mkdir -p "$STAGING_DIR"
  cp -R "$APP_BUNDLE" "$STAGING_DIR/AsrCloner.app"
  ln -s /Applications "$STAGING_DIR/Applications"

  hdiutil create \
    -volname "AsrCloner v${APP_VERSION}" \
    -srcfolder "$STAGING_DIR" \
    -ov -format UDZO \
    "$DMG_PATH" >/dev/null

  rm -rf "$STAGING_DIR"

  # Also archive standalone CLI tarball for Terminal/Homebrew users
  CLI_TAR="$DIST_DIR/asrcloner-cli-v${APP_VERSION}-${ARCH_LABEL}.tar.gz"
  tar -czf "$CLI_TAR" -C "$DIST_DIR" asrcloner

  echo "   DMG:      $DMG_PATH"
  echo "   CLI Tar:  $CLI_TAR"
fi

echo ""
echo "✅ Build succeeded! ($ARCH_LABEL)"
echo "   GUI App:  $APP_BUNDLE"
echo "   CLI Tool: $DIST_DIR/asrcloner"
