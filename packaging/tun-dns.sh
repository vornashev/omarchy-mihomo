#!/bin/bash
# Embedded in the Linux CLI for TUN setup. Uninstall runs this file directly.
set -euo pipefail
bin="$HOME/.local/lib/omarchy-mihomo/dns-bin"
drop="$HOME/.config/systemd/user/omarchy-mihomo-core.service.d"
conf="$drop/50-meta-dns.conf"
action=${1:?expected install, panel or remove}

# Marketplace checkouts can still download the original 0.2.0 CLI. Let it
# grant capabilities, then fill in missing DNS support before restarting.
if [[ $action == panel ]]; then
  omm=${2:?omm path}
  echo "Granting TUN access, including four passwordless Meta DNS commands when systemd-resolved is active."
  "$omm" core setcap
  if [[ ! -x $bin/resolvectl || ! -f $conf ]]; then
    bash "$0" dns
  fi
  systemctl --user try-restart omarchy-mihomo-core.service
  "$omm" call health.refresh >/dev/null || true
  exit 0
fi

if [[ $action == install || $action == dns ]]; then
  resolved=0
  if [[ -x /usr/bin/resolvectl ]] && systemctl is-active --quiet systemd-resolved.service; then
    resolved=1
    echo "TUN will allow four passwordless DNS commands for Meta (198.18.0.2) via sudoers."
  fi
  if [[ $action == install ]]; then
    sudo setcap "${2:?capabilities}" "${3:?core path}"
  fi
  [[ $resolved == 1 ]] || exit 0
elif [[ $action == remove ]]; then
  [[ -f $conf || -f $bin/resolvectl ]] || exit 0
else
  exit 2
fi

# Only this fixed fragment manages sudoers. Never read a policy from the user's
# directory. Match the exact contents before adopting or removing a rule.
sudo /usr/bin/bash -eu -c '
  PATH=/usr/sbin:/usr/bin
  [[ $SUDO_UID =~ ^[0-9]+$ ]] || exit 1
  rule="#$SUDO_UID ALL=(root) NOPASSWD: /usr/bin/resolvectl domain Meta ~., /usr/bin/resolvectl default-route Meta true, /usr/bin/resolvectl dns Meta 198.18.0.2, /usr/bin/resolvectl revert Meta"
  dir=/etc/sudoers.d
  file="$dir/99-omm-meta-dns-$SUDO_UID"
  legacy="$dir/99-omm-meta-dns"
  matches() {
    local expected=$rule
    if [[ $1 == "$legacy" ]]; then expected="$SUDO_USER ${rule#* }"; fi
    [[ -f $1 && ! -L $1 ]] && cmp -s "$1" - <<<"$expected"
  }
  if [[ $1 == remove ]]; then
    for path in "$file" "$legacy"; do
      if matches "$path"; then unlink "$path"; fi
    done
    exit 0
  fi
  if matches "$file" || matches "$legacy"; then exit 0; fi
  tmp=$(mktemp "$dir/.omm-meta.XXXXXXXX")
  trap "unlink \"$tmp\"" EXIT
  printf "%s\n" "$rule" > "$tmp"
  chmod 0440 "$tmp"
  visudo -cf "$tmp"
  ln -T "$tmp" "$file"
' omm-dns "$action"

if [[ $action == remove ]]; then
  for path in "$conf" "$bin/resolvectl"; do
    if [[ -f $path ]]; then unlink "$path"; fi
  done
  rmdir "$bin" "$drop" 2>/dev/null || true
  exit 0
fi

mkdir -p "$bin" "$drop"
cat > "$bin/resolvectl" <<'WRAPPER'
#!/bin/sh
# Preserve the normal polkit flow for custom devices and DNS addresses.
case "$*" in
  'domain Meta ~.'|'default-route Meta true'|'dns Meta 198.18.0.2'|'revert Meta')
    /usr/bin/sudo -kn -- /usr/bin/resolvectl "$@" && exit 0 ;;
esac
exec /usr/bin/resolvectl "$@"
WRAPPER
chmod 0755 "$bin/resolvectl"
cat > "$conf" <<'UNIT'
[Service]
Environment="PATH=%h/.local/lib/omarchy-mihomo/dns-bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
UNIT
systemctl --user daemon-reload
