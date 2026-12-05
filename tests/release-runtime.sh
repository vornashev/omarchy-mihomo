#!/bin/bash
# Exercise the release installer offline, using the native release build.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
build=${1:-$repo/target/release}
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
testhome="$testdir/user home"
assets="$testdir/assets"
mkdir -p "$assets" "$testdir/bin" "$testhome"
arch=$(uname -m)
version=$(jq -er .version "$repo/manifest.json")
for bin in omm omarchy-mihomod; do
  cp "$build/$bin" "$assets/$bin-linux-$arch"
done
(cd "$assets" && sha256sum *-linux-* | jq -Rn --arg tag "v$version" '
  {tag_name:$tag, draft:false, prerelease:false, immutable:true,
   assets:[inputs | capture("^(?<hash>[0-9a-f]+)  (?<name>.+)$")
           | {name, state:"uploaded", digest:("sha256:"+.hash)}]}') > "$assets/release.json"

cat > "$testdir/bin/curl" <<'STUB'
#!/bin/bash
set -eu
url=${@: -3:1}
[[ ${@: -2:1} == -o ]]
case "$url" in
  "https://api.github.com/repos/vornashev/omarchy-mihomo/releases/tags/v$VERSION") file=release.json ;;
  "https://github.com/vornashev/omarchy-mihomo/releases/download/v$VERSION/"*) file=${url##*/} ;;
  *) exit 22 ;;
esac
cp "$ASSETS/$file" "${@: -1}"
STUB
cat > "$testdir/bin/systemctl" <<'STUB'
#!/bin/bash
set -eu
case "$*" in
  "--user show -p LoadState --value omarchy-mihomod.service") echo "${UNIT_STATE:-not-found}" ;;
  "is-active --quiet clash-verge-service.service") exit 3 ;;
  "--user restart omarchy-mihomod.service") [[ ! -e $HOME/fail-restart ]] ;;
  "--user daemon-reload"|"--user enable omarchy-mihomod.service"|"--user enable omarchy-mihomo-core.service"|"--user start omarchy-mihomod.service") ;;
  *) echo "Unexpected systemctl call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$testdir/bin/"*
run() {
  env -i HOME="$testhome" PATH="$testdir/bin:/usr/bin:/bin" VERSION="$version" ASSETS="$assets" UNIT_STATE="${UNIT_STATE:-not-found}" \
    bash "$repo/packaging/install.sh" "$@"
}
must_fail() {
  if run --release >"$testdir/log" 2>&1; then echo "Unexpected successful installation" >&2; exit 1; fi
  grep -F "$1" "$testdir/log"
}

[[ $(run --release-status) == install ]]
[[ $(UNIT_STATE=loaded run --release-status) == start ]]
cp "$assets/release.json" "$assets/original.json"
jq '.immutable = false' "$assets/original.json" > "$assets/release.json"
must_fail 'Expected a published immutable release'
jq 'del(.assets[0].digest)' "$assets/original.json" > "$assets/release.json"
must_fail 'Missing SHA-256'
mv "$assets/original.json" "$assets/release.json"

echo damaged >> "$assets/omarchy-mihomod-linux-$arch"
must_fail 'SHA-256 mismatch'
[[ ! -e "$testhome/.local/bin/omm" && ! -e "$testhome/.local/bin/omarchy-mihomod" ]]
cp "$build/omarchy-mihomod" "$assets/omarchy-mihomod-linux-$arch"

touch "$testhome/fail-restart"
must_fail 'daemon failed to start'
[[ $(run --release-status) == update ]]
rm "$testhome/fail-restart"
run --release
for bin in omm omarchy-mihomod; do cmp "$build/$bin" "$testhome/.local/bin/$bin"; done
for unit in "$repo"/packaging/systemd/*.service; do cmp "$unit" "$testhome/.config/systemd/user/${unit##*/}"; done
[[ $(run --release-status) == start ]]
mv "$assets" "$testdir/offline"
run --release
echo 'Release install, verification, retry and offline restart passed.'
