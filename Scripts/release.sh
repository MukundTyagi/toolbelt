#!/bin/zsh
# Build the downloadable app: a universal Release copy packed into
# dist/Toolbelt-<version>.dmg, with its SHA-256 printed at the end.
#
#   Scripts/release.sh            Developer ID signed and notarized by Apple
#   Scripts/release.sh --adhoc    ad-hoc signed, not notarized (no account needed)
#
# The notarized build needs DEVELOPMENT_TEAM in Config/Local.xcconfig and Xcode
# signed in to that team (Xcode → Settings → Accounts), as the Account Holder or
# an Admin. Xcode signs with the team's Developer ID Application certificate
# (creating it the first time) and sends the app to Apple's notary service with
# that account, so no app-specific password or API key is needed. The stapled
# app then opens on any Mac without the "could not verify" warning.
#
# Either way the version comes from MARKETING_VERSION in project.yml, and the
# app must not carry the debugger entitlement Xcode adds to local builds.
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=notarized
[[ "${1:-}" == "--adhoc" ]] && MODE=adhoc

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"$/\1/p' project.yml)
[[ -n "$VERSION" ]] || { echo "Couldn't read MARKETING_VERSION from project.yml" >&2; exit 1; }
BUILD=.build/release
DMG="dist/Toolbelt-$VERSION.dmg"
WORK=$(mktemp -d)
trap 'rm -rf "${WORK:?}"' EXIT

xcodegen generate >/dev/null

if [[ "$MODE" == adhoc ]]; then
  xcodebuild -scheme Toolbelt -configuration Release -derivedDataPath "$BUILD" \
    -destination 'generic/platform=macOS' \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    clean build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
  APP="$BUILD/Build/Products/Release/Toolbelt.app"
else
  TEAM=$(sed -n 's/^DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' Config/Local.xcconfig 2>/dev/null || true)
  [[ -n "$TEAM" ]] || { echo "Add DEVELOPMENT_TEAM = <your team ID> to Config/Local.xcconfig, or run with --adhoc" >&2; exit 1; }
  ARCHIVE="$BUILD/Toolbelt-$VERSION.xcarchive"
  EXPORT="$WORK/export"

  rm -rf "$ARCHIVE"
  # Notarization needs the hardened runtime (on in project.yml) and a secure
  # timestamp, so OTHER_CODE_SIGN_FLAGS drops the project's --timestamp=none.
  xcodebuild archive -scheme Toolbelt -configuration Release \
    -archivePath "$ARCHIVE" -destination 'generic/platform=macOS' \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM" \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
    -allowProvisioningUpdates \
    | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)"

  cat > "$WORK/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
EOF

  echo "Sending the app to Apple's notary service…"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/upload" \
    -exportOptionsPlist "$WORK/ExportOptions.plist" -allowProvisioningUpdates \
    | grep -E "error:|EXPORT (SUCCEEDED|FAILED)|Upload (succeeded|failed)"

  # The archive keeps the exact Developer ID signed app it sent. Once Apple
  # accepts it, stapler can fetch and attach the ticket; that needs no account,
  # unlike xcodebuild -exportNotarizedApp. Usually minutes, sometimes longer.
  SUBMITTED=$(ls -td "$ARCHIVE"/Submissions/*/Toolbelt.app | head -1)
  mkdir -p "$EXPORT"
  ditto "$SUBMITTED" "$EXPORT/Toolbelt.app"
  APP="$EXPORT/Toolbelt.app"
  echo "Waiting for Apple to accept it…"
  for attempt in {1..120}; do
    xcrun stapler staple "$APP" >"$WORK/staple.log" 2>&1 && break
    if (( attempt == 120 )); then
      cat "$WORK/staple.log" >&2
      echo "No notarization ticket after 2 hours. Xcode → Window → Organizer shows the submission's status and, if Apple rejected it, the log." >&2
      exit 1
    fi
    sleep 60
  done

  xcrun stapler validate "$APP" >/dev/null
  spctl --assess --type execute "$APP" \
    || { echo "Gatekeeper rejects the exported app" >&2; exit 1; }
  codesign -dv "$APP" 2>&1 | grep -q "Authority=Developer ID Application" \
    || { echo "The app isn't signed with Developer ID" >&2; exit 1; }
fi

codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow; then
  echo "The app still has the get-task-allow entitlement" >&2; exit 1
fi
BUILT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[[ "$BUILT" == "$VERSION" ]] || { echo "Built app is $BUILT, expected $VERSION" >&2; exit 1; }

STAGE="$WORK/stage"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Toolbelt.app"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
rm -f "$DMG"
hdiutil create -quiet -volname "Toolbelt $VERSION" -srcfolder "$STAGE" -format UDZO "$DMG"

echo "Built $DMG ($MODE, $(lipo -archs "$APP/Contents/MacOS/Toolbelt"))"
shasum -a 256 "$DMG"
