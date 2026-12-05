#!/bin/bash
# Stage both native executables from the widget's version of the Linux release.
set -euo pipefail

version=${1:?expected version}
dest=${2:?expected staging directory}
arch=$(uname -m)
case "$arch" in x86_64|aarch64) ;; *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; esac
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid release version: $version" >&2; exit 1; }

repo=vornashev/omarchy-mihomo
tag="v$version"
download=(curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 --retry 2)
"${download[@]}" "https://api.github.com/repos/$repo/releases/tags/$tag" -o "$dest/release.json"
jq -e --arg tag "$tag" '.tag_name == $tag and .immutable == true and .draft == false and .prerelease == false' "$dest/release.json" >/dev/null || {
  echo "Expected a published immutable release for $tag" >&2
  exit 1
}

for bin in omm omarchy-mihomod; do
  asset="$bin-linux-$arch"
  digest=$(jq -er --arg name "$asset" '
    [.assets[] | select(.name == $name and .state == "uploaded")] | select(length == 1)
    | .[0].digest | capture("^sha256:(?<hash>[0-9a-f]{64})$").hash
  ' "$dest/release.json") || { echo "Missing SHA-256 for $asset in $tag" >&2; exit 1; }
  "${download[@]}" "https://github.com/$repo/releases/download/$tag/$asset" -o "$dest/$bin"
  (cd "$dest" && printf '%s  %s\n' "$digest" "$bin" | sha256sum --check --status) || {
    echo "SHA-256 mismatch for $asset" >&2
    exit 1
  }
done

for bin in omm omarchy-mihomod; do
  chmod 755 "$dest/$bin"
  [[ $("$dest/$bin" --version) == "$bin $version" ]] || { echo "Unexpected binary version for $bin" >&2; exit 1; }
done
