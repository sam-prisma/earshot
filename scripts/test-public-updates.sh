#!/bin/bash
# Check-only fixtures. No network, app launch, signing, install or deploy.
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
mkdir -p "$root"

grep -Fqx 'origin=https://github.com/graymade/earshot' scripts/update.sh
grep -Fqx 'previous_origin=https://github.com/sam-prisma/earshot' scripts/update.sh
grep -Fq 'http.followRedirects=false' scripts/update.sh
grep -Fq 'swift build -c release --disable-automatic-resolution' scripts/build.sh
# Exercise the published 0.9.1 check if its history is available. A source
# archive without .git can still exercise the two addresses and migration.
if git show ea81086:scripts/update.sh > "$tmp/old" 2>/dev/null; then
  grep -Fqx 'origin=https://github.com/sam-prisma/earshot' "$tmp/old"
  echo 'Using the original 0.9.1 updater'
else
  sed -e 's|^base=.*|base="$root/public"|' -e '/^  touch ".*graymade-origin"/d' scripts/update.sh > "$tmp/old"
fi
sed -e "s|^origin=.*|origin=\"$legacy\"|" -e 's/protocol.https.allow=always/protocol.file.allow=always/' "$tmp/old" > "$tmp/check-old"
sed -e "s|^origin=.*|origin=\"$public\"|" -e "s|^previous_origin=.*|previous_origin=\"$legacy\"|" \
    -e 's/protocol.https.allow=always/protocol.file.allow=always/' scripts/update.sh > "$tmp/check"
for script in "$tmp/check" "$tmp/check-old"; do
  grep -Fq 'protocol.file.allow=always' "$script"
  ! grep -Fq 'protocol.https.allow=always' "$script" || exit 1
done
check() {
  local result=0
  /bin/bash "$tmp/check" check 10 || result=$?
  [[ "$result" == "$2" && "$(cat "$root/graymade/state")" == "$1" ]]
}
release() {
  local dir=$1 number=$2
  mkdir -p "$dir/Resources" "$dir/scripts"
  if [[ ! -d "$dir/.git" ]]; then git init -q -b main "$dir"; fi
  plutil -create xml1 "$dir/Resources/Info.plist"
  plutil -insert CFBundleVersion -string "$number" "$dir/Resources/Info.plist"
  plutil -insert CFBundleShortVersionString -string "0.$number.0" "$dir/Resources/Info.plist"
  echo "- Fixture build $number" > "$dir/CHANGELOG.md"
  cp scripts/update.sh "$dir/scripts/update.sh"
  git -C "$dir" add Resources/Info.plist CHANGELOG.md scripts/update.sh
  git -C "$dir" -c user.name=Fixture -c user.email=fixture.invalid commit -qm "Build $number"
}
release "$legacy" 9
/bin/bash "$tmp/check-old" check 9
[[ "$(cat "$root/public/state")" == current ]]
release "$legacy" 10
/bin/bash "$tmp/check-old" check 9
tip=$(git -C "$legacy" rev-parse main)
[[ "$(head -1 "$root/public/offer")" == "$tip" && "$(sed -n '2p' "$root/public/offer")" == 10 ]]
git -C "$repo" show "$tip:scripts/update.sh" | cmp - scripts/update.sh
echo 'PASS build 9 receives build 10 with the new updater at the old address'

# Never invoke credentials or carry a pending approval across this move.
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
echo "printf 'protocol=https\\nhost=example.invalid\\n\\n' | git_repo credential fill" >> "$tmp/challenge"
if /bin/bash "$tmp/challenge" probe > "$tmp/refusal" 2>&1; then exit 1; fi
grep -Eiq 'password|credential|prompt|username' "$tmp/refusal"
[[ ! -e "$tmp/prompted" ]]

check unavailable 1
[[ "$(git -C "$repo" rev-parse main)" == "$tip" && "$(git -C "$repo" remote get-url origin)" == "$legacy" ]]
release "$public" 11
check history 1
[[ "$(git -C "$repo" rev-parse main)" == "$tip" && ! -e "$root/graymade/offer" ]]
mv "$public" "$tmp/unrelated"
git clone -q --no-local "$legacy" "$public"
release "$public" 11
check available 0
[[ "$(git -C "$repo" remote get-url origin)" == "$public" ]]
[[ "$(head -1 "$root/graymade/offer")" == "$(git -C "$public" rev-parse main)" ]]
[[ "$(sed -n '2p' "$root/graymade/offer")" == 11 && "$(head -1 "$root/public/offer")" == "$tip" ]]
echo 'PASS new updater checks build 10 to 11, keeps history and isolates previous offers'
git -C "$public" update-ref refs/heads/main HEAD^
check history 1
for bad in "$tmp/unexpected" "$legacy"; do
  git -C "$repo" remote set-url origin "$bad"
  check source 1
  [[ "$(git -C "$repo" remote get-url origin)" == "$bad" ]]
done
[[ ! -e "$root/graymade/offer" && ! -e "$tmp/prompted" ]]
mv "$repo" "$tmp/retired.git"
check current 0
[[ "$(git -C "$repo" remote get-url origin)" == "$public" && ! -e "$tmp/prompted" ]]
echo 'PASS unrelated history, rollback, wrong address and second migration refused, fresh cache accepted'
