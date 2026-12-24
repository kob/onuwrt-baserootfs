#!/bin/bash
# build-base.sh — 拉官源 -> 套 overlay -> make world -> 导出 base rootfs + manifest
# 本地和 GitHub Actions 共用同一脚本
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-$REPO/.work/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"

# 1) 官源（不存在则 clone 并锁定到指定 commit）
if [ ! -d "$WORK/.git" ]; then
    echo "=== clone 官源 $UPSTREAM_URL ($UPSTREAM_BRANCH) -> $WORK ==="
    git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$WORK"
fi
cd "$WORK"
echo "=== 锁定官源 commit $UPSTREAM_COMMIT ==="
if ! git checkout -q "$UPSTREAM_COMMIT" 2>/dev/null; then
    git fetch --depth 1 origin "$UPSTREAM_COMMIT"
    git checkout -q FETCH_HEAD
fi

# 2) feeds 必须在 apply-overlay（make defconfig 叠加 seed）之前：
#    seed 里的 luci-theme-argon / zerotier / luci-app-zerotier 等属于 feeds 包，
#    只有 feeds install -a 建好 package/feeds/* 符号链后，make defconfig 才认得这些符号，
#    否则会被静默丢弃。
echo "=== 更新并安装 feeds ==="
./scripts/feeds update -a
./scripts/feeds install -a

# 3) 套用我们的 config + patch（内含 make defconfig 叠加 seed + 生成 manifest）
UPSTREAM="$WORK" bash "$REPO/scripts/apply-overlay.sh"

# 4) make world
make -j"$(nproc)" world

# 5) 导出底座 rootfs（打包成 tar.gz，交接给整合源）
R="$WORK/build_dir/target-aarch64_generic_musl/root-armsr"
[ -d "$R" ] || { echo "ERROR: rootfs 未生成: $R"; exit 1; }

# 5a) 剔除上游 in-tree 内核/ko，注入我方 6.6.23 ABI 对齐 ko 包
#     设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，驱动 ko 来自
#     firmware 层 L2 同步的 vendorroot blob（02-vendorroot/files）；
#     OpenWrt make world 按 include/kernel-6.6 编出的 6.6.159/6.6.163
#     内核与 ko 均不会被设备加载，直接丢弃，避免混入不兼容 vermagic。
rm -rf "$R/lib/modules"/6.6.*
mkdir -p "$R/lib/modules/6.6.23"
cp -a "$REPO/files/lib/modules/6.6.23/." "$R/lib/modules/6.6.23/"
echo "=== 内核模块已对齐为自有 6.6.23 ko 包（$(ls "$R/lib/modules/6.6.23"/*.ko | wc -l) 个）==="

tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
echo "=== 底座产物就绪 ==="
ls -lh "$OUT"
cat "$OUT/BASE-MANIFEST.txt"
