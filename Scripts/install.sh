#!/bin/zsh
# Build a Release copy, install it to ~/Applications and relaunch it.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
xcodebuild -scheme Toolbelt -configuration Release -derivedDataPath .build build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
pkill -x Toolbelt 2>/dev/null && sleep 1 || true
rm -rf ~/Applications/Toolbelt.app
cp -R .build/Build/Products/Release/Toolbelt.app ~/Applications/
open ~/Applications/Toolbelt.app
echo "Installed ~/Applications/Toolbelt.app"
