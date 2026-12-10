#!/bin/zsh
# Build the downloadable app: a universal, ad-hoc signed Release copy packed
# into dist/Toolbelt-<version>.dmg, with its SHA-256 printed at the end.
#
# The version comes from MARKETING_VERSION in project.yml. The build is always
# ad-hoc signed, even if Config/Local.xcconfig names a certificate, so that no
# personal signing identity ends up in a public download, and it leaves out the
# debugger entitlement that Xcode adds to local builds.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"$/\1/p' project.yml)
[[ -n "$VERSION" ]] || { echo "Couldn't read MARKETING_VERSION from project.yml" >&2; exit 1; }
BUILD=.build/release
APP="$BUILD/Build/Products/Release/Toolbelt.app"
DMG="dist/Toolbelt-$VERSION.dmg"

xcodegen generate >/dev/null
xcodebuild -scheme Toolbelt -configuration Release -derivedDataPath "$BUILD" \
  -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  clean build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

codesign --verify --deep --strict "$APP"
# A download must not carry the debugger entitlement Xcode adds to local builds.
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow; then
  echo "The app still has the get-task-allow entitlement" >&2; exit 1
fi
BUILT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[[ "$BUILT" == "$VERSION" ]] || { echo "Built app is $BUILT, expected $VERSION" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "${STAGE:?}"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
rm -f "$DMG"
hdiutil create -quiet -volname "Toolbelt $VERSION" -srcfolder "$STAGE" -format UDZO "$DMG"

echo "Built $DMG ($(lipo -archs "$APP/Contents/MacOS/Toolbelt"))"
shasum -a 256 "$DMG"
