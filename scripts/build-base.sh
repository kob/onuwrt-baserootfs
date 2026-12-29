#!/bin/bash
# build-base.sh — 拉官源 -> prepare-source -> make world -> 清 6.6 kmod -> 导出纯净 base rootfs + manifest
# 本地和 GitHub Actions 共用同一脚本
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-$REPO/.work/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"

# 1) 官源（不存在则 clone 并锁定到指定 commit）
# 缓存恢复会先创建 $WORK（内含 staging_dir/build_dir/.ccache），但没有 .git；
# 此时先 clone 到临时目录再叠加覆盖，保留已缓存的编译产物，并把非缓存源码 mtime 回拨。
if [ ! -d "$WORK/.git" ]; then
    echo "=== clone 官源 $UPSTREAM_URL ($UPSTREAM_BRANCH) -> $WORK ==="
    TMP_CLONE="$WORK.clone"
    rm -rf "$TMP_CLONE"
    if [ -d "$WORK" ]; then
        git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$TMP_CLONE"
        cp -a "$TMP_CLONE/." "$WORK/"
        rm -rf "$TMP_CLONE"
    else
        git clone --branch "$UPSTREAM_BRANCH" "$UPSTREAM_URL" "$WORK"
    fi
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

# 2) feeds 必须在 prepare-source（make defconfig 叠加 seed）之前：
#    seed 里的 luci-theme-argon / zerotier / luci-app-zerotier 等属于 feeds 包，
#    只有 feeds install -a 建好 package/feeds/* 符号链后，make defconfig 才认得这些符号，
#    否则会被静默丢弃。
echo "=== 更新并安装 feeds ==="
# 避免与上游 video feed 未用包产生递归依赖告警，移除未使用的 video feed
sed -i '/^src-git video /d' feeds.conf.default
./scripts/feeds update -a
./scripts/feeds install -a

# 3) 套用我们的 config + patch（内含 make defconfig 叠加 seed + 生成 manifest）
UPSTREAM="$WORK" bash "$REPO/scripts/prepare-source.sh"

# 4) make world (V=s to local log; print tail on failure to identify package)
make -j"$(nproc)" V=s world > "$WORK/build-world.log" 2>&1 || {
    echo "=== make world 失败关键错误 ==="
    grep -n -E 'make\[[0-9]+\]: \*\*\*|Error [0-9]+|error:|No rule to make target|undefined reference|cannot find|No such file or directory|Permission denied' "$WORK/build-world.log" | tail -n 60
    echo "=== 首个致命错误的上下文 ==="
    LINE=$(grep -n -m1 -E 'make\[[0-9]+\]: \*\*\*' "$WORK/build-world.log" | cut -d: -f1)
    if [ -n "$LINE" ]; then
        START=$((LINE - 60)); [ "$START" -lt 1 ] && START=1
        sed -n "${START},$((LINE + 10))p" "$WORK/build-world.log"
    fi
    echo "=== 日志尾部 250 行 ==="
    tail -n 250 "$WORK/build-world.log"
    cp -f "$WORK/build-world.log" "$OUT/build-world-failed.log"
    exit 1
}

# 5) 清包：移除上游 6.6 内核编出的 kmod-* / kernel 包及 /lib/modules、/etc/modules.d 条目，
#    剥离剩余包 Depends 里的 kmod-*/kernel 引用（设备由 firmware 注入 6.6.23 闭源 ko）。
R="$WORK/build_dir/target-aarch64_generic_musl/root-armsr"
[ -d "$R" ] || { echo "ERROR: rootfs 未生成: $R"; exit 1; }
echo "=== 清理上游 kmod/kernel 包 ==="
python3 "$REPO/scripts/clean-kmod.py" "$R"

# 6) 导出底座 rootfs（打包成 tar.gz，交接给整合源）
tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
echo "=== 底座产物就绪 ==="
ls -lh "$OUT"
cat "$OUT/BASE-MANIFEST.txt"
