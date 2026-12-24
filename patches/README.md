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

### target/linux/armsr（5 个）

| 补丁 | 内容 |
|---|---|
| `100-xg040-config-6.6.patch` | 关闭 `CONFIG_ARM64_ERRATUM_3194386`、`CONFIG_DRM_FBDEV_*`、`CONFIG_ACPI_FPDT/FFH` 等（适配 040 平台） |
| `100-xg040-gpio-switches.patch` | ten64 GPIO 基址固定 368（去掉主线按内核版本选 640 的分支） |
| `100-xg040-inittab.patch` | `tty1` → `tty0`（串口控制台），删 `ttySC0` |
| `100-xg040-platform-sh.patch` | XG-040G sysupgrade 平台脚本（FIT/HDR2 校验、mtd2/mtd3 写入、保留 mtd4、不保留配置时清理 overlay） |
| `101-xg040-abi-align.patch` | 打开 `PERF_EVENTS` / `MODULES_TREE_LOOKUP` / `KPROBES` / `FUNCTION_ERROR_INJECTION`，使 `struct module` 布局与原厂 ko 对齐（`this_module` 0x4c0） |

### package/base-files（6 个）

| 补丁 | 内容 |
|---|---|
| `100-passwd.patch` | 增加 `dnsmasq`（uid 453）、`telnetadmin`（uid 0）用户 |
| `101-group.patch` | 增加 `dnsmasq` 组 |
| `102-shadow.patch` | root 密码 hash、增加 `ctuser` |
| `103-rc-common-service-data.patch` | 增加 `service_data()`（原厂 `procd.sh` 依赖） |
| `104-profile.patch` | 重写 profile（`/fhrom` PATH、`LD_LIBRARY_PATH`、`TZ=CST-8`） |
| `105-banner.patch` | 品牌化登录 banner |

## 验证

```bash
# 只预检（不修改官源树）
UPSTREAM=<官源树> bash scripts/apply-overlay.sh --check

# 真实应用后与目标文件逐字节比对（cmp）确认
UPSTREAM=<官源树> bash scripts/apply-overlay.sh
```

- 每次升级 `UPSTREAM_COMMIT` 后都应重跑 `--check`。
- 若出现 `FAIL`：按新基线重新生成对应补丁，更新本文件清单与 `apply-overlay.sh` 的顺序（如有新增）。

## 内核树说明

`target/linux/armsr/config-6.6` 等 target 侧文件由本补丁层管理；
`target/linux/generic/` 与 `include/kernel-6.6` 属于固定资产（与官方 6.6.23 对齐），
不随主线 pull 更新，也不在本补丁层管理。主线更新时只更新用户态包与构建框架。
