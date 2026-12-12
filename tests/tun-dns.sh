#!/bin/bash
# Run the real policy generator as an ordinary user against a private directory.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
export HOME="$tmp/test home" PATH="$tmp/bin:/usr/sbin:/usr/bin" RULES="$tmp/rules"
mkdir -p "$HOME" "$tmp/bin" "$RULES"
cat > "$tmp/bin/systemctl" <<'STUB'
#!/bin/bash
case "$*" in
  'is-active --quiet systemd-resolved.service') [[ ${ACTIVE:-1} == 1 ]] ;;
  '--user try-restart omarchy-mihomo-core.service') [[ -e $HOME/reload ]] && touch "$HOME/restarted" ;;
  '--user daemon-reload') touch "$HOME/reload" ;;
  *) exit 2 ;;
esac
STUB
cat > "$tmp/bin/sudo" <<'STUB'
#!/bin/bash
set -eu
[[ ${DENY:-0} == 0 ]] || exit 1
if [[ $1 == setcap ]]; then touch "$HOME/caps"; exit 0; fi
[[ $1 == /usr/bin/bash && $4 == *dir=/etc/sudoers.d* ]]
SUDO_UID=1234 SUDO_USER=tester bash -eu -c "${4//\/etc\/sudoers.d/$RULES}" "$5" "$6"
STUB
cat > "$tmp/bin/omm" <<'STUB'
#!/bin/bash
case "$*" in
  'core setcap') touch "$HOME/legacy-grant" ;;
  'call health.refresh') touch "$HOME/refresh" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$tmp/bin/"*
# CI images can have systemd without the optional resolvectl binary.
sed 's@-x /usr/bin/resolvectl@-x /usr/bin/bash@' "$repo/packaging/tun-dns.sh" > "$tmp/setup"
setup() { bash "$tmp/setup" "$1" caps "$HOME/core"; }
file="$RULES/99-omm-meta-dns-1234"
wrapper="$HOME/.local/lib/omarchy-mihomo/dns-bin/resolvectl"
drop="$HOME/.config/systemd/user/omarchy-mihomo-core.service.d/50-meta-dns.conf"
if DENY=1 setup install; then exit 1; fi
[[ ! -e $file && ! -e $wrapper && ! -e $HOME/caps ]]
ACTIVE=0 setup install
[[ -e $HOME/caps && ! -e $file && ! -e $drop ]]
setup install
setup install
[[ -x $wrapper && -e $HOME/reload && $(stat -c %a "$file") == 440 ]]
grep -q 'dns-bin:' "$drop"
[[ $(cat "$file") == '#1234 ALL=(root) NOPASSWD: /usr/bin/resolvectl domain Meta ~., /usr/bin/resolvectl default-route Meta true, /usr/bin/resolvectl dns Meta 198.18.0.2, /usr/bin/resolvectl revert Meta' ]]
visudo -cf "$file"
sed -e 's@/usr/bin/sudo@echo sudo@g' -e 's@exec /usr/bin/resolvectl@echo normal@g' "$wrapper" > "$tmp/run"
for args in 'domain Meta ~.' 'default-route Meta true' 'dns Meta 198.18.0.2' 'revert Meta'; do
  read -ra argv <<<"$args"
  [[ $(sh "$tmp/run" "${argv[@]}") == "sudo -kn -- /usr/bin/resolvectl $args" ]]
done
[[ $(sh "$tmp/run" dns Meta 8.8.8.8) == 'normal dns Meta 8.8.8.8' ]]
[[ $(sh "$tmp/run" revert eth0) == 'normal revert eth0' ]]
setup remove
setup remove
[[ ! -e $wrapper && ! -e $file && ! -e $drop ]]
unlink "$HOME/reload"
bash "$tmp/setup" panel "$tmp/bin/omm"
[[ -e $HOME/legacy-grant && -e $HOME/restarted && -e $HOME/refresh && -e $file ]]
sed 's/^#1234 /tester /' "$file" > "$RULES/99-omm-meta-dns"
unlink "$file"
setup install
[[ ! -e $file ]]
setup remove
[[ ! -e $RULES/99-omm-meta-dns ]]
echo '# unrelated' > "$file"
if setup install 2>/dev/null; then exit 1; fi
[[ $(cat "$file") == '# unrelated' ]]
echo 'TUN DNS setup passed.'
