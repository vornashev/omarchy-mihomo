### Repository URL

https://github.com/vornashev/omarchy-mihomo

### Category

System

### Tags

vpn, bar, system

### Suggest a missing tag

_No response_

### Maintainer notes

Please assess standard installation for the root bar widget `vornashev.omarchy-mihomo`. It manages profiles, routing rules and failed connections through a per-user daemon and the mihomo core. After enabling the widget, users click Install daemon in the panel. It downloads the two Linux executables for the widget version and host architecture, verifies both SHA-256 digests against the immutable GitHub release, then starts the user service. Users can import a profile in the panel without a terminal or a Rust toolchain.

The daemon and core use two systemd user services. TUN capabilities and migration from Clash Verge Rev require explicit user action. The README documents dependencies, privileges and removal.

Tested the public repository URL at `34daa728bc1ff5192adde7fd70dca14438b6d272` in a fresh x86_64 Omarchy shell session. The standard add command enabled the widget. Clicking **Install daemon** downloaded the release executables, started the user service and fetched mihomo v1.19.32. After importing a local profile with the shipped CLI, an HTTP request through the proxy succeeded with TUN disabled. Both Linux architectures passed the release installer tests in CI. [Immutable release](https://github.com/vornashev/omarchy-mihomo/releases/tag/v0.2.0) · [Build and installer checks](https://github.com/vornashev/omarchy-mihomo/actions/runs/47542346255)

### Submission checklist

- [ ] The repository is public and contains installation and removal instructions.
- [ ] I have documented the plugin license and any external dependencies.
- [ ] I confirm that I own or have permission to submit this plugin and its preview assets.
- [ ] The plugin does not overwrite user configuration without explicit consent.
- [ ] I understand that approval is for listing and is not a security review.
