# onuwrt-baserootfs — 底座源（轻量，直接引用官源）

**不 fork ImmortalWrt 完整源码树。** 本仓库只放我们自己的东西：

```
upstream.lock                        # 官源地址/分支/锁定 commit + seed 名 + 底座版本号
configs/xg040g-base.config           # 自定义 seed config（叠加在官源默认之上）
patches/target/*.patch               # 5 个内核/target 自有补丁
patches/packages/base-files/*.patch  # 6 个 base-files 自有补丁
scripts/apply-overlay.sh             # 官源树上套 config + patch（--check 预检）
scripts/build-base.sh                # 拉官源 -> 套 overlay -> make world -> 导出 base rootfs
.github/workflows/build-base.yml     # CI：云端编译底座，发 Release
```

## 本地流程

```bash
# 1. 先预检 11 个补丁能否贴到指定官源 commit
UPSTREAM=/mnt/build2/immortalwrt24.10 bash scripts/apply-overlay.sh --check

# 2. 完整编底座（自动 clone 官源并锁定 upstream.lock 的 commit）
bash scripts/build-base.sh
```

产物在 `artifacts/`：`base-rootfs-<BASE_VERSION>.tar.gz` + `BASE-MANIFEST.txt`
（含官源 commit、11 个补丁 SHA256、config SHA256、rootfs SHA256）。

## 交接给整合源

每次发 Release 时把 `artifacts/*` 发布；整合源 `onuwrt-firmware` 按 `BASE_VERSION`
拉取并校验 `BASE_ROOTFS_SHA256` 后，解包到 `image/base-artifact/rootfs` 再做装配。

## 升级官源 / 补丁漂移

1. 改 `upstream.lock` 的 `UPSTREAM_COMMIT`（或 `UPSTREAM_BRANCH`）。
2. `bash scripts/apply-overlay.sh --check` 预检；若 FAIL，按新基线重生成对应补丁。
3. 递增 `BASE_VERSION`，跑 `build-base.sh` 发新 Release。
