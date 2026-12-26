# 补丁层说明

本目录保存 XG-040G 相对官方 ImmortalWrt 25.12 的自研补丁。
`scripts/prepare-source.sh` 会按顺序把它们应用到官源树（`patch -p1 --batch --forward`，已应用自动识别为 `ALREADY_APPLIED`），
并生成 `artifacts/BASE-MANIFEST.txt` 记录每个补丁的 SHA256。

## 基线

- `patches/tree/` 的基线是 ImmortalWrt `openwrt-25.12` 官方树中对应文件（`package/...`、`include/...`、`target/linux/armsr/...`、`feeds/...`）。
- 上游 commit 由 `../upstream.lock` 的 `UPSTREAM_COMMIT` 锁定。
- 设备级 XG040 补丁（inittab / platform.sh / gpio-switches / firstboot / mount-root 等）
  已移至整合仓 `onuwrt-firmware/patches/base-rootfs/`，在底座 rootfs 解包后修整。

生成补丁的方式（示例）：

```bash
git -C <官源树> show <UPSTREAM_COMMIT>:<相对路径> > base
diff -u --label a/<相对路径> --label b/<相对路径> base <我们的版本> > 100-<说明>.patch
```

## 清单

### tree/（2 个，直接 patch 官源树）

| 补丁 | 内容 |
|---|---|
| `100-drop-kmod-deps.patch` | 去掉 firewall4 / ppp / nftables / libnetfilter-conntrack / zerotier / automount / shellsync 的 kmod-* 依赖（设备跑厂商 6.6.23 内核，25.12 的 6.12.122 kmod 无用） |
| `101-drop-default-kmods.patch` | 从 DEFAULT_PACKAGES 去掉 kmod-nft-offload、kmod-nf-nathelper、kmod-fs-vfat（vfat 用于 ESP 挂载，改由固件侧 vendorroot 的 6.6.23 模块承担） |

### package/<路径>/patches（包内源码补丁，由 OpenWrt 构建系统编译该包时应用）

目录结构镜像官源 `package/<路径>`；`scripts/prepare-source.sh` 把其中的 `*.patch` 复制到官源树
`package/<路径>/patches/`（按内容去重，幂等），并记入 `BASE-MANIFEST.txt` 的 `PACKAGE_PATCH_SHA256`。

| 补丁 | 内容 |
|---|---|
| `packages/network/services/odhcpd/0001-config-keep-inuse-interface-over-reload.patch` | 回移植上游 `openwrt/odhcpd` `fad2c8b4`：odhcpd_reload 不再因 `!(ifflags & IFF_RUNNING)` 删除仍在使用的接口（netifd reload 期间 br0 短暂 down 会让 lan 被释放、链路恢复后 DHCPv6/RA 不恢复）；25.12 锁定的 odhcpd `b14cf98c` 存在此问题 |

## 验证

```bash
# 只预检（不修改官源树）
UPSTREAM=<官源树> bash scripts/prepare-source.sh --check

# 真实应用后与目标文件逐字节比对（cmp）确认
UPSTREAM=<官源树> bash scripts/prepare-source.sh
```

- 每次升级 `UPSTREAM_COMMIT` 后都应重跑 `--check`。
- 若出现 `FAIL`：按新基线重新生成对应补丁，更新本文件清单与 `prepare-source.sh` 的顺序（如有新增）。

## 内核与 ko 归属

设备启动的是 mainimg FIT 里的**厂商闭源 6.6.23 内核**，驱动 ko 由整合仓
`onuwrt-firmware` 注入（`files/lib/modules/6.6.23/` 16 个文件 + vendorroot）。

25.12 上游内核为 `6.12.122`（`target/linux/generic/kernel-6.12`），其 vmlinux、
固件镜像与 in-tree ko 均不上设备。`scripts/build-base.sh` 仍正常编译上游内核与已选包
（kmod 依赖链已在源头断开，defconfig 不再选入 kmod 包），导出前由 `scripts/clean-kmod.py` 把
kmod-*（6.12.122 ABI）与 kernel 包从 rootfs 的文件、包管理元数据（25.12 apk：
`/lib/apk/db/installed`、`/etc/apk/world`）、`/etc/modules.d`
中彻底清掉，并剥离其余包依赖里的 kmod-*/kernel 引用。

`UPSTREAM_COMMIT` 只决定用户态包与构建框架的版本；锁到 `openwrt-25.12` 的
`8ad73ba681` 即可获得 25.12 用户态安全修复（uhttpd r6、odhcpd `b14cf98c` r3 等），
且不影响设备实际运行的 6.6.23 内核/ko。
