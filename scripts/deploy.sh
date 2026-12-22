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
update=false
if [[ "${2:-}" == --update ]]; then
  update=true
  [[ "$3" == "$dest" || "$3" == "$user_app" ]] || { echo "Update must start from an installed copy." >&2; exit 1; }
fi
stage=$(mktemp -d "$(dirname "$dest")/.earshot.XXXXXXXX")
rollback=false
swapped=false
finish() {
  local result=$?
  trap - EXIT
  if $rollback; then
    echo "Install failed. Restoring the previous version." >&2
    for job in reminder keepalive; do
      launchctl bootout "$domain/$label.$job" 2>/dev/null || true
    done
    if $swapped; then mv "$dest" "$stage/failed.app"; fi
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest"; fi
    for job in reminder keepalive; do
      if [[ -f "$stage/$job.plist" ]]; then
        cp "$stage/$job.plist" "$agents/$label.$job.plist"
        launchctl bootstrap "$domain" "$agents/$label.$job.plist" || true
      fi
    done
    if [[ ! -f "$stage/keepalive.plist" ]]; then
      if [[ -d "$dest" ]]; then open -g -n "$dest"; elif [[ -d "$user_app" ]]; then open -g -n "$user_app"; fi
    fi
  fi
  rm -rf "$stage"
  exit "$result"
}
trap finish EXIT
ditto "$source_app" "$stage/new.app"
codesign --verify "$stage/new.app"
for job in reminder keepalive; do
  plist="$agents/$label.$job.plist"
  if [[ -f "$plist" ]]; then cp "$plist" "$stage/$job.plist"; fi
done
# Never signal a recorder during an in-app update. It authorizes the handoff
# itself after checking its queues. Recheck for new calls after staging.
if $update && ! "$3/Contents/MacOS/Earshot" --update-idle; then
  echo "Earshot could not confirm it was still idle after staging." >&2
  exit 1
fi
launchctl bootout "$domain/$label.reminder" 2>/dev/null || true
# The web installer requires a manual quit. If a recorder opened during
# compilation, let the existing wait and abort path leave it running.
if ! $update && [[ ${EARSHOT_REQUIRE_QUIT:-0} != 1 ]]; then
  pkill -u "$(id -u)" -x Earshot 2>/dev/null || true
fi
for _ in $(seq 1 50); do pgrep -u "$(id -u)" -x Earshot >/dev/null || break; sleep 0.2; done
if pgrep -u "$(id -u)" -x Earshot >/dev/null; then
  if [[ -f "$stage/reminder.plist" ]]; then launchctl bootstrap "$domain" "$agents/$label.reminder.plist" || true; fi
  echo "Earshot did not quit. Stop it and rerun." >&2
  exit 1
fi
rollback=true
launchctl bootout "$domain/$label.keepalive" 2>/dev/null || true
if [[ -d "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
mv "$stage/new.app" "$dest"
swapped=true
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
deadline=$((SECONDS + 15))
while (( SECONDS < deadline )); do
  if pid=$(recorder_pid); then
    sleep 1
    if [[ "$(recorder_pid)" == "$pid" ]]; then
      rollback=false
      if [[ "$dest" != "$user_app" ]]; then rm -rf "$user_app"; fi
      echo "running $exe (pid $pid)"
      exit 0
    fi
  elif [[ $? == 2 ]]; then exit 1
  fi
  sleep 0.25
done
echo "Failed to confirm a running recorder at $exe" >&2
exit 1
