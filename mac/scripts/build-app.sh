#!/bin/bash
# Builds "SSD Catalog.app" into mac/build/.
#   ./scripts/build-app.sh            build
#   ./scripts/build-app.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${ARCH:-arm64}"
swift build -c release --arch "$ARCH"
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)"

APP="build/SSD Catalog.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SSDCatalog" "$APP/Contents/MacOS/SSDCatalog"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi

# No Apple Developer account: sign "ad hoc" so macOS will run it.
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x SSDCatalog 2>/dev/null || true
  rm -rf "/Applications/SSD Catalog.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/SSD Catalog.app"
fi
