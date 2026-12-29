# onuwrt-baserootfs

XG-040G 光猫（Airoha AN7581 / EN7581，arm64）的 **ImmortalWrt 底座构建源**。

本仓库不 fork ImmortalWrt 完整源码树，只保存「自定义配置 + 少量自研补丁 + 构建脚本 + CI」。
构建时按 `upstream.lock` 锁定官方 ImmortalWrt 24.10 的指定 commit，在官源树上叠加 config 与 patch，
产出一个可复用的 **base rootfs**（tar.gz），交给整合源 [`onuwrt-firmware`](https://github.com/kob/onuwrt-firmware)
叠加原厂 vendorroot、自研包与镜像装配。

## 设计原则

- **官源优先**：不复制、不镜像 ImmortalWrt 源码；只锁 commit（`UPSTREAM_COMMIT`），构建时自动 clone / checkout。
- **最小增量**：只保留与官源不同的 config 与 patch；补丁可重复应用（已应用自动识别为 `ALREADY_APPLIED`）。
- **产物可校验**：每次构建输出 `BASE-MANIFEST.txt`，记录官源 commit、config / patch SHA256 与 rootfs SHA256，下游按 SHA256 校验后使用。
- **本地 / 云端同构**：GitHub Actions 与本地执行同一套脚本；所有路径通过环境变量或仓库内相对路径确定，不依赖固定机器路径。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `upstream.lock` | 上游官源定位：`UPSTREAM_URL` / `UPSTREAM_BRANCH` / `UPSTREAM_COMMIT`、`SEED_CONFIG`、`BASE_VERSION` |
| `configs/xg040g-base.config` | 纯净 ImmortalWrt 基座 seed：armsr/armv8（aarch64_generic）、argon 主题 + 中文、zerotier、procd/netifd/ubus/rpcd/busybox/opkg/firewall4/dnsmasq-full，以及 nf-conntrack/nat/flow/tproxy/socket 等 kmod；不编 initramfs |
| `configs/xg040g-base-vendor.config` | 同上，另加 `CONFIG_PACKAGE_onu-vendor-root=y`（原厂态进 `/vendorroot` 的形态） |
| `configs/xg040g.config` | 型号相关自研包选择：`luci-app-onu`、`onu-rpcd`、`onu-init`、`onu-mcast`、`onu-vendor-blob-common`、`onu-vendor-blob-xg040g` |
| `patches/target/*.patch` | 对 `target/linux/armsr` 的自研补丁（5 个） |
| `patches/packages/base-files/*.patch` | 对 `package/base-files` 的自研补丁（6 个） |
| `patches/README.md` | 补丁基线、清单与生成 / 验证方法 |
| `scripts/prepare-source.sh` | 在官源树上应用 patch + seed config，并生成 `artifacts/BASE-MANIFEST.txt`；`--check` 仅做预检 |
| `scripts/build-base.sh` | 拉取官源（或复用已有树）→ 套 overlay → feeds → `make world` → 导出 base rootfs |
| `.github/workflows/build-base.yml` | 云端构建、上传 artifact、发布 Release、触发整合源 |
| `.gitattributes` / `.gitignore` | 换行与忽略规则 |

## 补丁清单

### target/linux/armsr（5 个）

| 补丁 | 作用 |
|---|---|
| `100-xg040-config-6.6.patch` | 关闭 `CONFIG_ARM64_ERRATUM_3194386`、`CONFIG_DRM_FBDEV_*`、`CONFIG_ACPI_FPDT/FFH` 等（适配 040 平台） |
| `100-xg040-gpio-switches.patch` | ten64 GPIO 基址固定为 368（去掉主线按内核版本分支到 640 的逻辑） |
| `100-xg040-inittab.patch` | 串口控制台 `tty1` → `tty0`，去掉 `ttySC0` |
| `100-xg040-platform-sh.patch` | XG-040G sysupgrade 平台脚本：FIT/HDR2 校验、mtd2/mtd3 写入、保留 mtd4、不保留配置时清理 overlay |
| `101-xg040-abi-align.patch` | 打开 `PERF_EVENTS` / `MODULES_TREE_LOOKUP` / `KPROBES` / `FUNCTION_ERROR_INJECTION`，使 `struct module` 布局与原厂 ko 对齐（`this_module` 0x4c0） |

### package/base-files（6 个）

| 补丁 | 作用 |
|---|---|
| `100-passwd.patch` | 增加 `dnsmasq`（uid 453）、`telnetadmin`（uid 0）用户 |
| `101-group.patch` | 增加 `dnsmasq` 组 |
| `102-shadow.patch` | root 密码 hash、增加 `ctuser` |
| `103-rc-common-service-data.patch` | 增加 `service_data()`（原厂 `procd.sh` 依赖） |
| `104-profile.patch` | 重写 profile（`/fhrom` PATH、`LD_LIBRARY_PATH`、`TZ=CST-8`） |
| `105-banner.patch` | 品牌化登录 banner |

> 补丁基线：`patches/target` 对应官方 `target/linux/armsr`；`patches/packages/base-files` 对应官方 `package/base-files`。
> 升级官源 commit 后先跑 `--check`；出现 `FAIL` 时按新基线重新生成补丁。

## 构建

### 前置依赖

- Linux（或 WSL）
- OpenWrt 构建依赖：`build-essential clang flex bison g++ gawk gcc-multilib g++-multilib gettext git libncurses5-dev libssl-dev python3 python3-setuptools rsync unzip zlib1g-dev file wget curl xz-utils ccache`
- 可访问 GitHub 与 feed 源（或使用本地镜像）

### 本地构建

```bash
# 1) 准备官源树（任意路径，锁定 upstream.lock 中的 commit）
git clone --branch openwrt-24.10 https://github.com/immortalwrt/immortalwrt.git ~/immortalwrt
git -C ~/immortalwrt checkout <UPSTREAM_COMMIT>

# 2) 预检补丁（只读）
UPSTREAM=~/immortalwrt bash scripts/prepare-source.sh --check

# 3) 应用补丁 + seed config，并生成 artifacts/BASE-MANIFEST.txt
UPSTREAM=~/immortalwrt bash scripts/prepare-source.sh

# 4) 全量构建并导出 base rootfs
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

Actions → **Build XG040 ImmortalWrt Base** → Run workflow：

| input | 说明 |
|---|---|
| `publish_release` | `true`：构建 → 上传 artifact → 以 `BASE_VERSION` 为 tag 发布 Release（`base-rootfs-*.tar.gz` + `BASE-MANIFEST.txt`）→ 触发 `<当前 owner>/onuwrt-firmware` 的 `build-firmware.yml`（`pon_variant=both`，`base_version=<BASE_VERSION>`）；`false`：只构建并上传 artifact |

- **Fork 使用方式：需要把 `onuwrt-baserootfs`、`onuwrt-kbuild`、`onuwrt-firmware` 三个仓一起 Fork 到自己账号**，并把固件仓 `base.lock` / `kbuild.lock` 的地址改为自己的两个 Fork。全部依赖为自己账号下的公开 Fork 时，固件仓下载 Release 使用自带 `GITHUB_TOKEN`，无需任何额外 Secret。
- 跨仓触发下游 workflow 需要 secret `FIRMWARE_REPO_TOKEN`（兼容旧名 `BASE_REPO_TOKEN`），值为对目标固件仓有 `Actions: write` 权限的 PAT；目标仓库默认是 `<当前 owner>/onuwrt-firmware`，可用 repo variable `FIRMWARE_REPO` 覆盖。未配置该令牌时触发步骤自动跳过，不影响底座 Release。
- Fork 不会继承上游的 Secret。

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
