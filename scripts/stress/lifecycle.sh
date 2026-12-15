#!/bin/bash
# Live lifecycle stress tests. Writes into ~/Documents/Earshot: snapshot it first, Trash test folders after. Earshot's own helper (--holdmic) plays the call app.
APP=/Applications/Earshot.app
[[ -d "$APP" ]] || APP="$HOME/Applications/Earshot.app"
LOG=~/Library/Logs/Earshot/earshot.log
D=com.samgray.earshot
mark() { echo "=== $(date +%T) $*" | tee -a "$LOG"; }
main_pid() { for p in $(pgrep -x Earshot); do case "$(ps -ww -o args= -p "$p")" in */Earshot|*/Earshot\ --no-handoff) echo "$p"; return ;; esac; done; }
helper() { open -g -n "$APP" --args --holdmic "$1"; }
wait_helper_gone() { while pgrep -f "Earshot --holdmic" >/dev/null; do sleep 1; done; }

cleanup() { defaults delete $D notesEnabled 2>/dev/null; defaults delete $D extraCallApps 2>/dev/null; defaults delete $D startHoldSeconds 2>/dev/null; defaults delete $D endGraceSeconds 2>/dev/null; }
trap cleanup EXIT INT TERM

defaults write $D notesEnabled -bool false
defaults write $D extraCallApps -array com.samgray.earshot

# L1: SIGKILL mid-recording, relaunch while helper alive, then recover
mark "L1 start: kill -9 mid-recording"
helper 120; sleep 90
P=$(main_pid); mark "L1 kill -9 main pid $P"; kill -9 "$P"; sleep 2
DIR=~/Documents/Earshot/Audio/$(ls -t ~/Documents/Earshot/Audio | head -1)
afinfo "$DIR/me.caf" | grep -E "estimated duration|audio packets" ; afinfo "$DIR/them.caf" | grep -E "estimated duration|audio packets"
mark "L1 relaunch while helper alive"; open -g "$APP"; sleep 4; mark "L1 main running after relaunch: $(main_pid || echo none)"
wait_helper_gone; sleep 1
mark "L1 relaunch after helper exit"; [ -z "$(main_pid)" ] && open -g "$APP"; sleep 20

# L2: SIGTERM (what build.sh --install sends) mid-recording
mark "L2 start: SIGTERM mid-recording"
helper 40; sleep 25
P=$(main_pid); mark "L2 SIGTERM main pid $P"; kill -TERM "$P"; sleep 3
mark "L2 main after TERM: $(main_pid || echo gone)"
wait_helper_gone; open -g "$APP"; sleep 15

# L3: 30 s gap (under the 45 s grace) stays one recording; ~65 s gap splits
mark "L3 start: gap test"
helper 20; sleep 50; helper 20; sleep 85; helper 20; sleep 75
mark "L3 done"

# L4: churn, 12 fast cycles with short hold and grace
defaults write $D startHoldSeconds -float 2; defaults write $D endGraceSeconds -float 4
sleep 3
P=$(main_pid); mark "L4 before: rss $(ps -o rss= -p $P)"
for i in $(seq 1 12); do helper 9; sleep 18; done
sleep 10
mark "L4 after: rss $(ps -o rss= -p $P)"
mark "lifecycle done"
