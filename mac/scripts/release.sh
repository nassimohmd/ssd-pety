#!/bin/bash
# Builds a new version of SSD Pety and uploads it to the team server.
# Every Mac connected to that server then shows "SSD Pety 1.1 is ready".
#
#   ./scripts/release.sh 1.1.0 "Eject from the menu bar
#   New app icon"
#
# The server address comes from SERVER (or the one this Mac is connected to);
# the team key from TEAM_KEY, or it is asked for. The build number goes up by
# one each time and is saved in Resources/Info.plist: commit that file after.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
NOTES="${2:-}"
if [ -z "$VERSION" ]; then
  echo "Usage: ./scripts/release.sh <version, like 1.1.0> \"<what's new, one change per line>\""
  exit 1
fi

PLIST=Resources/Info.plist
PB=/usr/libexec/PlistBuddy
OLD_VERSION=$($PB -c "Print :CFBundleShortVersionString" "$PLIST")
OLD_BUILD=$($PB -c "Print :CFBundleVersion" "$PLIST")
BUILD=$((OLD_BUILD + 1))

if [ -z "${SERVER:-}" ]; then
  CONFIG="$HOME/Library/Application Support/SSD Catalog/config.json"
  SERVER=$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("serverURL",""))' "$CONFIG" 2>/dev/null || true)
fi
if [ -z "$SERVER" ]; then
  echo "Set SERVER, for example: SERVER=studio-pc:8090 ./scripts/release.sh $VERSION \"...\""
  exit 1
fi
case "$SERVER" in http://*|https://*) ;; *) SERVER="http://$SERVER" ;; esac
SERVER="${SERVER%/}"

if [ -z "${TEAM_KEY:-}" ]; then
  read -r -s -p "Team key: " TEAM_KEY
  echo
fi

echo "Releasing $VERSION (build $BUILD) to $SERVER, replacing $OLD_VERSION ($OLD_BUILD)"
mkdir -p build
cp "$PLIST" build/Info.plist.bak
restore() { mv build/Info.plist.bak "$PLIST"; }
trap 'echo "Release failed; version left at $OLD_VERSION ($OLD_BUILD)."; restore' ERR

$PB -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
$PB -c "Set :CFBundleVersion $BUILD" "$PLIST"

./scripts/build-app.sh
ZIP="build/SSD-Pety-$VERSION.zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "build/SSD Pety.app" "$ZIP"
SUM=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
NOTES64=$(printf '%s' "$NOTES" | base64 | tr -d '\n')

curl --fail-with-body -sS -X POST \
  "$SERVER/api/catalog/releases?version=$VERSION&build=$BUILD&sha256=$SUM" \
  -H "X-Team-Key: $TEAM_KEY" \
  -H "X-Release-Notes: $NOTES64" \
  -H "Content-Type: application/zip" \
  --data-binary @"$ZIP"
echo

trap - ERR
rm -f build/Info.plist.bak
echo "Uploaded. Macs see the update within a few hours, or at once with Settings › About › Check now."
echo "Commit $PLIST so the next release starts from build $BUILD."
