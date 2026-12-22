#!/bin/bash
# Bundled with the installed app. Only an explicit install builds downloaded code.
set -euo pipefail
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
origin=https://github.com/graymade/earshot
previous_origin=https://github.com/sam-prisma/earshot
root="$HOME/Library/Application Support/Earshot/Updates"
repo="$root/source.git"
base="$root/graymade"
mode=$1
previous=${4:-}
mkdir -p "$base"
cd "$base"
log=
if [[ "$mode" == install ]]; then
  log="$HOME/Library/Logs/Earshot/update.log"
  mkdir -p "${log%/*}"
  mv -f "$(mktemp "$log.XXXXXXXX")" "$log"
fi
status() {
  printf '%s\n' "$1" > "$base/state.tmp"
  mv "$base/state.tmp" "$base/state"
  if [[ -n "$log" ]]; then echo "Update: $1" >> "$log"; fi
}
# Only install commands go through this pipe. Keep authentication and fetch
# output out of the log, and filter credential-like diagnostics before writing.
logged() {
  "$@" 2>&1 | LC_ALL=C awk '
    tolower($0) ~ /authorization|cookie|bearer|password|credential|secret|token|api[_-]?key|gh[pousr]_|github_pat_|:\/\/[^[:space:]]*[@?]/ { print "[redacted]"; next }
    { print }
  ' >> "$log"
}
fail() { status "$1"; exit 1; }
work=$(mktemp -d "$base/work.XXXXXXXX")
cleanup() {
  local result=$?
  rm -rf "$work"
  if (( result != 0 )); then
    if [[ "$mode" == install && -d "$previous" ]]; then
      running=false
      for pid in $(pgrep -u "$(id -u)" -x Earshot); do
        case "$(ps -ww -p "$pid" -o args=)" in */Earshot|*/Earshot\ --no-handoff) running=true ;; esac
      done
      if ! $running; then open -g -n "$previous" || true; fi
    fi
    case "$(cat "$base/state" 2>/dev/null)" in checking|building|verifying|ready|installing) status failed ;; esac
  fi
}
trap cleanup EXIT
if [[ "$mode" == check ]]; then status checking; rm -f "$base/offer"; fi
xcode-select -p >/dev/null 2>&1 || fail tools
command -v git >/dev/null && command -v swift >/dev/null || fail tools
swift --version 2>/dev/null | awk '/Swift version/{split($0,v,"Swift version ");split(v[2],a,"."); if (a[1]>6 || (a[1]==6 && a[2]>=2)) ok=1} END{exit !ok}' || fail tools
# A public check never needs credentials. Isolate Git from the login environment,
# global helpers and .netrc, including when GitHub refuses an unpublished URL.
anonymous_git() {
  env -i PATH="$PATH" HOME="$work" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS= git \
    -c core.hooksPath=/dev/null -c core.askPass= -c credential.helper= -c credential.interactive=false \
    -c http.followRedirects=false -c protocol.allow=never -c protocol.https.allow=always "$@"
}
git_repo() { anonymous_git -C "$repo" "$@"; }
if [[ ! -e "$repo" && "$mode" == check ]]; then
  anonymous_git init -q --bare -b main --template= "$work/new.git"
  anonymous_git -C "$work/new.git" remote add origin "$origin"
  mv "$work/new.git" "$repo"
fi
[[ ! -L "$repo" && -f "$repo/HEAD" && "$(git_repo rev-parse --is-bare-repository)" == true ]] || fail source
cached=$(git_repo config --local --get-all remote.origin.url) || fail source
# A move of the same public history. Never reset the old tip or accept a
# changed remote during installation. Mark this cache only after a good fetch.
migrating=false
if [[ "$cached" != "$origin" ]]; then
  [[ "$mode" == check && "${cached%.git}" == "$previous_origin" && ! -e "$repo/graymade-origin" ]] || fail source
  migrating=true
fi
[[ "$(git_repo remote get-url origin)" == "$cached" ]] || fail source
[[ "$(git_repo ls-remote --get-url "$origin")" == "$origin" ]] || fail source
if [[ "$mode" == check ]]; then
  git_repo -c http.lowSpeedLimit=1 -c http.lowSpeedTime=20 \
    fetch -q --no-tags --no-recurse-submodules "$origin" refs/heads/main 2>/dev/null || fail unavailable
  rev=$(git_repo rev-parse --verify 'FETCH_HEAD^{commit}')
  old=$(git_repo rev-parse --verify refs/heads/main 2>/dev/null || true)
  if [[ -n "$old" ]]; then git_repo merge-base --is-ancestor "$old" "$rev" || fail history; fi
  if $migrating; then git_repo remote set-url origin "$origin"; fi
  [[ "$(git_repo remote get-url origin)" == "$origin" ]] || fail source
  touch "$repo/graymade-origin"
  git_repo update-ref refs/heads/main "$rev" "$old"
  git_repo show "$rev:Resources/Info.plist" > "$work/info"
  number=$(plutil -extract CFBundleVersion raw "$work/info")
  version=$(plutil -extract CFBundleShortVersionString raw "$work/info")
  [[ "$number" =~ ^[0-9]+$ && "$version" =~ ^[0-9.]+$ ]] || fail source
  if (( number <= $2 )); then status current; exit 0; fi
  summary=$(git_repo show "$rev:CHANGELOG.md" 2>/dev/null | awk '/^- / && !seen { print substr($0,3,180); seen=1 }' || true)
  printf '%s\n' "$rev" "$number" "$version" "$summary" > "$base/offer.tmp"
  mv "$base/offer.tmp" "$base/offer"
  status available
  exit 0
fi

[[ "$mode" == install && "$2" =~ ^[0-9a-f]{40}$ && "$3" =~ ^[0-9]+$ ]] || fail source
rev=$2
number=$3
app=$4
[[ "$(git_repo rev-parse refs/heads/main)" == "$rev" ]] || fail source
installed=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
(( number > installed )) || fail current
available=$(df -Pk "$base" | awk 'END{print $4}')
(( available >= 3*1024*1024 )) || fail space
status building
mkdir "$work/source"
archive() { git_repo archive "$rev" | tar -xf - -C "$work/source"; }
logged archive || fail failed
(cd "$work/source" && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
  GIT_ASKPASS= SSH_ASKPASS= logged /bin/bash scripts/build.sh --update-build) || fail failed
status verifying
new="$work/source/build/Earshot.app"
identifier=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist") || fail failed
if [[ -z "$identifier" || ! -x "$new/Contents/MacOS/Earshot" || ! -x "$app/Contents/MacOS/Earshot" ||
      ! -r "$app/Contents/Resources/deploy.sh" ||
      "$(plutil -extract CFBundleVersion raw "$new/Contents/Info.plist")" != "$number" ||
      "$(plutil -extract CFBundleIdentifier raw "$new/Contents/Info.plist")" != "$identifier" ]]; then
  echo "Incomplete app or unexpected build number or bundle identifier." >> "$log"
  fail failed
fi
logged codesign --verify --strict --verbose=2 "$new" || fail failed
# Without the equals sign codesign treats the prefix as another app path.
logged codesign -d --extract-certificates="$work/old-" "$app" || fail signature
logged codesign -d --extract-certificates="$work/new-" "$new" || fail signature
if [[ ! -s "$work/old-0" || ! -s "$work/new-0" ]] || ! cmp -s "$work/old-0" "$work/new-0"; then
  echo "Signing certificates are missing or do not match." >> "$log"
  fail signature
fi

# The recorder rechecks its whole queue on its main loop, then exits cleanly.
# A call that began during compilation also blocks deployment after a manual quit.
status ready
until logged "$app/Contents/MacOS/Earshot" --update-idle; do
  result=$?
  if (( result != 1 )); then
    echo "Idle check failed with exit code $result." >> "$log"
    fail failed
  fi
  sleep 2
done
status installing
logged /bin/bash "$app/Contents/Resources/deploy.sh" "$new" --update "$app" || fail failed
rm -f "$base/offer"
status updated
