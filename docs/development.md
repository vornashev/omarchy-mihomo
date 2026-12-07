# Development

Requires Rust 1.88+ (edition 2024 let-chains), `cmake` (for `aws-lc-sys`), and Qt 6 (`qmltestrunner`, `qmllint`) for QML checks.

```sh
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo run --locked -q -p omm-cli -- core install --dest /tmp/mihomo && OMM_TEST_MIHOMO=/tmp/mihomo cargo test --locked --workspace
scripts/qml-check.sh
```

The real-core tests skip without `OMM_TEST_MIHOMO`, except on CI, where they fail. `scripts/qml-check.sh` runs the QML tests offscreen, fails on QML warnings from the plugin's own files (a `ReferenceError` does not fail a QML test by itself) and runs `qmllint` with the categories the `qs.*` stubs can check.

UI strings live in `plugin/i18n/ru.js` and `en.js`; `tst_i18n.qml` fails when a key is missing from either, defined twice, has different placeholders, or is used in the plugin without a translation.

Shared business logic lives in the existing Rust crates. `omm-platform` owns OS paths, Darwin process enumeration and the private helper transport. `omm-helper` provides the macOS network service. GUI clients use the existing version-1 NDJSON protocol over a private Unix socket.

The macOS application and helper are built on a Mac with Xcode and Rust. CI builds Linux and macOS, tests Rust and the Swift transport, and uploads a local ad-hoc-signed application. Live TUN, network restoration and sleep/wake acceptance require a real Mac; compilation alone does not certify those scenarios.

While working on the QML, `packaging/dev-plugin.sh --watch` copies `plugin/` and `manifest.json` into `~/.config/omarchy/plugins/vornashev.omarchy-mihomo` and restarts the shell on every change.


## Linux release for the marketplace

The widget selects tag `v<manifest.version>` and expects `omm-linux-<arch>` and `omarchy-mihomod-linux-<arch>` for x86_64 and aarch64. The tag must match the Cargo workspace version. Use a new version for each native update.

Enable [immutable releases](https://docs.github.com/en/code-security/concepts/supply-chain-security/immutable-releases) in the repository before publishing the first Linux release. Push a version tag from the candidate commit. The Linux release workflow builds on native x86_64 and arm64 runners and attaches all four executables to a draft. Review the draft, publish it, and verify that the release API reports `immutable: true` and a SHA-256 digest on each asset. The installer reads those digests from GitHub over HTTPS and rejects mutable releases.

Publish the assets before advancing the marketplace-facing branch to the matching widget version. Test the public checkout on a fresh Omarchy user account through **Install daemon**, profile import and a proxy connection before submitting the listing.
