# AGENTS.md

## Repository Background

`luci-app-oxidns` is the OpenWrt LuCI management application for OxiDNS. It provides the web UI and rpcd backend used to install and manage an `oxidns` runtime on OpenWrt.

This repository does not contain the OxiDNS Rust core source code, and it does not contain the OpenWrt `oxidns` core package build implementation. The current LuCI workflow installs the OxiDNS core from official GitHub release archives or from an uploaded archive/binary, verifies release digests where available, and manages the installed binary plus WebUI files directly. OpenWrt package-managed core installation through `opkg` or `apk` is not the default workflow in this repository.

## Main Responsibilities

- LuCI pages: overview, core binary management, configuration, logs, and settings.
- rpcd backend: status, service control, boot enablement, core install/reinstall/upload/remove actions, config read/write/validate, log access, and LuCI integration settings.
- Target mapping contract files used to align supported OpenWrt architectures with OxiDNS release targets.
- LuCI package builds: local scripts can produce `luci-app-oxidns` `ipk` and `apk` artifacts.
- Internationalization: Simplified Chinese translations are shipped as `luci-i18n-oxidns-zh-cn`.

## Repository Relationships

- `../oxidns`: OxiDNS Rust core repository. Owns the core program, generic releases, generic binaries, Docker images, and non-OpenWrt artifacts.
- `../luci-app-oxidns`: this repository. Owns the LuCI management app, rpcd backend, LuCI package release, and OpenWrt-facing runtime integration.

## Boundaries

- `root/usr/share/oxidns/targets.json` is an interface contract for mapping OpenWrt device architectures to OxiDNS release targets and the bundles (`bundles`) published for each of them; the backend and `Settings` must only offer bundles the contract lists.
- Frontend pages must call system operations through the rpcd backend. Do not perform shell/system actions directly in LuCI JavaScript. Each view file has its own scope: an rpc helper must be declared in the view that calls it, and its `params` must match the signature published by `luci.oxidns list` (`scripts/check.sh` enforces both).
- The configuration page is a full YAML editor. It may edit any part of the OxiDNS config, including plugin configuration, but must validate through the rpcd backend before saving.
- The base configuration path is fixed at `/etc/oxidns/config.yaml` and is not a setting. `root/usr/share/oxidns/config.default.yaml` is the OpenWrt default config shipped by this app; it is copied to the fixed path only when that file does not exist yet, and package upgrades never touch a user's config (`/etc/config/oxidns` is a conffile). The copy happens from postinst through `root/usr/share/oxidns/install-default-config.sh`, after `root/usr/share/oxidns/migrate-legacy-config-path.sh` has retired the former `oxidns.main.config_path` setting (so a migrated config wins), and again when the core is installed or overrides are saved.
- Config override contract: overrides are stored per key in UCI section `oxidns.override`; an option that is unset or empty inherits the base value. `config_override_validate` / `config_override_save` stage the options with `uci set` (uncommitted), render a preview through `root/usr/share/oxidns/render-runtime-config.sh`, run `oxidns check` on it, and only then `uci commit` or `uci revert`. The Override page does not depend on the config file: while it is missing `config_override_read` returns an empty `base`, validation runs against the package default and a save installs that default first. The init script runs the same renderer at service start to produce `/var/oxidns/config.yaml`, plus `RUNTIME_META_PATH` (`api_listen=`, `webui_root=`), which status and the init script read instead of parsing YAML. If rendering fails, the service starts with the base config and logs to `luci-app-oxidns`.
- WebUI contract: `oxidns.main.webui_enabled` only changes the rendered runtime config (the `webui` block is dropped when it is off) and takes effect on the next restart. `oxidns.main.webui_source` selects where the files come from: `official` uses the `webui/` directory of the core archive, `custom` downloads `oxidns.main.webui_url` (tar.gz or zip) without ever attaching the GitHub token. WebUI files are always staged before the service is stopped or anything is replaced; the core serves them from disk per request, so replacing them needs no restart.
- GitHub tokens and other secrets must not be echoed to UI, logs, or RPC error messages. URL credentials (`user:pass@`) are stripped from progress logs and error details as well.
- Syslog tag contract for the Logs page: core logs are `oxidns[pid]:` (the core's stdout forwarded by procd); LuCI app logs are `luci-app-oxidns` (optionally with `[pid]`). `core_progress_log` writes a separate temporary progress file exposed via the `core_progress` RPC and is not part of either syslog channel.
- `yq` expressions must run on yq 4.45.1, the version shipped by OpenWrt 23.05 and 24.10 (CI installs it too). That version has no `if/then/else`; compose expressions in the shell instead. Inside `and`/`or` a missing key is "no match" rather than null (compare with `== null`, not with `tag`), and `x // ""` yields `""` for `false`.
- Development must consider both OpenWrt LuCI package environments: `opkg` / `ipk` on older releases and `apk` / `apk` packages on newer releases. LuCI app package build, install, upgrade, removal, validation, and LuCI Software upload behavior should remain compatible with both unless a change explicitly scopes one environment out. Package changes must be mirrored in `Makefile` and `scripts/build-luci-package.sh` (dependencies, conffiles, postinst/postrm).

## Key Paths

- `htdocs/luci-static/resources/view/oxidns/`: LuCI JavaScript pages.
- `root/usr/libexec/rpcd/luci.oxidns`: rpcd shell backend entry point (constants, the authoritative list of cross-module state, lib loading, ubus dispatch).
- `root/usr/share/oxidns/rpcd/lib/*.sh`: sourced rpcd backend libraries (one concern per file; `OXIDNS_LIB_DIR` overrides the lib path for tests).
- `root/usr/share/oxidns/render-runtime-config.sh`: base config + UCI overrides -> runtime config and metadata.
- `root/usr/share/oxidns/config.default.yaml`, `root/usr/share/oxidns/targets.json`: contract files owned by this app.
- `root/usr/share/luci/menu.d/luci-app-oxidns.json`: LuCI menu entries.
- `root/usr/share/rpcd/acl.d/luci-app-oxidns.json`: rpcd ACL.
- `po/templates/oxidns.pot`, `po/zh_Hans/oxidns.po`, `po/ru/oxidns.po`: translations (`check.sh` requires POT and zh_Hans to match the views exactly).
- `scripts/build-luci-package.sh`: local LuCI package build script.
- `scripts/check.sh`, `scripts/integration-check.sh`, `scripts/service-check.sh`, `scripts/release-check.sh`: local validation entry points; `integration-check.sh` needs `yq` (4.45.1 to match OpenWrt).

## Common Validation

```sh
scripts/check.sh
scripts/service-check.sh
scripts/integration-check.sh
scripts/release-check.sh 0.1.0 /tmp/luci-app-oxidns-release-check
```

## Commit Notes

- Follow the existing Conventional Commit style for LuCI app changes.
- Changes to package management, config writes, service control, or log access should be checked against rpcd ACLs, frontend callers, and local validation scripts.
- New executable scripts under `root/` need the executable bit recorded in git (`git add --chmod=+x` on hosts with `core.filemode=false`).
