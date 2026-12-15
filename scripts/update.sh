#!/bin/bash
# Bundled with the installed app. Only an explicit install builds downloaded code.
set -euo pipefail
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
export GCM_INTERACTIVE=Never GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1
unset GIT_TRACE GIT_TRACE_CURL GIT_CURL_VERBOSE GIT_TRACE_PACKET GH_DEBUG GIT_TRACE2 GIT_TRACE2_EVENT GIT_TRACE2_PERF
origin=https://github.com/graymade/earshot
base="$HOME/Library/Application Support/Earshot/Updates"
repo="$base/source.git"
mode=$1
previous=${4:-}
# Git only gets credentials on its private stdin/stdout pipe. Never store or erase them.
if [[ "$mode" == credential ]]; then
  [[ "$2" == get ]] || exit 0
  if [[ "$account" == git-default ]]; then
    unset GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GIT_DIR GIT_CONFIG_PARAMETERS
    printf 'url=%s\n\n' "$origin" | git -C / credential fill 2>/dev/null
  else
    printf 'username=x-access-token\npassword='
    gh auth token --hostname github.com --user "$account" 2>/dev/null
  fi
  exit 0
fi

mkdir -p "$base"
cd "$base"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export helper="$0"
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
status() { printf '%s\n' "$1" > "$base/state.tmp"; mv "$base/state.tmp" "$base/state"; }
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
xcode-select -p >/dev/null 2>&1 || fail tools
command -v git >/dev/null && command -v swift >/dev/null || fail tools
swift --version 2>/dev/null | awk '/Swift version/{split($0,v,"Swift version ");split(v[2],a,"."); if (a[1]>6 || (a[1]==6 && a[2]>=2)) ok=1} END{exit !ok}' || fail tools
git_repo() { git -C "$repo" -c core.hooksPath=/dev/null -c http.followRedirects=false -c protocol.allow=never -c protocol.https.allow=always "$@"; }
if [[ ! -e "$repo" && "$mode" == check ]]; then
  git init -q --bare -b main --template= "$work/new.git"
  git -C "$work/new.git" remote add origin "$origin"
  mv "$work/new.git" "$repo"
fi
[[ ! -L "$repo" && -f "$repo/HEAD" && "$(git_repo rev-parse --is-bare-repository)" == true &&
   "$(git_repo config --local --get-all remote.origin.url)" == "$origin" &&
   "$(git_repo remote get-url origin)" == "$origin" ]] || fail source

fetch_main() {
  error=$(git_repo -c credential.helper= -c "credential.helper=$1" -c http.lowSpeedLimit=1 -c http.lowSpeedTime=20 \
    fetch -q --no-tags --no-recurse-submodules "$origin" refs/heads/main 2>&1)
}
if [[ "$mode" == check ]]; then
  status checking
  if ! fetch_main ""; then
    grep -Eiq 'could not resolve|couldn.t connect|failed to connect|timed out|operation too slow|network is unreachable' <<<"$error" && fail offline
    # A public repository needs no account or gh. Only try credentials after a refusal.
    grep -Eiq 'username|password|authentication|repository not found|403|401|404|access denied' <<<"$error" || fail failed
    signed_in=false
    found=false
    export account=git-default
    if /bin/bash "$helper" credential get >/dev/null 2>&1; then
      signed_in=true
      if fetch_main '!/bin/bash "$helper" credential'; then found=true; fi
    fi
    if ! $found && command -v gh >/dev/null; then
      while IFS= read -r account; do
        [[ -n "$account" ]] || continue
        signed_in=true
        if fetch_main '!/bin/bash "$helper" credential'; then found=true; break; fi
      done < <(gh auth status --hostname github.com --json hosts --jq '.hosts["github.com"][] | .login' 2>/dev/null)
    fi
    if ! $found; then $signed_in && fail denied; fail signin; fi
  fi
  rev=$(git_repo rev-parse --verify 'FETCH_HEAD^{commit}')
  old=$(git_repo rev-parse --verify refs/heads/main 2>/dev/null || true)
  if [[ -n "$old" ]]; then git_repo merge-base --is-ancestor "$old" "$rev" || fail history; fi
  git_repo update-ref refs/heads/main "$rev" "$old"
  git_repo show "$rev:Resources/Info.plist" > "$work/info"
  number=$(plutil -extract CFBundleVersion raw "$work/info")
  version=$(plutil -extract CFBundleShortVersionString raw "$work/info")
  [[ "$number" =~ ^[0-9]+$ && "$version" =~ ^[0-9.]+$ ]] || fail source
  if (( number <= $2 )); then rm -f "$base/offer"; status current; exit 0; fi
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
git_repo archive "$rev" | tar -xf - -C "$work/source"
(cd "$work/source" && /bin/bash scripts/build.sh --update-build) >/dev/null 2>&1 || fail failed
status verifying
new="$work/source/build/Earshot.app"
[[ "$(plutil -extract CFBundleVersion raw "$new/Contents/Info.plist")" == "$number" &&
   "$(plutil -extract CFBundleIdentifier raw "$new/Contents/Info.plist")" == "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" ]] || fail failed
codesign --verify --strict "$new"
codesign -d --extract-certificates "$work/old-" "$app" 2>/dev/null
codesign -d --extract-certificates "$work/new-" "$new" 2>/dev/null
cmp -s "$work/old-0" "$work/new-0" || fail signature

# The recorder rechecks its whole queue on its main loop, then exits cleanly.
# A call that began during compilation also blocks deployment after a manual quit.
status ready
until "$app/Contents/MacOS/Earshot" --update-idle; do sleep 2; done
status installing
/bin/bash "$app/Contents/Resources/deploy.sh" "$new" --update "$app" || fail failed
rm -f "$base/offer"
status updated
