#!/bin/bash
# An offline install with a real pair of signing identities. Never run the
# recorder, deploy an app, use the login keychain or open a window.
set -euo pipefail
umask 077
export LC_ALL=C
cd "$(dirname "$0")/.."
script=${1:-"$PWD/scripts/update.sh"}
tmp=$(mktemp -d)
kc="$tmp/fixture.keychain-db"
cleanup() {
  if [[ -f "$kc" ]]; then security delete-keychain "$kc"; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
pass=$(/usr/bin/openssl rand -hex 20)
security create-keychain -p "$pass" "$kc"
security unlock-keychain -p "$pass" "$kc"
for name in First Second; do
  cat > "$tmp/cert.cnf" <<CONF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Update Fixture $name
[ext]
basicConstraints=critical, CA:false
keyUsage=critical, digitalSignature
extendedKeyUsage=critical, codeSigning
CONF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -config "$tmp/cert.cnf" \
    -keyout "$tmp/key" -out "$tmp/cert" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -out "$tmp/id.p12" -passout "pass:$pass"
  security import "$tmp/id.p12" -k "$kc" -P "$pass" -T /usr/bin/codesign >/dev/null
  /usr/bin/openssl x509 -in "$tmp/cert" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d : > "$tmp/$name"
done
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$kc" >/dev/null
unset pass

# The only executable in each fixture is an idle-check stub.
cc -x c -o "$tmp/idle" - <<'C'
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
int main(int argc, char **argv) {
    const char *error = getenv("idle_error");
    if (error && unlink(error) == 0) return 2;
    return argc == 2 && !strcmp(argv[1], "--update-idle") ? 0 : 2;
}
C
app() {
  local dest=$1 build=$2 signer=$3
  mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
  cp "$tmp/idle" "$dest/Contents/MacOS/Earshot"
  cat > "$dest/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Earshot</string>
<key>CFBundleIdentifier</key><string>local.updatefixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$build</string>
</dict></plist>
PLIST
  cat > "$dest/Contents/Resources/deploy.sh" <<'DEPLOY'
set -eu
[[ -d "$1" && "$2" == --update && "$3" == "$HOME/Old.app" ]]
[[ "$(cat "$state/state")" == installing ]]
echo "deploy received verified build" > "$HOME/handoff"
DEPLOY
  codesign --force --timestamp=none --keychain "$kc" --sign "$(cat "$tmp/$signer")" "$dest"
  codesign --verify --strict "$dest"
}
fixture="$tmp/Fixture Home"
app "$fixture/Old.app" 8 First
app "$fixture/Match.app" 9 First
app "$fixture/Other.app" 9 Second

export HOME="$fixture" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
root="$HOME/Library/Application Support/Earshot/Updates"
export state="$root"
if grep -q '^base="\$root/public"' "$script"; then state="$root/public"; fi
if grep -q '^base="\$root/graymade"' "$script"; then state="$root/graymade"; fi
mkdir -p "$state" "$tmp/release/scripts"
cat > "$tmp/release/scripts/build.sh" <<'BUILD'
set -eu
[[ "$1" == --update-build ]]
echo "fixture build output"
echo "Authorization: Bearer hide-this" >&2
echo "https://user:hide-this@example.invalid/path" >&2
if [[ "$candidate" == Broken ]]; then echo "fixture compilation failed" >&2; exit 7; fi
mkdir -p build
ditto "$HOME/$candidate.app" build/Earshot.app
BUILD
git init -q -b main "$tmp/release"
git -C "$tmp/release" add scripts/build.sh
git -C "$tmp/release" -c user.name=Fixture -c user.email=fixture.invalid commit -qm Fixture
git clone -q --bare --no-local "$tmp/release" "$root/source.git"
git -C "$root/source.git" remote set-url origin "$(sed -n 's/^origin=//p' "$script")"
rev=$(git -C "$tmp/release" rev-parse HEAD)
# Isolate failure recovery from real processes and LaunchServices.
export BASH_ENV="$tmp/isolate"
printf '%s\n' 'pgrep() { return 1; }' 'open() { :; }' > "$BASH_ENV"
log="$HOME/Library/Logs/Earshot/update.log"
run_install() {
  local result=0
  candidate=$1 idle_error="$tmp/idle_error" /bin/bash "$script" install "$rev" 9 "$HOME/Old.app" || result=$?
  echo "${4:-$1} candidate: exit $result, state $(cat "$state/state")"
  [[ "$result" == "$2" && "$(cat "$state/state")" == "$3" ]]
}
run_install Match 0 updated
grep -q 'deploy received verified build' "$HOME/handoff"
grep -q 'fixture build output' "$log"
grep -q 'valid on disk' "$log"
[[ "$(stat -f %Lp "$log")" == 600 ]]
if grep -q 'hide-this' "$log"; then exit 1; fi
mv "$HOME/handoff" "$HOME/first-handoff"
echo "old log sentinel" >> "$log"
run_install Other 1 signature
[[ ! -e "$HOME/handoff" ]]
grep -qi 'certificate' "$log"
if grep -Eq 'old log sentinel|hide-this' "$log"; then exit 1; fi
run_install Broken 1 failed
[[ ! -e "$HOME/handoff" ]]
grep -q 'fixture compilation failed' "$log"
if grep -Eq 'verifying|hide-this' "$log"; then exit 1; fi
touch "$tmp/idle_error"
run_install Match 1 failed "Idle error"
[[ ! -e "$HOME/handoff" ]]
grep -q 'Idle check failed with exit code 2' "$log"
echo 'PASS signed install through deploy, mismatched signer refused, build and idle errors logged, private log replaced and redacted'
