#!/bin/bash
# build-base.sh — 拉官源 -> 套 overlay -> make world -> 导出 base rootfs + manifest
# 本地和 GitHub Actions 共用同一脚本
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-/mnt/build2/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"

# 1) 官源（不存在则 clone 并锁定到指定 commit）
if [ ! -d "$WORK/.git" ]; then
    echo "=== clone 官源 $UPSTREAM_URL ($UPSTREAM_BRANCH) -> $WORK ==="
    git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$WORK"
fi
cd "$WORK"
echo "=== 锁定官源 commit $UPSTREAM_COMMIT ==="
git checkout -q "$UPSTREAM_COMMIT" || git fetch --depth 1 origin "$UPSTREAM_COMMIT" && git checkout -q FETCH_HEAD

# 2) 套用我们的 config + patch
bash "$REPO/scripts/apply-overlay.sh"

# 3) feeds + make world
./scripts/feeds update -a
./scripts/feeds install -a
make -j"$(nproc)" world

# 4) 导出底座 rootfs（打包成 tar.gz，交接给整合源）
R="$WORK/build_dir/target-aarch64_generic_musl/root-armsr"
[ -d "$R" ] || { echo "ERROR: rootfs 未生成: $R"; exit 1; }
tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
echo "=== 底座产物就绪 ==="
ls -lh "$OUT"
cat "$OUT/BASE-MANIFEST.txt"
