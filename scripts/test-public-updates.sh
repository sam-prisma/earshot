#!/bin/bash
# Exercise the bundled check against two unrelated local histories, with no network.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
root="$HOME/Library/Application Support/Earshot/Updates"
repo="$root/source.git"
legacy="$tmp/previous"
public="$tmp/public"
mkdir -p "$root/public"

# Use the actual check with a fixture origin and only the local file transport.
digest=$(printf '%s' "$legacy" | shasum -a 256 | awk '{print $1}')
sed -e "s|^origin=.*|origin=\"$public\"|" -e "s/^legacy_digest=.*/legacy_digest=$digest/" \
    -e 's/protocol.https.allow=always/protocol.file.allow=always/' scripts/update.sh > "$tmp/check"
grep -Fqx "origin=\"$public\"" "$tmp/check"
grep -Fq 'protocol.file.allow=always' "$tmp/check"
check() {
  local result=0
  /bin/bash "$tmp/check" check 9 || result=$?
  [[ "$result" == "$2" && "$(cat "$root/public/state")" == "$1" ]]
}
release() {
  local dir=$1 number=$2
  mkdir -p "$dir/Resources"
  if [[ ! -d "$dir/.git" ]]; then git init -q -b main "$dir"; fi
  plutil -create xml1 "$dir/Resources/Info.plist"
  plutil -insert CFBundleVersion -string "$number" "$dir/Resources/Info.plist"
  plutil -insert CFBundleShortVersionString -string "1.0.$number" "$dir/Resources/Info.plist"
  echo "- Fixture build $number" > "$dir/CHANGELOG.md"
  git -C "$dir" add Resources/Info.plist CHANGELOG.md
  git -C "$dir" -c user.name=Fixture -c user.email=fixture.invalid commit -qm "Build $number"
}

release "$legacy" 99
git clone -q --bare "$legacy" "$repo"
printf '%s\n' "$(git -C "$repo" rev-parse main)" 99 1.0.99 "Old offer" > "$root/offer"
echo installing > "$root/state"
cp "$root/offer" "$root/public/offer"

# A credential challenge must never invoke the user's helpers or askpass.
cat > "$tmp/prompt" <<EOF
#!/bin/sh
touch "$tmp/prompted"
exit 1
EOF
chmod +x "$tmp/prompt"
export GIT_ASKPASS="$tmp/prompt" SSH_ASKPASS="$tmp/prompt"
git -C "$repo" config credential.helper "$tmp/prompt"
git -C "$repo" config core.askPass "$tmp/prompt"
sed '/^if \[\[ ! -e "\$repo"/,$d' "$tmp/check" > "$tmp/challenge"
cat >> "$tmp/challenge" <<'PROBE'
printf 'protocol=https\nhost=example.invalid\n\n' | git_repo credential fill
PROBE
if /bin/bash "$tmp/challenge" probe > "$tmp/refusal" 2>&1; then exit 1; fi
grep -Eiq 'password|credential|prompt|username' "$tmp/refusal"
[[ ! -e "$tmp/prompted" ]]

check unavailable 1
[[ "$(git -C "$repo" remote get-url origin)" == "$public" && ! -e "$root/public/offer" ]]
[[ "$(cat "$root/state")" == installing ]]
if git -C "$repo" rev-parse --verify main >/dev/null 2>&1; then exit 1; fi
release "$public" 9
check current 0
[[ ! -e "$root/public/offer" ]]
release "$public" 10
check available 0
[[ "$(head -1 "$root/public/offer")" == "$(git -C "$public" rev-parse main)" ]]
[[ "$(sed -n '2p' "$root/public/offer")" == 10 ]]
git -C "$public" update-ref refs/heads/main HEAD^
check history 1
git -C "$repo" remote set-url origin "$tmp/unexpected"
check source 1
[[ "$(git -C "$repo" remote get-url origin)" == "$tmp/unexpected" ]]
[[ ! -e "$root/public/offer" && ! -e "$tmp/prompted" ]]
mv "$repo" "$tmp/unexpected.git"
check current 0
[[ "$(git -C "$repo" remote get-url origin)" == "$public" && ! -e "$tmp/prompted" ]]
echo "PASS cache migration, missing site, no credential prompts, public builds, history and remote guards, fresh cache"
