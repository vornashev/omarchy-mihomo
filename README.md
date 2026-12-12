# Mihomo for Omarchy

A [mihomo](https://github.com/MetaCubeX/mihomo) control panel in the Omarchy bar: profiles and subscriptions, proxy groups, your own routing rules, the sites that fail and a way to route them, traffic by app and country, DNS and core updates. It works in English and Russian.

![Mihomo in the Omarchy bar](preview.png)

## What it does

- **Shows what fails.** Connections that time out, get reset or hit a DNS sinkhole are grouped by site and by the rule that sent them. One key opens a route editor for the site.
- **Fixes what nobody routed.** Autofix tries a failing site through your other proxy groups and puts the working route on trial as a temporary rule, kept only while it keeps working. Sites your rules or the subscription already send somewhere, and strict groups such as a work VPN, are left alone. Settings → Automation switches it to only showing or suggesting, or off.
- **Your rules on top of the subscription.** Rules by domain, app, path or IP, rule sets from the MetaCubeX catalog, search, inline route explanation (`rules.explain`), and a history with undo. Subscription updates keep them.
- **Proxies and profiles.** Group cards with health and latency history, node comparison across custom URLs, node editors for every protocol mihomo supports, runtime proxy-provider status/refresh/healthcheck, import from links or YAML, multiple subscriptions with metadata editing, quota/expiry alerts, and profile YAML export (original or effective).
- **Site check and Exit IP.** Test your list of sites through the core's mixed port to see real reachability, latency, matched rule (including failed dials), one-click rule creation, and manual outbound Exit-IP lookup.
- **Traffic.** How much each app, site, country and node moved over 30 days, with alerts for unusual spikes.
- **The rest.** DNS layered over the profile's own with DNS and Fake-IP cache flush, live connections (pause, close filtered) and logs (copy visible, level filters), core start/stop/restart, updates and config snapshots with rollback, global search (`Ctrl+K`), and one-file backup.

| Problems and routes | Rules | Traffic |
|---|---|---|
| ![Problems](docs/images/problems.png) | ![Rules](docs/images/rules.png) | ![Traffic](docs/images/traffic.png) |

## How it fits together

![Widget, daemon and core](docs/images/how-it-works.png)

The widget talks to `omarchy-mihomod` over a local Unix socket. The daemon manages profiles and the mihomo core. Both run as your user.

## Install

On Omarchy with the Quattro shell (Linux x86_64 or aarch64), add the repository from the marketplace or run:

```sh
omarchy plugin add https://github.com/vornashev/omarchy-mihomo --enable
```

1. Click the shield in the bar and choose **Install daemon**. The widget downloads the matching `omm` and `omarchy-mihomod` binaries from the versioned GitHub release. It verifies both SHA-256 digests before installing either binary and starts the daemon. This uses Bash, curl, jq, coreutils, flock and your systemd user session. First installation needs access to GitHub.
2. Open **Profiles** and add a subscription link or a local YAML file. The daemon downloads the pinned mihomo core, checks its SHA-256 and starts it once a profile is available.
3. For TUN mode, use the capabilities action in the panel. Approve `sudo` in the terminal. This also sets up passwordless DNS changes for the default TUN interface when systemd-resolved is active. Regular proxy use works without it.

Coming from Clash Verge Rev: `omm migrate cvr` imports its profiles, closes it, takes it out of autostart, switches off its system service (with `sudo`) and starts this core instead; `omm migrate cvr --undo` brings it back.

### Other ways to install

- **Arch package:** `cd packaging/arch && makepkg -si`, then run `omarchy-mihomo-setup` once as your user. Binaries go to `/usr/bin`, services to `/usr/lib/systemd/user`. A plugin added from the marketplace is kept; otherwise the package's copy is linked in.
- **From source:** With a Rust toolchain installed, run `packaging/install.sh` from the clone to build the binaries and install the services and widget.

## Update

```sh
omarchy plugin update vornashev.omarchy-mihomo
```

After updating the widget, open **Settings → General**. Choose **Update daemon** when a newer native release is required. Source installations update by rerunning `packaging/install.sh` from the updated source checkout. Packaged binaries update through pacman. Core updates are offered in Settings → Core and are never installed on their own.

## Remove

```sh
~/.config/omarchy/plugins/vornashev.omarchy-mihomo/packaging/install.sh --uninstall
```

If TUN DNS permissions were installed, the uninstaller asks for `sudo` to remove the matching rule. It stops and removes the services, the binaries, the core and the plugin. Your profiles, rules and statistics stay in `~/.local/share/omarchy-mihomo`; add `--purge` to delete them as well. To remove only the widget: `omarchy plugin remove vornashev.omarchy-mihomo`.

## Configure

The widget's own settings (Omarchy bar settings, or Settings → General in the panel):

| Setting | Values | Default |
|---|---|---|
| Language | `auto` (system), `en`, `ru` | `auto` |
| Left click opens | `compact`, `normal`, `large` | `normal` |
| Right click opens | `compact`, `normal`, `large` | `large` |
| New-problems badge | `on`, `off` | `on` |
| Daemon socket | path, empty for the default | empty |

Everything else (automation, notifications, DNS, core) lives in the panel's Settings and is stored by the daemon. A rule for the focused window's program can be bound to a key in `~/.config/hypr/bindings.conf`:

```
bindd = SUPER ALT, P, Mihomo rule for window, exec, omm rule-for-window
```

## What it touches

The plugin runs inside the Omarchy shell without a sandbox, like every Omarchy plugin. In detail:

- **Files:** `~/.local/bin/{omm,omarchy-mihomod}`, `~/.config/systemd/user/omarchy-mihomo{d,-core}.service`, the core in `~/.local/lib/omarchy-mihomo`, data in `~/.local/share/omarchy-mihomo`, and a native release version marker beside the core. Source builds from a marketplace checkout also use `~/.cache/omarchy-mihomo`. Omarchy adds the widget to the bar when you enable it.
- **TUN DNS on Linux:** `omm fix setcap` sets up the core and restarts it if running. On systems with active systemd-resolved it installs a core-only PATH override and a per-user rule in `/etc/sudoers.d/99-omm-meta-dns-<uid>`. Any process running as that user can run four exact `/usr/bin/resolvectl` commands as root without a password: `domain Meta ~.`, `default-route Meta true`, `dns Meta 198.18.0.2`, and `revert Meta`. Custom devices or DNS addresses may still prompt. Run `omm fix setcap` to retrofit an existing installation.
- **Privileges:** none by default. For TUN, `sudo setcap cap_net_admin,cap_net_bind_service,cap_net_raw=ep` on the core binary, only when you agree. Fixes that need root (the same `setcap` after a core update, `omm migrate cvr`) open a terminal where `sudo` asks.
- **Services:** two `systemd --user` units, the daemon and the core. Nothing runs as root.
- **Network:** besides your own proxies, GitHub (plugin/daemon and core releases, plus a daily check for a newer core), your subscription URLs, rule sets you add, the MetaCubeX `country.mmdb` once, `www.gstatic.com/generate_204` for default latency probes, `www.google.com/s2/favicons` (falling back to each site's `/favicon.ico`) for cached Site Check icons unless set to Letter/file, and `api.ipify.org` (fallback `ifconfig.me`) only when you manually run the Exit-IP check. No telemetry.
- **System proxy:** only when you turn it on in the panel; it is put back when you turn it off or the daemon stops.

## More

- [How each part works](docs/features.md): autofix, rule sets, DNS, traffic statistics, sleep handling, backups.
- [macOS app](docs/macos.md): the same daemon behind a native SwiftUI app.
- [Development](docs/development.md): tests, lint and the QML dev loop.

## License

[MIT](LICENSE) © vornashev
