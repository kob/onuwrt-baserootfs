#!/bin/bash
# build-base.sh — 拉官源 -> feeds -> 套 overlay -> 编译内核+全部包 -> 注入 6.6.23 ko -> 导出 base rootfs + manifest
# 本地和 GitHub Actions 共用同一脚本
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-$REPO/.work/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"

# 1) 官源（不存在则 clone 并锁定到指定 commit）
#    缓存恢复会先创建 $WORK（内含 staging_dir/build_dir/.ccache），但没有 .git；
#    此时先 clone 到临时目录再叠加覆盖，保留已缓存的编译产物。
if [ ! -d "$WORK/.git" ]; then
    echo "=== clone 官源 $UPSTREAM_URL ($UPSTREAM_BRANCH) -> $WORK ==="
    if [ -d "$WORK" ]; then
        TMP_CLONE="$WORK.clone"
        rm -rf "$TMP_CLONE"
        git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$TMP_CLONE"
        cp -a "$TMP_CLONE/." "$WORK/"
        rm -rf "$TMP_CLONE"
    else
        git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$WORK"
    fi
    # 缓存里的 build_dir/staging_dir 带编译时的 stamp mtime；新 clone 的源码文件
    # 是当前时间，会让 make 误判源码更新而全量重编 host tools/toolchain。
    # 把非缓存目录的源码 mtime 统一回拨，确保缓存命中后真正跳过重编。
    find "$WORK" \
        \( -path "$WORK/.git" -o -path "$WORK/staging_dir" -o -path "$WORK/build_dir" \
           -o -path "$WORK/dl" -o -path "$WORK/.ccache" -o -path "$WORK/tmp" -o -path "$WORK/bin" \) -prune \
        -o -type f -exec touch -d '2020-01-01' {} +
fi
cd "$WORK"
echo "=== 锁定官源 commit $UPSTREAM_COMMIT ==="
if ! git checkout -q "$UPSTREAM_COMMIT" 2>/dev/null; then
    git fetch --depth 1 origin "$UPSTREAM_COMMIT"
    git checkout -q FETCH_HEAD
fi

# 25.12 上游新增 video feed，XG040 用不到；移除避免克隆/注册多余包
sed -i '/^src-git video /d' feeds.conf.default

# 2) feeds 必须在 apply-overlay（make defconfig 叠加 seed）之前：
#    seed 里的 luci-theme-argon / zerotier / luci-app-zerotier 等属于 feeds 包，
#    只有 feeds install -a 建好 package/feeds/* 符号链后，make defconfig 才认得这些符号，
#    否则会被静默丢弃。
echo "=== 更新并安装 feeds ==="
./scripts/feeds update -a
./scripts/feeds install -a

# 3) 套用我们的 config + patch（内含 make defconfig 叠加 seed + 生成 manifest）
UPSTREAM="$WORK" bash "$REPO/scripts/apply-overlay.sh"

# 4) 正常编译：内核 + 全部包（含 kmod）
#    设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，但 25.12 的 6.12.122 内核
#    与 kmod 仍按正常流程编译（kmod 依赖内核符号/ABI，空包方案会导致依赖闭合失真）；
#    设备实际加载的 6.6.23 ko 在步骤 5a 注入。
echo "=== 编译内核 + 全部包（含 kmod） ==="
make -j"$(nproc)" prepare
make -j"$(nproc)" package/compile || make -j1 V=s package/compile
make -j1 V=s package/install

# 5) 导出底座 rootfs（打包成 tar.gz，交接给整合源）
R="$WORK/build_dir/target-aarch64_generic_musl/root-armsr"
[ -d "$R" ] || { echo "ERROR: rootfs 未生成: $R"; exit 1; }

# 5a) 剔除上游 in-tree 内核/ko，注入我方 6.6.23 ABI 对齐 ko 包
#     清掉 6.12 的 modules.builtin 空桩目录与任何上游 ko，避免混入不兼容 vermagic。
rm -rf "$R/lib/modules"/6.*
mkdir -p "$R/lib/modules/6.6.23"
cp -a "$REPO/files/lib/modules/6.6.23/." "$R/lib/modules/6.6.23/"
echo "=== 内核模块已对齐为自有 6.6.23 ko 包（$(ls "$R/lib/modules/6.6.23"/*.ko | wc -l) 个）==="

tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
echo "=== 底座产物就绪 ==="
ls -lh "$OUT"
cat "$OUT/BASE-MANIFEST.txt"
