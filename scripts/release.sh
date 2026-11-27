#!/bin/bash
# Builds a Developer ID signed, notarized Egron disk image.
#
#   scripts/release.sh                 archive, export, notarize, build the DMG
#   scripts/release.sh --no-notarize   same, but skip notarization (runs only on this Mac)
#
# Notarization reads credentials from a keychain profile (default "egron-notary",
# override with NOTARY_PROFILE). Create it once with:
#   xcrun notarytool store-credentials egron-notary --apple-id <apple-id> --team-id 2X8CQ6FBH2
#
# Output: build/Egron-<version>.dmg
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
ARCHIVE="$BUILD/Egron.xcarchive"
EXPORT="$BUILD/export"
APP="$EXPORT/Egron.app"
ASSETS="$BUILD/dmg-assets"
VENV="$BUILD/.venv"
TEAM_ID="2X8CQ6FBH2"
NOTARY_PROFILE="${NOTARY_PROFILE:-egron-notary}"
NOTARIZE=1

for arg in "$@"; do
  case "$arg" in
    --no-notarize) NOTARIZE=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }

if [[ $NOTARIZE == 1 ]] && ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  cat >&2 <<EOF
No notarization credentials in keychain profile "$NOTARY_PROFILE".
Create them once (needs an app-specific password from account.apple.com):

  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <apple-id> --team-id $TEAM_ID

Or run with --no-notarize for a build that only runs on this Mac.
EOF
  exit 1
fi

step "Archiving"
rm -rf "$ARCHIVE" "$EXPORT"
xcodebuild archive \
  -project "$ROOT/App/Egron.xcodeproj" -scheme "Egron App" -configuration Release \
  -archivePath "$ARCHIVE" -allowProvisioningUpdates -quiet

step "Exporting with Developer ID"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist "$ROOT/scripts/ExportOptions.plist" -allowProvisioningUpdates -quiet
codesign --verify --deep --strict "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
DMG="$BUILD/Egron-$VERSION.dmg"
echo "Egron $VERSION ($BUILD_NUMBER)"

if [[ $NOTARIZE == 1 ]]; then
  step "Notarizing the app"
  ZIP="$BUILD/Egron-notarize.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
  spctl --assess --type execute -vv "$APP"
fi

step "Building the disk image"
if [[ ! -x "$VENV/bin/dmgbuild" ]]; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install -q -r "$ROOT/scripts/dmg/requirements.txt"
fi
"$VENV/bin/python" "$ROOT/scripts/dmg/make_background.py" "$ASSETS"
tiffutil -cathidpicheck "$ASSETS/background.png" "$ASSETS/background@2x.png" -out "$ASSETS/background.tiff" >/dev/null
rm -f "$DMG"
"$VENV/bin/dmgbuild" -s "$ROOT/scripts/dmg/settings.py" \
  -D app="$APP" -D background="$ASSETS/background.tiff" -D volume_icon="$ROOT/Resources/AppIcon.icns" \
  "Egron" "$DMG"

# Signing the image itself needs a Developer ID private key in this keychain.
# Xcode's cloud-managed certificate signs the app during export but cannot sign files locally.
IDENTITY="$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .*($TEAM_ID)\)\"/\1/p" | head -1)"
if [[ -n "$IDENTITY" ]]; then
  step "Signing the disk image"
  codesign --sign "$IDENTITY" --timestamp "$DMG"
  if [[ $NOTARIZE == 1 ]]; then
    step "Notarizing the disk image"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
  fi
else
  echo "No local Developer ID Application identity: the disk image is unsigned (the app inside is signed)."
fi

step "Done"
echo "$DMG"
