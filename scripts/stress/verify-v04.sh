#!/bin/bash
# v0.4 checks: self-test, SIGTERM, recording under launchd with maintenance passes, kill -9 relaunch.
# Writes into ~/Documents/Earshot: snapshot it first and move test folders to the Trash after.
# Mutes system output only while a speech clip plays (nothing is heard).
set -u
APP=/Applications/Earshot.app
[[ -d "$APP" ]] || APP="$HOME/Applications/Earshot.app"
LOG=~/Library/Logs/Earshot/earshot.log
D=com.samgray.earshot
AGENT="gui/$(id -u)/com.samgray.earshot.keepalive"
TMP=$(mktemp -d)
WAS_MUTED=$(osascript -e 'output muted of (get volume settings)')
mark() { echo "=== $(date +%T) $*" | tee -a "$LOG"; }
# The main copy has no arguments (under launchd its command line is "Contents/MacOS/Earshot"); helpers do.
main_pid() { for p in $(pgrep -x Earshot); do case "$(ps -ww -o args= -p "$p")" in */Earshot|*/Earshot\ --no-handoff) echo "$p"; return ;; esac; done; }
cleanup() {
  osascript -e "set volume output muted $WAS_MUTED"
  for k in extraCallApps maintenanceSeconds retryBackoffSeconds; do defaults delete $D $k 2>/dev/null; done
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

defaults write $D notesEnabled -bool false
say -o "$TMP/speech.aiff" "[[slnc 500]] This is the Earshot launch agent test. Please send the February plan by Friday. \
The pricing page moves forward and the help center moves back. We will review the slides on Wednesday."

mark "V1 self-test"
open -g -n "$APP" --args --selftest
until grep -q "selftest finished" <(tail -3 "$LOG"); do sleep 2; done
grep -E "RESULT|FAIL|WARN" ~/Library/Logs/Earshot/selftest.txt

mark "V2 SIGTERM"
defaults write $D maintenanceSeconds -float 30
defaults write $D retryBackoffSeconds -float 20
P=$(main_pid); kill -TERM "$P"; sleep 15
mark "V2 after TERM + 15 s: $(main_pid || echo 'not running (expected)')"
launchctl kickstart "$AGENT"; sleep 4
mark "V2 after kickstart: pid $(main_pid)"

mark "V3 speech recording under launchd, spanning maintenance passes"
V3LINE=$(wc -l < "$LOG")
defaults write $D extraCallApps -array com.samgray.earshot
open -g -n "$APP" --args --holdmic 70
sleep 15
osascript -e "set volume output muted true"
afplay "$TMP/speech.aiff"
osascript -e "set volume output muted $WAS_MUTED"
until tail -n +"$V3LINE" "$LOG" | grep -qE "transcript ready|discarded"; do sleep 3; done
sleep 2

mark "V4 kill -9 mid-recording"
open -g -n "$APP" --args --holdmic 50
sleep 30
P=$(main_pid); mark "V4 kill -9 pid $P"; kill -9 "$P"
for i in $(seq 1 30); do sleep 1; N=$(main_pid); [ -n "$N" ] && [ "$N" != "$P" ] && break; done
mark "V4 relaunched by launchd after ${i}s: pid $(main_pid)"
while pgrep -f "Earshot --holdmic" >/dev/null; do sleep 1; done
sleep 50
mark "verify done"
