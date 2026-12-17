#!/bin/bash
# Builds "SSD Pety.app" into mac/build/.
#   ./scripts/build-app.sh            build
#   ./scripts/build-app.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${ARCH:-arm64}"
swift build -c release --arch "$ARCH"
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)"

APP="build/SSD Pety.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SSDCatalog" "$APP/Contents/MacOS/SSDCatalog"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon: the Icon Composer file (Liquid Glass, all looks) compiles into
# Assets.car plus a flat AppIcon.icns fallback.
if [ -d Resources/AppIcon.icon ]; then
  xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" \
    --app-icon AppIcon --platform macosx --minimum-deployment-target 26.0 \
    --output-partial-info-plist build/icon-info.plist >/dev/null
elif [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

# No Apple Developer account: sign "ad hoc" so macOS will run it.
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x SSDCatalog 2>/dev/null || true
  rm -rf "/Applications/SSD Catalog.app" "/Applications/SSD Pety.app" # the old name too
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/SSD Pety.app"
fi
