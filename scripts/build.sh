#!/bin/bash
# Build Earshot.app, sign it with the stable local identity, optionally install to /Applications.
# Usage: scripts/build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --disable-automatic-resolution
if [[ "${1:-}" == "--install" ]]; then
  # Leave any running build intact until it has shut down. The signed staging
  # copy is temporary so Spotlight cannot open a spare app after installation.
  stage=$(mktemp -d .build/earshot-install.XXXXXXXX)
  trap 'rm -rf "$stage"' EXIT
  APP="$stage/Earshot.app"
else
  APP=build/Earshot.app
  rm -rf "$APP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Earshot "$APP/Contents/MacOS/Earshot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp scripts/update.sh scripts/deploy.sh "$APP/Contents/Resources/"
# A stable local certificate keeps macOS permissions across rebuilds; create it on first build.
if [[ "${1:-}" != --update-build ]]; then
  security find-certificate -c "Earshot Local Signing" >/dev/null 2>&1 || scripts/setup-signing.sh
fi
if ! codesign --force --sign "Earshot Local Signing" --identifier com.samgray.earshot "$APP"; then
  [[ "${1:-}" != --update-build ]] || exit 1
  echo "warning: signing with \"Earshot Local Signing\" failed, using ad-hoc signing (macOS will ask for permissions again after each rebuild)" >&2
  codesign --force --sign - --identifier com.samgray.earshot "$APP"
fi
codesign --verify "$APP"
echo "built $APP"
if [[ "${1:-}" == "--install" ]]; then
  scripts/deploy.sh "$APP"
  rm -rf build/Earshot.app
fi
