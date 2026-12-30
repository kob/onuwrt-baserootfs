# onuwrt-baserootfs

XG-040G 光猫（Airoha AN7581 / EN7581，arm64）的 **ImmortalWrt 底座构建源**。

本仓库不 fork ImmortalWrt 完整源码树，只保存「自定义配置 + 少量自研补丁 + 构建脚本 + CI」。
构建时按 `upstream.lock` 锁定官方 ImmortalWrt 25.12 的指定 commit，在官源树上叠加 config 与 patch，
产出一个可复用的 **base rootfs**（tar.gz），交给整合源 [`onuwrt-firmware`](https://github.com/kob/onuwrt-firmware)
叠加原厂 vendorroot、自研包与镜像装配。

> `upgrade/25.12` 分支正常编译上游 6.12.122 内核与已选包（kmod 依赖链已在源头断开）；
> 设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，6.6.23 ABI 对齐 ko 包
> 与 vendorroot 由整合源 `onuwrt-firmware` 注入，本仓库只负责产出纯净 base rootfs。
> 导出前 `scripts/clean-kmod.py` 会把 25.12 编出来的 kmod-*（6.12.122 ABI）与 kernel
> 包从 rootfs 的文件、包管理元数据（apk：`/lib/apk/db/installed`、`/etc/apk/world`）和
> `/etc/modules.d` 中彻底清掉，并剥离其余包依赖里的 kmod-*/kernel 引用；
> 依赖链在源头由 `patches/tree/100-drop-kmod-deps.patch` 等断开。
> seed 中显式关掉了 XG040（Airoha 光猫）用不到的其他 SoC 硬件驱动 kmod。

## 设计原则

- **官源优先**：不复制、不镜像 ImmortalWrt 源码；只锁 commit（`UPSTREAM_COMMIT`），构建时自动 clone / checkout。
- **最小增量**：只保留与官源不同的 config 与 patch；补丁可重复应用（已应用自动识别为 `ALREADY_APPLIED`）。
- **产物可校验**：每次构建输出 `BASE-MANIFEST.txt`，记录官源 commit、config / patch SHA256 与 rootfs SHA256，下游按 SHA256 校验后使用。
- **本地 / 云端同构**：GitHub Actions 与本地执行同一套脚本；所有路径通过环境变量或仓库内相对路径确定，不依赖固定机器路径。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `upstream.lock` | 上游官源定位：`UPSTREAM_URL` / `UPSTREAM_BRANCH` / `UPSTREAM_COMMIT`、`SEED_CONFIG`、`BASE_VERSION` |
| `configs/xg040g-base.config` | 唯一 seed（全部包选择都改这里）：armsr/armv8（aarch64_generic）、argon 主题 + 中文、zerotier、procd/netifd/ubus/rpcd/busybox/apk/firewall4/dnsmasq-full、mtd-utils；25.12 使用 apk（`CONFIG_USE_APK=y`，`include/default-packages.mk` 自动带出 `apk-openssl`）；不编 initramfs；显式关掉其他 SoC 硬件驱动 kmod；从 seed 单独 `cp .config && make defconfig` |
| `patches/tree/*.patch` | 编译期官源树补丁（2 个）：断开 kmod 依赖链、去默认 kmod |
| `patches/packages/<pkg>/*.patch` | 包内源码补丁（odhcpd 1 个），由构建系统在编译该包时应用 |
| `patches/README.md` | 补丁基线、清单与生成 / 验证方法 |
| `scripts/prepare-source.sh` | 在官源树上应用 patch + seed config，并生成 `artifacts/BASE-MANIFEST.txt`；`--check` 仅做预检 |
| `scripts/clean-kmod.py` | 从 rootfs 移除 6.12.122 ABI 的 kmod-*/kernel 包、`/lib/modules`、`/etc/modules.d` 条目，并剥离剩余包依赖里的 kmod-*/kernel 引用（25.12 apk、24.10 opkg 均支持） |
| `scripts/build-base.sh` | 拉取官源（或复用已有树）→ feeds → prepare-source（应用补丁 + seed config）→ 编译内核 + 已选包（`prepare` + `package/compile` + `package/install`）→ clean-kmod → 导出 base rootfs |
| `.github/workflows/build-base.yml` | 云端构建、上传 artifact、发布 Release、触发整合源 |
| `.gitattributes` / `.gitignore` | 换行与忽略规则 |

## 补丁清单

### patches/tree（2 个，直接 patch 官源树）

| 补丁 | 作用 |
|---|---|
| `100-drop-kmod-deps.patch` | 去掉 firewall4 / ppp / nftables / libnetfilter-conntrack / zerotier / automount / shellsync 的 kmod-* 依赖 |
| `101-drop-default-kmods.patch` | 从 DEFAULT_PACKAGES 去掉 kmod-nft-offload、kmod-nf-nathelper、kmod-fs-vfat |

> 设备级 XG040 补丁（inittab / platform.sh / gpio-switches / firstboot / mount-root 等）
> 已移至整合仓 `onuwrt-firmware/patches/base-rootfs/`，在底座 rootfs 解包后修整。

### package/network/services/odhcpd（1 个包内补丁）

| 补丁 | 作用 |
|---|---|
| `0001-config-keep-inuse-interface-over-reload.patch` | 回移植 `openwrt/odhcpd` `fad2c8b4`，修复 reload 时 link-down 接口被释放导致 RA/DHCPv6/DHCPv4 不恢复 |

> 补丁基线：`patches/target` 对应官方 `target/linux/armsr`；`patches/packages/base-files` 对应官方 `package/base-files`；
> `patches/packages/<包路径>/*.patch` 由 `prepare-source.sh` 复制到官源对应包的 `patches/`，构建该包时应用。
> 升级官源 commit 后先跑 `--check`；出现 `FAIL` 时按新基线重新生成补丁。

## 构建

### 前置依赖

- Linux（或 WSL）
- OpenWrt 构建依赖：`build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext git libncurses5-dev libssl-dev python3 python3-setuptools rsync unzip zlib1g-dev file wget curl xz-utils ccache`
- 可访问 GitHub 与 feed 源（或使用本地镜像）

### 本地构建

```bash
# 1) 准备官源树（任意路径，锁定 upstream.lock 中的 commit）
git clone --branch openwrt-25.12 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
git -C ~/immortalwrt checkout <UPSTREAM_COMMIT>

# 2) 预检补丁（只读）
UPSTREAM=~/immortalwrt bash scripts/prepare-source.sh --check

# 3) 应用补丁 + seed config，并生成 artifacts/BASE-MANIFEST.txt
UPSTREAM=~/immortalwrt bash scripts/prepare-source.sh

# 4) 编译内核 + 已选包并导出 base rootfs
#    WORK 可指定工作目录（默认：仓库内 .work/immortalwrt-base）
WORK=~/immortalwrt bash scripts/build-base.sh
```

产物：

- `artifacts/base-rootfs-<BASE_VERSION>.tar.gz`
- `artifacts/BASE-MANIFEST.txt`，字段：
  - `BASE_VERSION`
  - `UPSTREAM_COMMIT`
  - `PATCH_COUNT`
  - `SEED_CONFIG`
  - `CONFIG_SHA256`
  - `PATCH_SHA256 <相对路径> <sha256>`（每个补丁一行）
  - `BASE_ROOTFS_SHA256`

### 云端构建（GitHub Actions）

Actions 页面现在有 **3 个独立工作流**，按需求选择其一运行（建议先切到 `upgrade/25.12` 分支）：

| 工作流 | 适用场景 | 关键输入 |
|---|---|---|
| **1. Full build (official ImmortalWrt)** | 改官源 commit / seed config / 补丁后全量重编 | `base_version`、`publish_release` |
| **2. Repackage base (clean-kmod only)** | 只重做 clean-kmod 清理、门禁校验、打包（约 35 秒，跳过 clone/feeds/make world） | `from_tag`（默认最新 `base-*` Release）、`base_version`、`publish_release` |
| **3. Add APK packages to base** | 在已有 base rootfs 上追加 `.apk` 包并产出新底座（约 35 秒） | `apk_source`、`apk_release_tag`、`from_tag`、`base_version`、`publish_release` |

#### 追加 APK 包的两种方式（工作流 3）

- **方式 A：`apk_source=repo_dir`**：将 `*.apk` 提交到本仓库 `extra-apks/` 目录后运行，自动合入该目录下全部 `.apk`。
- **方式 B：`apk_source=release` + `apk_release_tag=<tag>`**：把 `.apk` 作为某个 Release 的 assets 上传，运行时从该 Release 下载 aarch64 `.apk`；大二进制无需进 git。

安装使用 Alpine 官方静态 `apk` 3.x 在隔离空 root 中解包，再合并文件、`/lib/apk/db/installed` 条目与 `/etc/apk/world` 到目标 rootfs；完成后同样执行 clean-kmod 门禁与 manifest 校验。

所有工作流共用 `.github/actions/publish-base`：上传 artifact、以 `BASE_VERSION` 发布 Release（已存在同名 tag 会直接报错拒绝覆盖），并用 `BASE_REPO_TOKEN` 触发 `onuwrt-firmware` 的 `build-firmware.yml`（`pon_variant=both`，`base_version=<BASE_VERSION>`）。

| input | 说明 |
|---|---|
| `base_version` | 覆盖本次底座版本号（留空用 `upstream.lock` 的 `BASE_VERSION`）；发布新底座前需递增 |
| `publish_release` | `true`：上传 artifact → 发布 Release → 触发整合源；`false`：只构建并上传 artifact |
| `from_tag` | 作为基础的上一次 `base-*` Release tag（留空 = 同仓最新） |
| `apk_source` / `apk_release_tag` | 见「追加 APK 包的两种方式」 |

- 私有依赖仓库需在 Settings → Secrets and variables → Actions 添加 `BASE_REPO_TOKEN`（具备跨仓下载与 `Actions: write` 权限的 PAT）；Fork 不继承上游 Secret。
- 公开仓库下载可匿名，但跨仓触发下游仍需 token。

## 交接给整合源

- 整合源 `onuwrt-firmware` 的 `base.lock` 记录 `BASE_VERSION`、`BASE_REPO`、`BASE_ROOTFS_NAME`、`BASE_ROOTFS_SHA256`。
- `scripts/pull-base.sh release` 从本仓库 Release 下载 tarball 并按 SHA256 校验，解包到 `image/base-artifact/rootfs`（保留原始权限位）。
- 上游发布新版并通过 `workflow_dispatch` 的 `base_version` 触发整合源时，整合源会从同一 Release 的 `BASE-MANIFEST.txt` 读取 `BASE_ROOTFS_SHA256`，无需手改 lock。

## 升级官源 / 发新底座

1. 修改 `upstream.lock` 的 `UPSTREAM_COMMIT`（必要时 `UPSTREAM_BRANCH`）与 `BASE_VERSION`。
2. `UPSTREAM=<官源树> bash scripts/prepare-source.sh --check`；若有 `FAIL`，按新基线重新生成对应补丁并更新 `patches/README.md`。
3. 本地 `bash scripts/build-base.sh` 验证，或直接在 Actions 触发构建发布。

## 许可与致谢

- 补丁与脚本为本项目自研；上游 ImmortalWrt 遵循其各自许可（GPL-2.0 等）。
- 原厂固件 blob 不在本仓库分发。
