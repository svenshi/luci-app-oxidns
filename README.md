# luci-app-oxidns

语言：中文 | [English](./README.en.md) | [Русский](./README.ru.md)

`luci-app-oxidns` 是 OxiDNS 的 OpenWrt / LuCI 管理插件。安装后，LuCI 会出现 `Services -> OxiDNS` 页面，用来安装 OxiDNS 内核二进制、管理 OpenWrt 服务、编辑配置和查看日志。

本仓库仅提供用于安装和管理 OxiDNS 的简单实现。欢迎其他开发者在此基础上扩展，或重新实现覆盖现有功能、提供更多功能的 LuCI 插件。

## 你需要安装什么

- `luci-app-oxidns`：LuCI 管理页面、rpcd 后端和 OpenWrt init 服务脚本。
- `luci-i18n-oxidns-zh-cn`：可选简体中文语言包。
- `luci-i18n-oxidns-ru`：可选俄语语言包。

## 安装 LuCI 插件

推荐在 OpenWrt 上以 root 用户执行官方安装脚本：

```sh
curl -fsSL https://oxidns.org/install.sh | sh
```

如果系统没有 `curl`，也可以使用 `wget`：

```sh
wget -O- https://oxidns.org/install.sh | sh
```

脚本会检测 OpenWrt 包管理器，从 `luci-app-oxidns` Releases 读取最新包，按系统选择 `.ipk` 或 `.apk`，安装 `luci-app-oxidns` 和可选简体中文语言包，并自动重启 `rpcd`。更多脚本选项见 <https://oxidns.org/openwrt>。

插件依赖 `yq`（渲染运行时配置）和 `unzip`（安装 zip 格式的自定义 WebUI），`opkg` / `apk` 会一并安装。离线安装前请先装好这两个包。

也可以从本仓库 Release 下载对应的 LuCI 包后手动安装：

```sh
opkg install ./luci-app-oxidns_0.1.0-r1_all.ipk
opkg install ./luci-i18n-oxidns-zh-cn_0.1.0-r1_all.ipk
```

在使用 `apk` 的 OpenWrt 系统上：

```sh
apk add --allow-untrusted ./luci-app-oxidns_0.1.0-r1_all.apk
apk add --allow-untrusted ./luci-i18n-oxidns-zh-cn_0.1.0-r1_all.apk
```

离线环境先安装 `yq` 和 `unzip`，再给 `apk add` 加上 `--no-network`。

如果安装后菜单没有出现，重启 `rpcd`：

```sh
/etc/init.d/rpcd restart
```

然后打开 LuCI：`Services -> OxiDNS`。

## 安装 OxiDNS 内核

如果你是从旧的 OpenWrt `oxidns` 包模式迁移，先停止服务并移除旧内核包，避免它继续拥有 `/usr/bin/oxidns` 或 `/etc/init.d/oxidns`：

```sh
/etc/init.d/oxidns stop
opkg remove oxidns
```

如果系统使用 `apk`，对应执行：

```sh
/etc/init.d/oxidns stop
apk del oxidns
```

1. 打开 `Services -> OxiDNS -> Settings`，确认 `Core repository` 为 `svenshi/oxidns`，`Core bundle` 为 `full`。下拉框只列出当前 CPU 架构已发布的 bundle（`standard` / `minimal` 目前只有 x86_64 和 aarch64）。需要 WebUI 时保持 `Enable WebUI` 勾选，并选择 `Official`（使用核心压缩包自带的 WebUI）或 `Custom`（填写 WebUI 压缩包下载地址）。
2. 打开 `Services -> OxiDNS -> Core`，点击 `Install Core`；离线环境也可以点击 `Upload Core` 上传官方 `.tar.gz` archive 或单个 `oxidns` 二进制。
3. 安装成功后，到 `Overview` 启动并启用服务。

LuCI 会按当前设备 CPU 架构选择 OxiDNS Linux musl release archive，例如 `oxidns-x86_64-unknown-linux-musl.tar.gz`。安装时会校验 GitHub release asset 的 SHA256 digest。安装本 LuCI 包时，如果 `/etc/oxidns/config.yaml` 还不存在，会把包内的模板 `/usr/share/oxidns/config.default.yaml` 复制过去（安装内核或保存覆写时若仍不存在也会补上）；已经存在的配置不会被改动。

如果内核已经安装，`Core` 页面提供 `Repair Reinstall` 和 `Upload Core`。`Repair Reinstall` 按设置页中的 bundle 重新下载当前已安装的版本，并按设置的 WebUI 来源处理 WebUI 文件；已安装的 bundle 与设置不一致时，`Core` 和 `Settings` 页会给出提示。它不会安装 latest，也不会作为升级入口。

## 常用页面

- `Overview`：查看内核状态、服务状态、WebUI 入口、配置路径和日志状态。
- `Core`：首次安装、上传安装、修复重装或删除 OxiDNS 内核二进制。
- `Configuration`：查看、保存和校验配置文件。
- `Override`：在不修改配置文件的前提下覆写 runtime / log / api 的值，留空的字段沿用配置文件中的值（以 placeholder 显示），保存前会先用 `oxidns check` 校验合并后的结果。配置文件不存在时该页同样可用：此时以包内默认配置为准校验，保存时会补装默认配置。
- `Logs`：查看运行日志，支持刷新和暂停。
- `Settings`：设置 core repository、bundle、WebUI 开关与来源、代理和工作目录。

## 默认路径

- 二进制：`/usr/bin/oxidns`
- WebUI：`/usr/share/oxidns/webui`
- 配置：`/etc/oxidns/config.yaml`（默认配置模板：`/usr/share/oxidns/config.default.yaml`）
- 运行时配置：`/var/oxidns/config.yaml`（服务启动时由配置文件和 `Override` 页的覆写生成，旁边的 `.meta` 文件记录 WebUI 监听地址和根目录）
- 工作目录：`/var/lib/oxidns`
- 服务脚本：`/etc/init.d/oxidns`

## WebUI

`Settings` 中的 `Enable WebUI`（默认开启）只影响运行时配置：关闭后服务启动时生成的运行时配置会去掉 WebUI 段，不需要重装内核；修改后用 `Save & Restart` 重启服务才会生效。`minimal` bundle 不包含 WebUI，勾选 WebUI 时不能选择它，选择它时 WebUI 开关会自动关闭。

WebUI 文件有两种来源：

- `Official`：使用下载的核心压缩包里自带的 `webui/` 目录，`Install Core` 和 `Repair Reinstall` 时一并安装。
- `Custom`：填写一个 `.tar.gz` 或 `.zip` 压缩包的 http(s) 地址，压缩包根目录（或单层包裹目录）下需要有 `index.html`。安装内核、修复重装时会自动下载并安装，也可以在 `Settings` 页点击 `Download and install WebUI` 单独更新。下载自定义地址时不会带上 GitHub token。

OxiDNS 内核自升级会用自己的 WebUI 覆盖 `/usr/share/oxidns/webui`（旧文件会移到工作目录的 `upgrade-backups`）。如果内核升级后想换回自定义 WebUI，再点一次 `Download and install WebUI` 即可，不需要重启服务。

## 升级与删除

升级 OxiDNS 内核时，请使用 OxiDNS 自带的升级功能，例如内核 WebUI / API / CLI 中的升级能力。LuCI 不提供内核升级入口。

升级 LuCI 插件时，下载新版本 `luci-app-oxidns` 包并重新安装即可。LuCI 页面内不提供自升级。

使用 LuCI 生成的默认 WebUI 路径时，OxiDNS 服务启动会将工作目录中的 `webui` 链接到 `/usr/share/oxidns/webui`，让内核自升级更新正在提供的页面。升级 LuCI 插件后，重启 OxiDNS 服务以应用此修复。如果内核已升级但页面仍是旧版，请在 `Core` 页面运行 `Repair Reinstall`，用当前内核版本对应的发行包恢复 WebUI。

删除 OxiDNS 内核可以在 LuCI 的 `Core` 页面点击 `Remove Core`。该操作会停止并禁用服务，删除 `/usr/bin/oxidns` 和 `/usr/share/oxidns/webui`，但保留 `/etc/oxidns/config.yaml` 和 `/var/lib/oxidns`。

## 私有仓库与下载

路由器需要能直接访问 GitHub Releases 和 release archive。私有仓库或受限网络环境可以在 `Settings` 中配置 GitHub token 或下载代理。Token 和代理值保存后不会在 LuCI 页面中回显，需要清除时请勾选对应清除选项。配置下载代理时需要安装 `curl`，否则 LuCI 会返回明确错误；也可以在 `Core` 页面手动上传 release archive 或二进制进行离线安装。下载代理同样作用于自定义 WebUI 地址的下载，GitHub token 则只会发往 GitHub。

## 已知限制

- 目前只支持 OxiDNS 已发布的 Linux musl release target；`standard` / `minimal` bundle 只在 x86_64 和 aarch64 上可用，其它架构只能选 `full`。
- `Core` 页面只负责首次安装、上传安装和修复重装，不负责版本升级。
- `Override` 页只能覆写值，不能删除配置文件里已有的值；需要删除时请直接编辑 `Configuration` 页中的配置文件。
- `Overview` 的 WebUI 入口根据最近一次生成的运行时配置中的 HTTP listen 地址生成；如果监听 `127.0.0.1`，LuCI 会保留链接并提示需要本机访问或 SSH 隧道。
- 日志页读取 OpenWrt `logread` 中的 OxiDNS 服务 stdout/stderr 输出。
- 可在 `Settings` 中关闭“写入系统日志”（默认开启），保存后需重启 OxiDNS 才会生效。LuCI 会停止服务，等待旧 procd 实例被移除（最多 10 秒），再启动新实例，以应用 stdout/stderr 设置。状态查询失败或停止超时时，重启会中止。替换正在运行的内核前也会执行相同的停止等待。
- `Overview` 上的服务操作（Start / Stop / Restart / Enable / Disable）始终会向系统日志写入一条以 `luci-app-oxidns` 为 tag 的审计记录，包含动作和成功或失败结果。内核未安装、init 脚本缺失或操作失败时同样会记录。这些记录可在 `logread` 原始输出和 LuCI 系统日志页看到；由于日志页只显示 `oxidns[PID]:` 格式的内核输出，审计记录不会出现在 OxiDNS 日志页。
