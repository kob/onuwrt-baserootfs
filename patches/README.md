# 补丁层说明

本目录保存 XG-040G 相对官方 ImmortalWrt 24.10 的自研补丁。
`scripts/apply-overlay.sh` 会按顺序把它们应用到官源树（`patch -p1 --batch --forward`，已应用自动识别为 `ALREADY_APPLIED`），
并生成 `artifacts/BASE-MANIFEST.txt` 记录每个补丁的 SHA256。

## 基线

- `patches/target/` 的基线是 ImmortalWrt `openwrt-24.10` 官方树中的 `target/linux/armsr/` 对应文件。
- `patches/packages/base-files/` 的基线是官方 `package/base-files/` 对应文件。
- 上游 commit 由 `../upstream.lock` 的 `UPSTREAM_COMMIT` 锁定。

生成补丁的方式（示例）：

```bash
git -C <官源树> show <UPSTREAM_COMMIT>:target/linux/armsr/<文件> > base
diff -u --label a/target/linux/armsr/<文件> --label b/target/linux/armsr/<文件> base <我们的版本> > 100-xg040-<说明>.patch
```

## 清单

### target/（5 个，直接 patch 官源树）

| 补丁 | 内容 |
|---|---|
| `100-xg040-config-6.6.patch` | 关闭 `CONFIG_ARM64_ERRATUM_3194386`、`CONFIG_DRM_FBDEV_*`、`CONFIG_ACPI_FPDT/FFH` 等（适配 040 平台） |
| `100-xg040-gpio-switches.patch` | ten64 GPIO 基址固定 368（去掉主线按内核版本选 640 的分支） |
| `100-xg040-inittab.patch` | `tty1` → `tty0`（串口控制台），删 `ttySC0` |
| `100-xg040-platform-sh.patch` | XG-040G sysupgrade 平台脚本：仅接受 0x2e00000 字节完整 mainimg（HDR2 + FIT@0x2100 + hsqs@0x600000），整包写入唯一可写的 `mtd6`（mtd3+mtd4 物理别名，mtd0–mtd5 硬件只读）；`-n` 时对 `rootfs_data` UBI 卷执行 `ubiupdatevol -t` 恢复出厂；修复原 229 行 CRLF 导致 ash 解析失败、`/sbin/mtd-musl` 不存在等问题 |
| `101-xg040-abi-align.patch` | 打开 `PERF_EVENTS` / `MODULES_TREE_LOOKUP` / `KPROBES` / `FUNCTION_ERROR_INJECTION`，使 `struct module` 布局与原厂 ko 对齐（`this_module` 0x4c0） |

### package/base-files（8 个，直接 patch 官源树）

| 补丁 | 内容 |
|---|---|
| `100-passwd.patch` | 增加 `dnsmasq`（uid 453）、`telnetadmin`（uid 0）用户 |
| `101-group.patch` | 增加 `dnsmasq` 组 |
| `102-shadow.patch` | root 密码 hash、增加 `ctuser` |
| `103-rc-common-service-data.patch` | 增加 `service_data()`（原厂 `procd.sh` 依赖） |
| `104-profile.patch` | 重写 profile（`/fhrom` PATH、`LD_LIBRARY_PATH`、`TZ=CST-8`） |
| `105-banner.patch` | 品牌化登录 banner |
| `106-xg040-firstboot.patch` | 重写 `/sbin/firstboot`：恢复出厂直接对 `rootfs_data` UBI 卷执行 `ubiupdatevol -t`，不再依赖 `jffs2reset` 的 `find_mount_point` / `overlay_delete` 分支；Linux 6.6 UBIFS 在空卷挂载时自动 `create_default_filesystem`（`fs/ubifs/sb.c:641`），重启后自动重建持久 overlay |
| `107-xg040-mount-root.patch` | 新增 `/sbin/xg040-mount-root` 并让 `80_mount_root` 调用它：按 `ubiN:rootfs_data` 卷名挂载（规避原厂内核 UBI 动态 major 导致 fstools `/dev/ubiN_V` 打不开 EINVAL）；挂载失败回落 tmpfs RAM overlay 保证 br0/SSH 可排障 |

### package/<路径>/patches（包内源码补丁，由 OpenWrt 构建系统编译该包时应用）

目录结构镜像官源 `package/<路径>`；`scripts/apply-overlay.sh` 把其中的 `*.patch` 复制到官源树
`package/<路径>/patches/`（按内容去重，幂等），并记入 `BASE-MANIFEST.txt` 的 `PACKAGE_PATCH_SHA256`。

| 补丁 | 内容 |
|---|---|
| `packages/network/services/odhcpd/0001-config-keep-inuse-interface-over-reload.patch` | 回移植上游 `openwrt/odhcpd` `fad2c8b4`：odhcpd_reload 不再因 `!(ifflags & IFF_RUNNING)` 删除仍在使用的接口（netifd reload 期间 br0 短暂 down 会让 lan 被释放、链路恢复后 DHCPv6/RA 不恢复）；24.10 锁定的 odhcpd `b14cf98c` 存在此问题 |

## 验证

```bash
# 只预检（不修改官源树）
UPSTREAM=<官源树> bash scripts/apply-overlay.sh --check

# 真实应用后与目标文件逐字节比对（cmp）确认
UPSTREAM=<官源树> bash scripts/apply-overlay.sh
```

- 每次升级 `UPSTREAM_COMMIT` 后都应重跑 `--check`。
- 若出现 `FAIL`：按新基线重新生成对应补丁，更新本文件清单与 `apply-overlay.sh` 的顺序（如有新增）。

## 内核与 ko 归属

设备启动的是 mainimg FIT 里的**厂商闭源 6.6.23 内核**，驱动 ko 来自
`onuwrt-firmware` 层 L2 同步的 `02-vendorroot/files/`（原厂 blob），
**ImmortalWrt 的 `make world` 产出的内核与 in-tree ko 均不上设备**。

因此 `scripts/build-base.sh` 在导出底座 tar 前会显式执行：

1. 删除 `$R/lib/modules/6.6.*`（上游按 `include/kernel-6.6` 编出的 6.6.159/6.6.163 等 in-tree ko）；
2. 注入本仓 `files/lib/modules/6.6.23/` 下的 16 个自有 ko（按官方 6.6.23 + `101-xg040-abi-align.patch`
   ABI 对齐厂商内核，含 `nf_tproxy_shim.ko`，vermagic `6.6.23 SMP mod_unload aarch64`）。

`UPSTREAM_COMMIT` 只决定用户态包与构建框架的版本；顶到 `openwrt-24.10` HEAD
（`dddb32150f`）即可获得 uhttpd r6 等全部用户态安全修复，且不影响 6.6.23 内核/ko。
