#!/bin/bash
# Build Earshot.app, sign it with the stable local identity, optionally install to ~/Applications.
# Usage: scripts/build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Earshot.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Earshot "$APP/Contents/MacOS/Earshot"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# A stable local certificate keeps macOS permissions across rebuilds; create it on first build.
security find-certificate -c "Earshot Local Signing" >/dev/null 2>&1 || scripts/setup-signing.sh
if ! codesign --force --sign "Earshot Local Signing" --identifier com.samgray.earshot "$APP" 2>/dev/null; then
  echo "warning: signing with \"Earshot Local Signing\" failed, using ad-hoc signing (macOS will ask for permissions again after each rebuild)" >&2
  codesign --force --sign - --identifier com.samgray.earshot "$APP"
fi
codesign --verify "$APP"
echo "built $APP"
if [[ "${1:-}" == "--install" ]]; then
  # The reminder uses the signed app in accessory mode. Unload it before replacing the bundle.
  # The new recorder reloads it on startup if reminders are still on.
  launchctl bootout "gui/$(id -u)/com.samgray.earshot.reminder" 2>/dev/null || true
  # SIGTERM: Earshot closes any recording cleanly and exits 0, so KeepAlive won't relaunch it.
  # Wait for every copy to be gone before replacing the bundle (main may be busy for a few seconds).
  pkill -u "$(id -u)" -x Earshot 2>/dev/null || true
  for _ in $(seq 1 50); do pgrep -u "$(id -u)" -x Earshot >/dev/null || break; sleep 0.2; done
  pgrep -u "$(id -u)" -x Earshot >/dev/null && { echo "Earshot did not quit; stop it and rerun" >&2; exit 1; }
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Earshot.app"
  ditto "$APP" "$HOME/Applications/Earshot.app"
  echo "installed ~/Applications/Earshot.app"
  # Start it again through the launch agent (opening the app also works: it hands off). Then confirm.
  launchctl kickstart "gui/$(id -u)/com.samgray.earshot.keepalive" 2>/dev/null || open -g "$HOME/Applications/Earshot.app"
  recorder_pid() {
    local pid args
    for pid in $(pgrep -u "$(id -u)" -x Earshot); do
      args=$(ps -ww -p "$pid" -o args=) || continue
      case "$args" in
        */Earshot|*/Earshot\ --no-handoff) echo "$pid"; return 0 ;;
      esac
    done
    return 1
  }
  sleep 6
  for _ in $(seq 1 40); do recorder_pid >/dev/null && break; sleep 0.25; done
  if recorder_pid >/dev/null; then echo "relaunched (pid $(recorder_pid | head -1))"
  else open -g -n "$HOME/Applications/Earshot.app"; echo "kickstart started nothing, opened the app instead"; fi
fi
