# How it works

The details behind each part of the widget. The [README](../README.md) covers installing and removing it.

## Routing modes

In Overview or the compact window, choose **Global** (`g`), then pick a node or group. Type to filter long lists. Escape cancels the switch. The widget selects the target in `GLOBAL` before changing mode. Click the displayed route to change the target again. `DIRECT` bypasses the proxy and `REJECT` blocks connections.

Global uses that choice for new connections handled by mihomo. TUN and the system proxy still determine which traffic reaches it. **Direct** bypasses proxies. **Rules** restores routing by the profile and user rules. From the CLI, inspect `omm proxies GLOBAL` and run `omm select GLOBAL "NAME" && omm mode global` with a name from that list.

## Autofix and notifications

Autofix counts connection outcomes and runs the trial clock only while the core is running in Rules mode. Switching to Global or Direct pauses existing trials until Rules resumes.

When a host keeps failing (3 failures in 5 minutes by default, none successful), the daemon checks it through the profile's groups. A working route goes on trial as a temporary rule: it is kept if the host keeps working and removed if it does not. Only traffic nobody directed is fixed — the final `Match`, or DIRECT by default: anything an explicit rule sent to a group (yours, by domain, process, path or IP, or the subscription's) is left alone, as are local addresses, DNS failures and the hosts and processes (`process:name`) you list. Strict groups (a work VPN) never lose traffic to another group and never receive it; when one goes down you only get a notification. Before a trial rule is kept, the original route is tried again and the rule is dropped if it works. Settings → Automation chooses between showing, suggesting and trying; Settings → Notifications chooses which events notify.

Omarchy notifications have no buttons; clicking one opens a small panel for that event with the actions.

A rule for the focused window's program, bound to a key in `~/.config/hypr/bindings.conf`:

```
bindd = SUPER ALT, P, Mihomo rule for window, exec, omm rule-for-window
```

## Sleep and network changes

Every 3 seconds the daemon looks at the default routes outside tunnels and at the suspend clock. While the machine is offline, and for 30 seconds after it wakes up or joins another network, failed connections are not recorded as problems, autofix neither counts them nor decides trials, and dead-group notices wait. Five seconds after the change it closes the core's connections (only for its own core), flushes the DNS cache (Fake-IP mappings are kept unless flushed manually), and re-tests the url-test, fallback and load-balance groups. A trial rule measures time awake: a sleep moves its end by as long as the machine slept. The panel footer shows "offline" or "network changed" meanwhile.

## Backup

`omm backup export [path]` (or Settings → General → Backup) saves the settings (DNS and rule sets included), automation, your permanent rules and the profiles with their overrides into one private file, `~/omarchy-mihomo-<date>.json` by default; `--no-profiles` leaves out the profiles and their subscription links. `omm backup import <path>` merges one in without deleting anything: rules go through the rules journal (undoable in the history), profiles whose id exists stay as they are, a backup from another platform leaves this machine's TUN settings alone, and the state before is saved in `backup/` first. If the result does not apply, the import is undone.

## Rule sets

Rules → Sets lists the profile's rule providers and your own, which apply to every profile. Add one by URL (mrs, yaml or text; domain, ipcidr or classical) or from the MetaCubeX meta-rules-dat catalog: `geosite:openai` or `geoip:ru` becomes a compact `.mrs` list of that category alone, without the whole GeoSite database. The rule editor offers the catalog for RULE-SET rules and adds the set when picked. A URL that does not answer is refused before the core sees it, a profile provider of the same name always wins, and a set your rules still use cannot be removed.

## Node latency history

The core keeps only a node's last few delay tests. Every minute the daemon folds the new ones into 5-minute buckets kept for a week in `latency.db` (tests, failures, mean, min and max), skipping the time around sleep and network changes. Nodes the core never tests itself, such as members of selector groups only, are tested every 15 minutes (Settings → Automation → Test nodes in the background). The Proxies page draws the last day next to each node, with the mean and the share of failed tests on hover. Autofix uses it too: among working routes, one whose node lost fewer tests over the last 6 hours wins before a faster one.

## Core and database updates

Once a day the daemon asks GitHub for the newest stable mihomo (directly, then through the core) and, when it is newer than the running core, shows it in Settings → Core, among the setup issues and once per release as a notification. It never replaces the core on its own. With TUN capabilities on the binary the update runs `omm fix update_core` in a terminal: the download is verified against the release's SHA-256, smoke-tested, installed, given its capabilities back with sudo and restarted. The replaced binary stays as `mihomo.prev`, a hard link that keeps its capabilities; Settings → Core or `omm core rollback` puts it back.

The core refreshes GeoIP, GeoSite and the MMDBs itself (`geo-auto-update`, every 24 hours by default, Settings → Core); "Update now" asks it to fetch them at once. Traffic statistics re-read the databases when they change.

## DNS

Settings → DNS layers your values over the profile's DNS, which subscriptions often tune with care: the mode (fake-ip or redir-host), the servers, fallback and bootstrap servers and the sniffer each either follow the profile (an empty field shows its value in grey) or take yours; extra `fake-ip-filter` domains and per-site servers (`nameserver-policy`, yours first) extend the profile's lists. A server ending in `#Group` resolves through that proxy group. The page also looks a name up through the core and provides separate buttons to flush the DNS cache and the Fake-IP pool (`omm dns flush [--fakeip]`). Adding a per-site DNS policy flushes the DNS cache automatically.

When a problem is a DNS sinkhole or an unanswered lookup, its route editor offers a server of its own for the site instead of a route, the first encrypted server of the config by default.

## Traffic statistics

The daemon polls the core's open connections every 2 seconds and records how much each one downloaded and uploaded, by app, host, domain, address, provider (ASN), country, group, node and rule. Minutes are kept for two days and hours for 30 days in `traffic.db` in the data directory. Countries come from the core's `Country.mmdb` or, failing that, a copy of MetaCubeX `country.mmdb` the daemon downloads once; providers come from the core's `ASN.mmdb`. The Traffic page charts it over time with filters: click a row to narrow down to it (app → domains → hosts → addresses), `x` excludes it, `r` makes a rule, dragging over the chart zooms in. Settings → General turns recording off or clears it.

Connections the core cannot name (other users' programs: pacman's `alpm`, root services) are attributed through `/proc/net` to the program, or to the user when its processes are private. The Rules page and the group cards show how much went through each over the last week. Every 5 minutes the daemon looks for an app that moved at least 512 MiB in an hour and five times its usual, or that went direct and now sends 100 MiB an hour through a proxy, and notifies once per app in 6 hours (Settings → Notifications → Unusual traffic).

## Site checks, Exit IP and route explanation

The **Check** (`SitesPage`) tab probes your saved sites through the core's mixed port so each request follows the exact runtime rules, capturing latency, HTTP status, chain and rule (falling back to the problem log when a failed dial closes before inspection). From a site's menu (`m`) or pressing `r`, you can open the rule editor prefilled for its host. The **Exit IP** button (`omm exit-ip`) performs a manual lookup through the mixed port via `api.ipify.org` (fallback `ifconfig.me`) and annotates country/ASN from local MMDBs.

In **Rules**, press `?` (or click **Explain**) — or run `omm explain <host>` — to evaluate the merged runtime rules in order and list any preceding `RULE-SET`, `GEOSITE`, `GEOIP`, or `IP-ASN` rules that could match dynamically at runtime.

## Profiles, runtime providers and CLI

Remote subscriptions preserve `subscription-userinfo` quota and `profile-update-interval` headers even on HTTP `304 Not Modified`, emit desktop notifications when remaining traffic drops below 10% (or is exhausted) or expiry is within 3 days (once per 24 hours per profile), and support editing metadata (`name`, `url`, `user-agent`, `interval`) in place without deleting overrides. Profiles can be exported as original YAML or effective merged YAML (`omm profile export <profile> <path> [--effective]`).

Useful `omm` commands (all accept `--json`):

- `omm status`, `omm doctor`, `omm fix [id]`, `omm apply`, `omm snapshots`, `omm rollback [name]`
- `omm proxies [group]`, `omm select <group> <node>`, `omm delay <name> [--group] [--url URL]`
- `omm providers list | refresh <name> | check <name>`
- `omm profile list | add | new | edit | edit-meta | update | use | export | rm`
- `omm rules list | add | test | set | rm | history | rollback`
- `omm explain <host> [--ip IP] [--port PORT] [--process NAME] [--network tcp|udp]`
- `omm exit-ip`, `omm conns`, `omm mode <rule|global|direct>`, `omm tun <on|off>`, `omm system-proxy <on|off>`
- `omm dns flush [--fakeip] [--no-dns]`, `omm dns query <name> [--type A]`
- `omm problems list | seen | hide | ignores | unhide | clear`
- `omm backup export [path] [--no-profiles]`, `omm backup import <path>`
- `omm core install | setcap | start | stop | restart | rollback`, `omm migrate cvr [--undo] | autotune`
