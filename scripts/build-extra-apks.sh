#!/bin/bash
# build-extra-apks.sh — 只编译扩展包 (.apk)，不构建内核与完整 rootfs
# 产物为适配 base-* 底座的 aarch64_generic .apk 集合，可直接交给
# workflow 3 (3. Add APK packages to base) 叠加发布。
set -eu
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/base-common.sh"

UPSTREAM=${UPSTREAM:-${WORK:-$REPO/.work/immortalwrt-base}}
HELLOWORLD_COMMIT=${HELLOWORLD_COMMIT:-3e29e74bea5145eb36058194156cc4eba3d18562}
EXTRA_APK_DIR=${EXTRA_APK_DIR:-$REPO/extra-apks}

[ -d "$UPSTREAM/.git" ] || { echo "ERROR: 未找到官源树 $UPSTREAM"; exit 1; }
GOT=$(git -C "$UPSTREAM" rev-parse HEAD)
[ "$GOT" = "$UPSTREAM_COMMIT" ] || { echo "ERROR: 官源 commit $GOT != $UPSTREAM_COMMIT"; exit 1; }

echo "=== 扩展包源: 官源 $UPSTREAM_COMMIT + helloworld $HELLOWORLD_COMMIT ==="
grep -q '^src-git.*helloworld ' "$UPSTREAM/feeds.conf.default" || \
    echo "src-git-full helloworld https://github.com/fw876/helloworld.git;dev" >> "$UPSTREAM/feeds.conf.default"
(cd "$UPSTREAM" && ./scripts/feeds update helloworld && ./scripts/feeds install -a -p helloworld)

# seed config（与底座同 commit/同 target）+ 扩展包差异
cp -f "$REPO/configs/xg040g-base.config" "$UPSTREAM/.config"
cat "$REPO/configs/xg040g-extra-apks.config" >> "$UPSTREAM/.config"
(cd "$UPSTREAM" && make defconfig >/dev/null)

# 仅编译包（不执行 make world / target/compile / 打包 rootfs）
echo "=== 仅编译 .apk 包（不做全量构建） ==="
(cd "$UPSTREAM" && make -j"$(nproc)" package/compile && make -j1 package/install)

rm -rf "$EXTRA_APK_DIR" && mkdir -p "$EXTRA_APK_DIR"
find "$UPSTREAM/bin/packages" -name '*.apk' -type f -exec cp -f {} "$EXTRA_APK_DIR/" \;
echo "=== 扩展包产物 ($(ls -1 "$EXTRA_APK_DIR"/*.apk | wc -l) 个) ==="
ls -lh "$EXTRA_APK_DIR"/*.apk
