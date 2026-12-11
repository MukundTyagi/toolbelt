#!/bin/zsh
# Archive the sandboxed Mac App Store build and export a signed installer
# package to dist/appstore/, ready for App Store Connect.
#
#   Scripts/appstore.sh            archive + export a .pkg (nothing is sent)
#   Scripts/appstore.sh --upload   archive + upload the build to App Store Connect
#
# Needs DEVELOPMENT_TEAM in Config/Local.xcconfig and Xcode signed in to that
# team (Xcode → Settings → Accounts). Signing is automatic: Xcode creates the
# Apple Distribution and Mac Installer Distribution certificates and the
# provisioning profile the first time. Bump CURRENT_PROJECT_VERSION in
# project.yml before every upload; App Store Connect refuses a build number twice.
set -euo pipefail
cd "$(dirname "$0")/.."

DESTINATION=export
[[ "${1:-}" == "--upload" ]] && DESTINATION=upload

TEAM=$(sed -n 's/^DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' Config/Local.xcconfig 2>/dev/null || true)
[[ -n "$TEAM" ]] || { echo "Add DEVELOPMENT_TEAM = <your team ID> to Config/Local.xcconfig" >&2; exit 1; }
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"$/\1/p' project.yml)
BUILD_NUMBER=$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *"\(.*\)"$/\1/p' project.yml)
ARCHIVE="dist/Toolbelt-AppStore-$VERSION-$BUILD_NUMBER.xcarchive"
EXPORT=dist/appstore
OPTIONS=$(mktemp -d)/ExportOptions.plist

xcodegen generate >/dev/null
rm -rf "$ARCHIVE"
xcodebuild archive -scheme "Toolbelt App Store" -configuration AppStore \
  -archivePath "$ARCHIVE" -destination 'generic/platform=macOS' \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM" \
  OTHER_CODE_SIGN_FLAGS= -allowProvisioningUpdates \
  | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)"

cat > "$OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
EOF

rm -rf "$EXPORT"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist "$OPTIONS" -allowProvisioningUpdates \
  | grep -E "error:|EXPORT (SUCCEEDED|FAILED)|Upload (succeeded|failed)"
rm -f "$OPTIONS"

if [[ "$DESTINATION" == export ]]; then
  echo "Package: $(ls "$EXPORT"/*.pkg)"
  echo "Upload it with Transporter, or run: Scripts/appstore.sh --upload"
else
  echo "Uploaded build $VERSION ($BUILD_NUMBER). It appears in App Store Connect → TestFlight after processing."
fi
