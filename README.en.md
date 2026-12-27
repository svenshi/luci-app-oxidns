# luci-app-oxidns

Language: [中文](./README.md) | English | [Русский](./README.ru.md)

`luci-app-oxidns` is the LuCI management app for OxiDNS on OpenWrt. After installation, LuCI adds `Services -> OxiDNS` pages for installing the OxiDNS core binary, managing the OpenWrt service, editing configuration, and viewing logs.

This repository provides only a simple implementation for installing and managing OxiDNS. Other developers are welcome to extend it or build alternative LuCI plugins that cover the existing functionality and offer more features.

## What To Install

- `luci-app-oxidns`: LuCI pages, rpcd backend, and OpenWrt init service script.
- `luci-i18n-oxidns-zh-cn`: optional Simplified Chinese translation package.
- `luci-i18n-oxidns-ru`: optional Russian translation package.

## Install The LuCI App

On OpenWrt, the recommended path is the official one-command installer. Run it as root:

```sh
curl -fsSL https://oxidns.org/install.sh | sh
```

If `curl` is not installed, use `wget`:

```sh
wget -O- https://oxidns.org/install.sh | sh
```

The script detects the OpenWrt package manager, reads the latest package from `luci-app-oxidns` Releases, selects `.ipk` or `.apk` for the system, installs `luci-app-oxidns` plus the optional Simplified Chinese translation package, and restarts `rpcd`. See <https://oxidns.org/openwrt> for more script options.

The app depends on `yq` (renders the runtime config) and `unzip` (installs zip-format custom WebUI archives); `opkg` / `apk` install them together. Install both packages first when installing offline.

You can also download the LuCI release artifact and install it manually:

```sh
opkg install ./luci-app-oxidns_0.1.0-r1_all.ipk
opkg install ./luci-i18n-oxidns-zh-cn_0.1.0-r1_all.ipk
```

On OpenWrt systems using `apk`:

```sh
apk add --allow-untrusted ./luci-app-oxidns_0.1.0-r1_all.apk
apk add --allow-untrusted ./luci-i18n-oxidns-zh-cn_0.1.0-r1_all.apk
```

For an offline `apk add`, install `yq` and `unzip` beforehand and add `--no-network`.

If the menu does not appear after installation, restart `rpcd`:

```sh
/etc/init.d/rpcd restart
```

Then open LuCI: `Services -> OxiDNS`.

## Install OxiDNS Core

If you are migrating from the old OpenWrt `oxidns` package model, stop the service and remove the old runtime package first so it no longer owns `/usr/bin/oxidns` or `/etc/init.d/oxidns`:

```sh
/etc/init.d/oxidns stop
opkg remove oxidns
```

On systems using `apk`, run:

```sh
/etc/init.d/oxidns stop
apk del oxidns
```

1. Open `Services -> OxiDNS -> Settings` and confirm `Core repository` is `svenshi/oxidns` and `Core bundle` is `full`. The drop-down only lists the bundles published for the device CPU architecture (`standard` / `minimal` currently exist for x86_64 and aarch64 only). To use the WebUI, keep `Enable WebUI` checked and pick `Official` (the WebUI bundled with the core archive) or `Custom` (a download address for a WebUI archive).
2. Open `Services -> OxiDNS -> Core` and click `Install Core`. For offline installs, click `Upload Core` to upload an official `.tar.gz` archive or a single `oxidns` binary.
3. After installation succeeds, use `Overview` to start and enable the service.

LuCI selects the OxiDNS Linux musl release archive for the current CPU architecture, such as `oxidns-x86_64-unknown-linux-musl.tar.gz`. The GitHub release asset SHA256 digest is verified before installation. When `/etc/oxidns/config.yaml` does not exist yet, the package's template `/usr/share/oxidns/config.default.yaml` is copied there when this LuCI package is installed (and again when the core is installed or overrides are saved if it is still missing); an existing configuration is never touched.

When the core is already installed, the `Core` page offers `Repair Reinstall` and `Upload Core`. `Repair Reinstall` downloads the currently installed version again with the bundle selected in `Settings` and applies the configured WebUI source; the `Core` and `Settings` pages point out when the installed bundle differs from the selected one. It does not install latest and is not an upgrade entry point.

## Main Pages

- `Overview`: core, service, WebUI entry, config path, and log status.
- `Core`: install, upload install, repair reinstall, or remove the OxiDNS core binary.
- `Configuration`: view, save, and validate the config file.
- `Override`: override runtime / log / api values without editing the config file. Blank fields keep the value from the config file (shown as the placeholder); the merged result is checked with `oxidns check` before anything is saved. The page also works without the config file: validation then uses the package default, which is installed on save.
- `Logs`: view runtime logs with refresh and pause controls.
- `Settings`: configure core repository, bundle, the WebUI switch and source, proxy, and working directory.

## Default Paths

- Binary: `/usr/bin/oxidns`
- WebUI: `/usr/share/oxidns/webui`
- Config: `/etc/oxidns/config.yaml` (default template: `/usr/share/oxidns/config.default.yaml`)
- Runtime config: `/var/oxidns/config.yaml`, generated at service start from the config file plus the `Override` page values; the `.meta` file next to it records the WebUI listen address and root
- Working directory: `/var/lib/oxidns`
- Init script: `/etc/init.d/oxidns`

## WebUI

`Enable WebUI` in `Settings` (on by default) only changes the runtime config: when it is off, the runtime config generated at service start has no WebUI section, so no core reinstall is needed; use `Save & Restart` for the change to take effect. The `minimal` bundle has no WebUI: it cannot be picked while the WebUI is enabled, and picking it switches the WebUI off.

WebUI files come from one of two sources:

- `Official`: the `webui/` directory inside the downloaded core archive, installed by `Install Core` and `Repair Reinstall`.
- `Custom`: an http(s) address of a `.tar.gz` or `.zip` archive with an `index.html` at its root (or in a single wrapper directory). It is downloaded and installed on core install and repair reinstall, or on demand with `Download and install WebUI` on the `Settings` page. The GitHub token is never sent to a custom address.

The OxiDNS core's self-upgrade replaces `/usr/share/oxidns/webui` with its own WebUI (the previous files are moved to `upgrade-backups` in the working directory). To return to a custom WebUI after a core upgrade, click `Download and install WebUI` again; no restart is needed.

## Upgrade And Remove

To upgrade the OxiDNS core, use the upgrade feature built into OxiDNS itself, such as the core WebUI / API / CLI upgrade flow. LuCI does not provide a core-upgrade entry point.

To upgrade the LuCI app, download and install the newer `luci-app-oxidns` package. The LuCI UI does not provide self-upgrade.

With the WebUI path generated by LuCI, service startup links `webui` in the working directory to `/usr/share/oxidns/webui` so core self-upgrades update the pages the service serves. After upgrading the LuCI app, restart OxiDNS to apply the fix. If the pages are already out of sync, use `Repair Reinstall` on the `Core` page to restore the WebUI from the installed core version's release archive.

To remove the OxiDNS core, click `Remove Core` on the LuCI `Core` page. This stops and disables the service, removes `/usr/bin/oxidns` and `/usr/share/oxidns/webui`, and preserves `/etc/oxidns/config.yaml` and `/var/lib/oxidns`.

## Private Repositories And Downloads

The router must be able to reach GitHub Releases and release archives directly. For private repositories or restricted networks, configure a GitHub token or download proxy in `Settings`. Token and proxy values are never shown again after saving; use the matching clear option to remove them. A configured download proxy requires `curl`; otherwise LuCI returns a clear error. You can also use `Upload Core` on the `Core` page to install an archive or binary offline. The download proxy also applies to custom WebUI downloads; the GitHub token is only ever sent to GitHub.

## Known Limitations

- Only published OxiDNS Linux musl release targets are supported; the `standard` / `minimal` bundles exist for x86_64 and aarch64 only, every other architecture offers `full` only.
- The `Core` page handles first install, upload install, and repair reinstall only, not version upgrades.
- The `Override` page can override values but cannot remove a value that the config file already sets; edit the file on the `Configuration` page for that.
- The `Overview` WebUI entry is generated from the HTTP listen address of the last rendered runtime config. If it listens on `127.0.0.1`, LuCI keeps the link and shows a hint that local access or an SSH tunnel is required.
- The log page reads OxiDNS service stdout/stderr output from OpenWrt `logread`.
- `Settings` includes a "Write to system log" switch, enabled by default. OxiDNS must be restarted after saving a change. LuCI stops the service, waits up to 10 seconds for the old procd instance to be removed, and then starts a new instance so the stdout/stderr settings are applied. A failed state query or stop timeout aborts the restart. The same stop wait is used before replacing a running core.
- Service actions on `Overview` (Start / Stop / Restart / Enable / Disable) always write a `luci-app-oxidns` tagged audit record to the system log, including the action and whether it succeeded. It is written even when the core is not installed, the init script is missing, or the action fails. These records are visible in raw `logread` output and in the LuCI system log page; they do not appear on the OxiDNS log page, which only renders `oxidns[PID]:` output from the core.
