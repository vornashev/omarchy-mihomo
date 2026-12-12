#!/bin/bash
# Install omarchy-mihomo for the current user:
#   binaries      ~/.local/bin/{omm,omarchy-mihomod}
#   core          ~/.local/lib/omarchy-mihomo/mihomo (pinned release, sha256-checked)
#   services      ~/.config/systemd/user/omarchy-mihomo{d,-core}.service
#   shell plugin  ~/.config/omarchy/plugins/vornashev.omarchy-mihomo
#
# The core is enabled but not started while Clash Verge Rev runs: two cores
# with TUN would fight over routes. `omm migrate cvr` does the switch.
#
# Installed by the package as omarchy-mihomo-setup, it does only the
# per-user part: the binaries are in /usr/bin, the services in
# /usr/lib/systemd/user and the plugin in /usr/share/omarchy-mihomo, linked
# into ~/.config/omarchy/plugins. A source install found there is replaced.
#
# A plugin added from the marketplace (`omarchy plugin add`, a git checkout in
# ~/.config/omarchy/plugins) is left as it is: it updates with
# `omarchy plugin update`. This script can run from that checkout; it then
# builds into ~/.cache/omarchy-mihomo instead of the plugin folder.
#
# The widget used to be tema.omarchy-mihomo; its folder is removed and its bar
# entry renamed, keeping the settings.
#
# Options:
#   --release      install verified Linux release assets for the widget
#   --release-status  report install, update or start without changing anything
#   --yes          do not ask; skip steps that need sudo (setcap)
#   --setcap       grant TUN capabilities and Meta DNS permissions (uses sudo)
#   --no-plugin    leave the bar alone
#   --upgrade-core reinstall the core binary even if present
#   --uninstall    stop and remove everything except data (add --purge for data)
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
share="${OMM_SHARE:-/usr/share/omarchy-mihomo}"
# Without sources next to it, this is the packaged omarchy-mihomo-setup.
packaged=0
[[ -f $repo/Cargo.toml ]] || packaged=1
bin_dir="$HOME/.local/bin"
# The package puts omm next to this script, in /usr/bin.
[[ $packaged == 1 ]] && bin_dir=$(cd "$(dirname "$0")" && pwd)
unit_dir="$HOME/.config/systemd/user"
plugin_id="vornashev.omarchy-mihomo"
plugin_dir="$HOME/.config/omarchy/plugins/$plugin_id"
legacy_id="tema.omarchy-mihomo"
legacy_dir="$HOME/.config/omarchy/plugins/$legacy_id"
shell_json="$HOME/.config/omarchy/shell.json"
# A git checkout belongs to `omarchy plugin add` / `update`.
git_plugin=0
[[ -d $plugin_dir/.git && ! -L $plugin_dir ]] && git_plugin=1
core_bin="$HOME/.local/lib/omarchy-mihomo/mihomo"
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/omarchy-mihomo"
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-mihomo"

marker="$(dirname "$core_bin")/native-release"
release=0
yes=0 setcap=ask plugin=1 upgrade_core=0 uninstall=0 purge=0
for arg in "$@"; do
  case "$arg" in
    --release|--release-status) release=$arg; yes=1; plugin=0 ;;
    --yes) yes=1 ;;
    --setcap) setcap=yes ;;
    --no-plugin) plugin=0 ;;
    --upgrade-core) upgrade_core=1 ;;
    --uninstall) uninstall=1 ;;
    --purge) purge=1 ;;
    -h|--help) sed -n '/^# Options:/,/^set -/ { /^#/p; }' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m!!\033[0m %s\n' "$*"; }
ask() {
  [[ $yes == 1 ]] && return 1
  [[ -t 0 ]] || return 1
  read -r -p "$1 [y/N] " answer
  [[ $answer == [yY]* ]]
}

# Existing package/source installations retain their own update mechanism.
release_state() {
  if [[ -f $marker ]]; then
    if [[ $(cat "$marker") == "$version" && -x $bin_dir/omm && -x $bin_dir/omarchy-mihomod &&
          -f $unit_dir/omarchy-mihomod.service && -f $unit_dir/omarchy-mihomo-core.service ]]; then
      echo start
    else
      echo update
    fi
  else
    local load_state
    load_state=$(systemctl --user show -p LoadState --value omarchy-mihomod.service) || [[ $load_state == not-found ]] || return 1
    if [[ $load_state == not-found ]]; then echo install; else echo start; fi
  fi
}

if [[ $release != 0 ]]; then
  [[ $# == 1 ]] || { echo "Use the release option on its own" >&2; exit 2; }
  [[ $packaged == 0 ]] || { echo "Use a marketplace checkout for release binaries" >&2; exit 1; }
  version=$(jq -er .version "$repo/manifest.json")
  if [[ $release == --release-status ]]; then release_state; exit; fi
  mkdir -p "$(dirname "$marker")"
  exec 9>"$marker.lock"
  flock -n 9 || { echo "Another installation is running" >&2; exit 1; }
  state=$(release_state)
  if [[ $state == start ]]; then
    systemctl --user start omarchy-mihomod.service
    exit
  fi
  if [[ $state == install ]]; then
    for existing in "$bin_dir/omm" "$bin_dir/omarchy-mihomod" "$unit_dir/omarchy-mihomod.service" "$unit_dir/omarchy-mihomo-core.service"; do
      [[ ! -e $existing && ! -L $existing ]] || { echo "Existing installation at $existing" >&2; exit 1; }
    done
  fi
fi

if [[ $uninstall == 1 ]]; then
  say "stopping services"
  systemctl --user disable --now omarchy-mihomo-core.service omarchy-mihomod.service 2>/dev/null || true
  helper="$repo/packaging/tun-dns.sh"
  [[ $packaged == 0 ]] || helper="$share/packaging/tun-dns.sh"
  bash "$helper" remove
  rm -f "$unit_dir/omarchy-mihomo-core.service" "$unit_dir/omarchy-mihomod.service"
  systemctl --user daemon-reload
  # The package's own files go with pacman -R.
  [[ $packaged == 1 ]] || rm -f "$bin_dir/omm" "$bin_dir/omarchy-mihomod"
  rm -f "$core_bin" "$(dirname "$core_bin")/mihomo.prev" "$marker"
  if [[ -e $plugin_dir || -L $plugin_dir ]]; then
    say "removing the shell plugin"
    omarchy plugin disable "$plugin_id" >/dev/null 2>&1 || true
    rm -rf "$plugin_dir"
    omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  fi
  if [[ -e $legacy_dir || -L $legacy_dir ]]; then
    omarchy plugin disable "$legacy_id" >/dev/null 2>&1 || true
    rm -rf "$legacy_dir"
  fi
  if [[ $purge == 1 ]]; then
    say "removing data in $data_dir and cache in $cache_dir"
    rm -rf "$data_dir" "$cache_dir"
  else
    echo "data kept in $data_dir (profiles, rules, problems); --purge removes it"
  fi
  exit 0
fi

if [[ $packaged == 1 ]]; then
  # A source install would shadow the package: ~/.local/bin comes first in
  # PATH and units in ~/.config/systemd/user win over /usr/lib.
  for old in "$HOME/.local/bin/omm" "$HOME/.local/bin/omarchy-mihomod" "$unit_dir/omarchy-mihomod.service" "$unit_dir/omarchy-mihomo-core.service"; do
    if [[ -e $old ]]; then
      say "removing the source install's $old"
      rm -f "$old"
    fi
  done
  rm -f "$marker"
  systemctl --user daemon-reload
else
  if [[ $release == --release ]]; then
    mkdir -p "$bin_dir"
    stage=$(mktemp -d "$bin_dir/.omm-release.XXXXXXXX")
    trap 'rm -rf "$stage"' EXIT
    "$repo/packaging/fetch-release.sh" "$version" "$stage"
    # Both files have passed their digest and version checks. Same-filesystem
    # renames also work while the previous daemon is running.
    echo pending > "$marker"
    for bin in omm omarchy-mihomod; do mv -fT "$stage/$bin" "$bin_dir/$bin"; done
  else
    cargo=$(command -v cargo 2>/dev/null || true)
    [[ -x $HOME/.cargo/bin/cargo ]] && cargo="$HOME/.cargo/bin/cargo"
    [[ -n $cargo ]] || { echo "cargo not found (install rustup)" >&2; exit 1; }

    # Building inside ~/.config/omarchy/plugins would leave gigabytes there.
    target_dir="$repo/target"
    [[ $repo == "$HOME/.config/omarchy/plugins/"* ]] && target_dir="${XDG_CACHE_HOME:-$HOME/.cache}/omarchy-mihomo/target"
    target_dir="${CARGO_TARGET_DIR:-$target_dir}"

    say "building (release)"
    CARGO_TARGET_DIR="$target_dir" "$cargo" build --release --locked --manifest-path "$repo/Cargo.toml" -p omm-daemon -p omm-cli

    say "installing binaries to $bin_dir"
    install -Dm755 "$target_dir/release/omm" "$bin_dir/omm"
    install -Dm755 "$target_dir/release/omarchy-mihomod" "$bin_dir/omarchy-mihomod"
    rm -f "$marker"
  fi

  say "installing services"
  install -Dm644 "$repo/packaging/systemd/omarchy-mihomod.service" "$unit_dir/omarchy-mihomod.service"
  install -Dm644 "$repo/packaging/systemd/omarchy-mihomo-core.service" "$unit_dir/omarchy-mihomo-core.service"
  systemctl --user daemon-reload
fi
omm="$bin_dir/omm"

# On the widget path the daemon fetches the pinned core itself and reports
# progress and retry actions over IPC as soon as the panel connects.
if [[ $release != --release && ( ! -x $core_bin || $upgrade_core == 1 ) ]]; then
  say "installing the mihomo core"
  if ! "$omm" core install; then
    # GitHub may be unreachable directly; retry through a running local proxy.
    warn "direct download failed, retrying through 127.0.0.1:7897"
    "$omm" core install --proxy http://127.0.0.1:7897
  fi
fi

has_tun_caps() {
  local caps
  caps=$(getcap "$1" 2>/dev/null || true)
  [[ $caps == *cap_net_admin* && $caps == *cap_net_raw* && $caps == *cap_net_bind_service* ]]
}

needs_tun_setup() {
  has_tun_caps "$core_bin" || return 0
  [[ -x /usr/bin/resolvectl ]] && systemctl is-active --quiet systemd-resolved.service &&
    [[ ! -x ${core_bin%/*}/dns-bin/resolvectl || ! -f $unit_dir/omarchy-mihomo-core.service.d/50-meta-dns.conf ]]
}

if [[ $release != --release ]] && needs_tun_setup; then
  if [[ $setcap == yes ]] || ask "Grant TUN capabilities and passwordless Meta DNS commands on systemd-resolved (sudo)?"; then
    "$omm" fix setcap
  else
    warn "To finish TUN setup, run: omm fix setcap"
  fi
fi

say "starting the daemon"
systemctl --user enable omarchy-mihomod.service
if ! systemctl --user restart omarchy-mihomod.service; then
  if [[ $release == --release ]]; then
    echo "daemon failed to start: journalctl --user -u omarchy-mihomod" >&2
    exit 1
  fi
  warn "daemon failed to start: journalctl --user -u omarchy-mihomod"
fi
cvr_running=0
if systemctl is-active --quiet clash-verge-service.service 2>/dev/null || pgrep -x verge-mihomo >/dev/null; then
  cvr_running=1
fi
# Autostarting our core next to Clash Verge would put two TUNs on one machine.
if [[ $cvr_running == 0 ]]; then
  systemctl --user enable omarchy-mihomo-core.service >/dev/null 2>&1 || true
  if [[ -x $core_bin && -f $data_dir/runtime/config.yaml ]]; then
    say "starting the core"
    systemctl --user start omarchy-mihomo-core.service
  fi
fi

if [[ $release == --release ]]; then
  echo "$version" > "$marker"
  exit 0
fi

if [[ $plugin == 1 ]] && command -v omarchy >/dev/null; then
  say "installing the shell plugin"
  if [[ $git_plugin == 1 ]]; then
    echo "    $plugin_dir comes from the marketplace; it updates with: omarchy plugin update $plugin_id"
  elif [[ $packaged == 1 ]]; then
    # A link follows package upgrades; a copied plugin would go stale.
    [[ -L $plugin_dir ]] || rm -rf "$plugin_dir"
    mkdir -p "$(dirname "$plugin_dir")"
    ln -sfn "$share" "$plugin_dir"
  else
    [[ -L $plugin_dir ]] && rm -f "$plugin_dir"
    mkdir -p "$plugin_dir/plugin"
    install -m644 "$repo/manifest.json" "$plugin_dir/manifest.json"
    rsync -a --delete "$repo/plugin/" "$plugin_dir/plugin/"
  fi
  omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  if [[ -e $legacy_dir || -L $legacy_dir ]]; then
    say "moving the widget from $legacy_id to $plugin_id"
    if grep -q "\"$legacy_id\"" "$shell_json" 2>/dev/null && ! grep -q "\"$plugin_id\"" "$shell_json"; then
      # Same place in the bar, same settings: only the id changes.
      sed -i --follow-symlinks "s/\"${legacy_id//./\\.}\"/\"$plugin_id\"/g" "$shell_json"
    else
      omarchy plugin disable "$legacy_id" >/dev/null 2>&1 || true
    fi
    rm -rf "$legacy_dir"
    omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  fi
  if ! grep -q "\"$plugin_id\"" "$shell_json" 2>/dev/null; then
    omarchy plugin enable "$plugin_id" --section right >/dev/null 2>&1 || warn "enable the widget with: omarchy plugin enable $plugin_id"
  elif command -v jq >/dev/null && [[ -f $shell_json ]]; then
    custom_sock=$(jq -r --arg id "$plugin_id" '.. | objects | select(.id? == $id) | .socketPath? // empty' "$shell_json" 2>/dev/null | head -n1 || true)
    if [[ -n $custom_sock ]]; then
      warn "$plugin_id has custom socketPath ($custom_sock); clear it with: omarchy bar set $plugin_id socketPath \"\""
    fi
  fi
fi

echo
"$omm" doctor || true
if [[ $cvr_running == 1 ]]; then
  echo
  say "Clash Verge Rev is still running. Next step: omm migrate cvr"
fi
