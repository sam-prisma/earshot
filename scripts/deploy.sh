#!/bin/bash
# Deploy a verified build. Both jobs must point at it before either can start.
set -euo pipefail
source_app=$1
domain="gui/$(id -u)"
label=com.samgray.earshot
agents="$HOME/Library/LaunchAgents"
dest=/Applications/Earshot.app
user_app="$HOME/Applications/Earshot.app"
if [[ ! -w /Applications ]]; then
  echo "Applications is not writable. Installing in your home Applications folder instead."
  [[ ! -e "$dest" ]] || { echo "Cannot replace $dest. Ask an administrator to update that copy." >&2; exit 1; }
  dest="$user_app"
  mkdir -p "$HOME/Applications"
fi
exe="$dest/Contents/MacOS/Earshot"
[[ -x "$source_app/Contents/MacOS/Earshot" ]] || { echo "Incomplete build" >&2; exit 1; }
codesign --verify "$source_app"
launchctl bootout "$domain/$label.reminder" 2>/dev/null || true
# A clean SIGTERM lets the recorder finish writing. SuccessfulExit=false keeps it down.
pkill -u "$(id -u)" -x Earshot 2>/dev/null || true
for _ in $(seq 1 50); do pgrep -u "$(id -u)" -x Earshot >/dev/null || break; sleep 0.2; done
pgrep -u "$(id -u)" -x Earshot >/dev/null && { echo "Earshot did not quit. Stop it and rerun." >&2; exit 1; }
launchctl bootout "$domain/$label.keepalive" 2>/dev/null || true
rm -rf "$dest"
ditto "$source_app" "$dest"
codesign --verify "$dest"
if [[ "$dest" != "$user_app" ]]; then rm -rf "$user_app"; fi
echo "installed $dest"

# Missing jobs are intentional when their switches are off. On first launch
# the app creates the enabled jobs using its normal defaults.
for job in reminder keepalive; do
  plist="$agents/$label.$job.plist"
  if [[ -f "$plist" ]]; then
    # Replacing a numeric array element with plutil can insert a second path.
    if [[ "$job" == reminder ]]; then
      plutil -replace ProgramArguments -json '["","--reminder-only"]' "$plist"
    else
      plutil -replace ProgramArguments -json '[""]' "$plist"
    fi
    /usr/libexec/PlistBuddy -c "Set :ProgramArguments:0 $exe" "$plist"
  fi
done
for job in reminder keepalive; do
  plist="$agents/$label.$job.plist"
  if [[ -f "$plist" ]]; then launchctl bootstrap "$domain" "$plist"; fi
done
if [[ ! -f "$agents/$label.keepalive.plist" ]]; then open -g -n "$dest"; fi

recorder_pid() {
  local pid args
  for pid in $(pgrep -u "$(id -u)" -x Earshot); do
    args=$(ps -ww -p "$pid" -o args=) || continue
    case "$args" in
      "$exe"|"$exe --no-handoff") echo "$pid"; return 0 ;;
      */Earshot|*/Earshot\ --no-handoff) echo "Wrong recorder running at $args. Expected $exe." >&2; return 2 ;;
    esac
  done
  return 1
}
for _ in $(seq 1 60); do
  if pid=$(recorder_pid); then
    sleep 1
    if [[ "$(recorder_pid)" == "$pid" ]]; then echo "running $exe (pid $pid)"; exit 0; fi
  elif [[ $? == 2 ]]; then exit 1
  fi
  sleep 0.25
done
echo "Failed to confirm a running recorder at $exe" >&2
exit 1
