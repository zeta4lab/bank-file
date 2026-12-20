#!/bin/zsh
# Build BankFile.app + bank-file CLI release bundle (optionally install to /Applications & ~/.local/bin with --install).
set -euo pipefail
cd "${0:A:h}"

INSTALL=false
CLI_ONLY=false
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=true ;;
    --cli-only) CLI_ONLY=true ;;
    -h|--help)
      echo "Usage: ./build.sh [--install] [--cli-only]"
      echo "  --install           Install /Applications/BankFile.app and symlink CLI to CLI_INSTALL_DIR/bank-file"
      echo "  --cli-only          Build only the bank-file CLI binary"
      echo "Env vars:"
      echo "  CLI_INSTALL_DIR     CLI install dir (default: \$HOME/.local/bin)"
      echo "  SIGN_IDENTITY       codesign identity (default: '-' ad-hoc)"
      echo "  BUNDLE_ID           CFBundleIdentifier (default: net.zeta4.bank-file)"
      echo "  APP_VERSION         CFBundleShortVersionString (default: AppMetadata.version)"
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

CLI_INSTALL_DIR="${CLI_INSTALL_DIR:-$HOME/.local/bin}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_ID="${BUNDLE_ID:-net.zeta4.bank-file}"
SOURCE_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/BankFileCore/Models.swift)"
APP_VERSION="${APP_VERSION:-$SOURCE_VERSION}"
[[ -n "$APP_VERSION" ]] || { echo "Cannot read AppMetadata.version" >&2; exit 1; }
APP_BUILD="${APP_BUILD:-1}"

if [[ "$CLI_ONLY" == "true" ]]; then
  swift build -c release --product bank-file-cli
  mkdir -p build
  cp .build/release/bank-file-cli build/bank-file
  codesign --force --sign "$SIGN_IDENTITY" build/bank-file
  echo "built CLI: build/bank-file (signed with: $SIGN_IDENTITY)"
  if [[ "$INSTALL" == "true" ]]; then
    mkdir -p "$CLI_INSTALL_DIR"
    cp build/bank-file "$CLI_INSTALL_DIR/bank-file"
    echo "installed CLI: $CLI_INSTALL_DIR/bank-file"
  fi
  exit 0
fi

swift build -c release

APP="build/BankFile.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/BankFile "$APP/Contents/MacOS/BankFile"
cp .build/release/bank-file-cli "$APP/Contents/MacOS/bank-file-cli"
if [[ -f "Assets/AppIcon.icns" ]]; then
  cp "Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>BankFile</string>
  <key>CFBundleDisplayName</key><string>BankFile</string>
  <key>CFBundleExecutable</key><string>BankFile</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Excel Workbook</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>org.openxmlformats.spreadsheetml.sheet</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/MacOS/bank-file-cli"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
echo "built: $APP (signed with: $SIGN_IDENTITY)"

if [[ "$INSTALL" == "true" ]]; then
  rm -rf /Applications/BankFile.app
  ditto "$APP" /Applications/BankFile.app
  touch /Applications/BankFile.app
  mkdir -p "$CLI_INSTALL_DIR"
  ln -sf /Applications/BankFile.app/Contents/MacOS/bank-file-cli "$CLI_INSTALL_DIR/bank-file"
  echo "installed app: /Applications/BankFile.app"
  echo "installed CLI: $CLI_INSTALL_DIR/bank-file -> /Applications/BankFile.app/Contents/MacOS/bank-file-cli"
fi
