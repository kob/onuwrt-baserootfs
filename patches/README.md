# v2 patch 层说明

## 基线

`patches/target/` 下 patch 的基线是主线 `immortalwrt24.10` **HEAD 原版**
（`target/linux/armsr/` 下对应文件），目标是我方 XG-040G 自研版。

生成方式（`gen_l2_patch.sh`）：
```bash
git show HEAD:target/linux/armsr/<src> > base
diff -u --label a/target/linux/armsr/<src> --label b/target/linux/armsr/<src> base ours > patch
```

## 清单（L2 armsr 自研，4 项）

| patch | 内容 | md5 |
|---|---|---|
| `100-xg040-platform-sh.patch` | XG-040G sysupgrade 平台脚本（FIT/HDR2 校验、mtd2/mtd3 写入、mtd4 保留、不保留配置 rm upper） | `21294d55f2366590c082930aaee29dd6` |
| `100-xg040-inittab.patch` | tty1 → tty0（串口），删 ttySC0 | `89621ff48665cfd1aa374567594f495f` |
| `100-xg040-gpio-switches.patch` | ten64 GPIO 基址固定 368（去掉主线按内核版本选 640 的分支） | `79276c52b7af1c8f92dc638b9b758e5c` |
| `100-xg040-config-6.6.patch` | 加 `# CONFIG_ACPI_FPDT/FFH is not set`（适配 040） | `6d58a284cbb3c9ad604ce9df49e56b1c` |

## 验证状态（2026-11-30）

4/4 patch 已对主线 HEAD 原版做 `patch -p1 --dry-run` 全部 PASS，
并用真实 `patch -p1` 应用后与目标文件逐字节比对（cmp）全部 MATCH。

验证脚本：`tools/verify_l2_patch.sh`（本地）→ `/home/kob/verify_l2_patch.sh`（VM）。

## 内核树说明（重要）

内核 6.6.23 树（`target/linux/generic/` + `include/kernel-6.6`）是**固定资产**，
不在此 patch 层管理。它是"主线 6.6.159 回退到 6.6.23"的整棵源码树同步，
377 个删除无法用正向 patch 表达，故整体固化、不随主线 pull。
主线更新时只更新用户态包与构建框架，内核树不变。

## 当前构建路径

v2 骨架当前 `target/linux/armsr/` 是完整的我方版（已含上述 4 项自研），
patch 用于**审计与主线更新时重放验证**，不改变当前构建路径。
未来若要切换到"主线 armsr 原版 + 构建时 patch 注入"，
需额外验证 config-6.6 拆分为 armv7/armv8 的结构差异（暂不做）。

---

## L3 标准包 patch（2026-11-30 完成）

### 甄别结论（base-files 31 差异 → 6 真自研 + 25 版本差异丢弃）

**真自研 6 项**（patch 保留）：
| patch | 内容 | md5 |
|---|---|---|
| `100-passwd.patch` | +dnsmasq(uid453)、+telnetadmin(uid0) | `ffc626f58e51c268f47df6baea8b4af5` |
| `101-group.patch` | +dnsmasq | `3c21b6915bf0cfbc199f009fd2fe9255` |
| `102-shadow.patch` | root 密码 hash、+ctuser | `6899320d198438049342861148300a31` |
| `103-rc-common-service-data.patch` | `service_data()`（onu-vendor-blob-base/procd.sh 依赖，不可丢） | `6661d79a142795058fc5a6f0372e25b9` |
| `104-profile.patch` | 整文件重写（/fhrom PATH、LD_LIBRARY_PATH、TZ=CST-8） | `e0472085400eb20a6b3d5373e6efbb18` |
| `105-banner.patch` | OpenWrt 经典 banner（品牌化） | `6a846dc934b26e41d1cec55587383fe5` |

**丢弃 25 项**（纯主线版本差异，用主线新版）：hosts/boot/led/ula/ipcalc/login.sh/
config_generate/sysctl.conf/os-release/80_mount_root 及所有 lib/functions*、preinit、
upgrade、sysupgrade、image-config.in、Makefile 等。

### 注入机制

base-files 是**无源码包**（`PKG_FLAGS:=nonshared`，`cp ./files/*` 直接安装，无 quilt 源码 patch 流程）；
其它标准包是源码包。统一采用 **v2 独立副本 + patch 层 + 应用脚本**：
1. v2 从主线复制 9 个标准包新版目录（24M，主线零改动）；
2. 自研改动存 `patches/packages/<pkg>/`；
3. `image/apply-patches.sh`：主线 pull 后刷新标准包 + 重放全部 patch（幂等）。

脚本已实测：刷新 9 包 → 应用 6 patch → telnetadmin/service_data marker OK。

### 验证状态

6/6 patch 对主线新版 `patch -p1` 真实应用后与目标逐字节 `cmp` MATCH；
应用到 v2 后 6 文件与旧 SDK 逐字节 MATCH；defconfig 后
`dnsmasq-full/ip-full/libuci-lua` 三符号恢复 `=y`（v2 .config 已恢复原始版）。
