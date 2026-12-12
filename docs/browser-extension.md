# Browser Extension (Chromium & Firefox)

The Omarchy Mihomo browser extension connects directly to your running `omarchy-mihomod` daemon via **Native Messaging** (no open TCP ports).

## Features

- **Per-tab failure badge**: Shows the count of unique domains with failed requests (`timeout`, `reset`, `refused`, `DNS`, `TLS`, `proxy`, and optionally `HTTP 403/451/5xx`) on the active tab, ignoring adblocker/user cancellations (`ERR_ABORTED`, `ERR_BLOCKED_BY_CLIENT`).
- **Route Editor with per-domain proxy ping**: Pick a domain from the current tab or from Mihomo's global **Problems** list, choose the rule scope (`domain`, `domain-suffix`, `ip-cidr`), automatically ping `DIRECT` and every proxy group against `https://<domain>/`, expand any group to ping its individual nodes against that exact domain, switch active nodes, and save the rule (`rules.save` with live connection reconnect).
- **Full Mihomo status & control**: Active profile switching & subscription update, routing mode (`Rule` / `Global` / `Direct`), live upload/download speed, TUN & System Proxy toggles, Exit IP check, and proxy group/node latency testing.

## Settings

Click the gear in the upper-right corner of the extension to open **Настройки**. Under **По клику на иконку расширения**, choose how the next toolbar click opens Omarchy Mihomo.

- **Всплывающее окно** (default) closes when you click outside it.
- **Боковая панель** stays open as you browse and follows the active tab in its window. This option requires a browser with extension side panel support.

Changes are saved locally, even while the daemon is offline. **Учитывать ошибки HTTP** controls whether HTTP 403, 451, 502–504, 522 and 524 count towards the tab’s failed domains and toolbar badge.

## Build

```sh
# 1. Build omm (includes `omm native-host` and `omm browser`)
cargo build --release -p omm-cli

# 2. Build both Chromium and Firefox MV3 bundles
cd apps/browser-extension
npm install
npm run build
```

Output bundles:
- Chromium (Chrome, Chromium, Brave, Vivaldi, Edge): `apps/browser-extension/dist/chromium`
- Firefox: `apps/browser-extension/dist/firefox`

## Install in Chromium

1. Open `chrome://extensions` (or `brave://extensions`, `vivaldi://extensions`, etc.).
2. Enable **Developer mode** and click **Load unpacked**.
3. Select `apps/browser-extension/dist/chromium`.
4. Copy the extension ID shown on the card, then register the Native Messaging host:

```sh
omm browser install --chrome-id <EXTENSION_ID>
```

5. Click the refresh icon (**Переподключить**) next to the connection message, or reload the extension.

## Install in Firefox

1. Register the Native Messaging host:

```sh
omm browser install
```

2. Open `about:debugging#/runtime/this-firefox`.
3. Click **Load Temporary Add-on...** and pick `apps/browser-extension/dist/firefox/manifest.json`.

## Manage Native Messaging host

```sh
omm browser status
omm browser uninstall
```
