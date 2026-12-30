#!/bin/bash
# build-base.sh — 拉官源 -> feeds -> 应用补丁与 seed config -> 编译内核+已选包 -> 清 6.12 kmod -> 导出纯净 base rootfs + manifest
# 本地和 GitHub Actions 共用同一脚本
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-$REPO/.work/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"

required_apps=(ddns-scripts ddns-scripts-aliyun openssl-util luci-app-ddns luci-i18n-ddns-zh-cn dns2socks ipt2socks microsocks ruby libruby3.4 nping libpcap1 idn2 libidn2 luci-app-filemanager luci-i18n-filemanager-zh-cn usbutils dosfstools wpad-basic-openssl hostapd-common iwinfo libiwinfo-lua)

verify_rootfs() {
    local R="$1"
    if grep -q '^P:kmod-' "$R/lib/apk/db/installed"; then
        echo "ERROR: base apk db still contains upstream kmod packages"
        grep '^P:kmod-' "$R/lib/apk/db/installed" | head
        return 1
    fi
    local pkg
    for pkg in "${required_apps[@]}"; do
        grep -Fxq "P:$pkg" "$R/lib/apk/db/installed" || { echo "Missing installed package: $pkg"; return 1; }
    done
    printf "Verified installed: %s\n" "${required_apps[@]}" >> "$OUT/BASE-MANIFEST.txt"
}

# 快路径：仅重做清理/核验/打包（clean-kmod 修复、门禁或版本 bump），复用上一次发布的
# base rootfs，跳过 clone/feeds/make world：约 10 分钟 -> 1 分钟以内。
if [ -n "${REPACKAGE_FROM:-}" ]; then
    GH_REPO=${BASE_REPO:-kob/onuwrt-baserootfs}
    GH_REPO=${GH_REPO#https://github.com/}
    FROM="$REPACKAGE_FROM"
    if [ "$FROM" = "latest" ]; then
        FROM=$(gh api "repos/$GH_REPO/releases?per_page=100" \
            --jq '[.[] | select(.tag_name | startswith("base-"))] | sort_by(.created_at) | last.tag_name')
    fi
    [ -n "$FROM" ] || { echo "ERROR: 无法确定 REPACKAGE_FROM 底座版本"; exit 1; }
    echo "=== 快路径：复用 $GH_REPO @ $FROM，仅重做清理与打包 ==="
    DL="$REPO/out/downloads"
    mkdir -p "$DL"
    ASSET="base-rootfs-$FROM.tar.gz"
    ASSET_ID=$(gh api "repos/$GH_REPO/releases/tags/$FROM" \
        | jq -r --arg n "$ASSET" '.assets[] | select(.name==$n) | .id')
    [ -n "$ASSET_ID" ] || { echo "ERROR: 找不到 $ASSET"; exit 1; }
    gh api "repos/$GH_REPO/releases/assets/$ASSET_ID" -H 'Accept: application/octet-stream' > "$DL/$ASSET"
    R="$WORK/repackage-rootfs"
    rm -rf "$R" && mkdir -p "$R"
    tar --same-permissions -xzf "$DL/$ASSET" -C "$R"
    python3 "$REPO/scripts/clean-kmod.py" "$R"
    verify_rootfs "$R"
    tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
    echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
    echo "=== 快路径底座产物就绪 ==="
    ls -lh "$OUT"
    cat "$OUT/BASE-MANIFEST.txt"
    exit 0
fi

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

# 2) feeds 必须在 prepare-source（把 seed 作为 .config 起步并 defconfig）之前：
#    seed 里的 luci-theme-argon / zerotier / luci-app-zerotier 等属于 feeds 包，
#    只有 feeds install -a 建好 package/feeds/* 符号链后，make defconfig 才认得这些符号，
#    否则会被静默丢弃。
echo "=== 更新并安装 feeds ==="
./scripts/feeds update -a
./scripts/feeds install -a

# 3) 应用补丁 + 套用 seed config（内含 make defconfig + 生成 manifest）
UPSTREAM="$WORK" bash "$REPO/scripts/prepare-source.sh"
for pkg in "${required_apps[@]}"; do
    grep -Fxq "CONFIG_PACKAGE_$pkg=y" "$WORK/.config" || { echo "Missing config: $pkg"; exit 1; }
done

# 4) 正常编译：内核 + 已选包
#    设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，25.12 的 6.12.122 内核
#    仍按正常流程编译；kmod 依赖链已由 patches/tree/100/101 在源头断开，defconfig
#    不再选入 kmod 包。本仓库只产出纯净 base rootfs，6.6.23 ko 与 vendorroot 由
#    onuwrt-firmware 注入。
echo "=== 编译内核 + 已选包 ==="
make -j"$(nproc)" prepare
make -j"$(nproc)" package/compile || make -j1 V=s package/compile
make -j1 V=s package/install

# 5) 清包：移除 25.12 上游 kernel 包（硬编码 DEFAULT:=y，源头补丁管不到）及任何残留
#    kmod-* 包（apk 元数据 / /lib/modules / /etc/modules.d 条目），并剥离剩余包依赖里
#    的 kmod-*/kernel 引用（设备内核是厂商闭源 6.6.23）。
R="$WORK/build_dir/target-aarch64_generic_musl/root-armsr"
[ -d "$R" ] || { echo "ERROR: rootfs 未生成: $R"; exit 1; }
echo "=== 清理 6.12 kmod/kernel 包 ==="
python3 "$REPO/scripts/clean-kmod.py" "$R"
verify_rootfs "$R"

# 6) 导出底座 rootfs（打包成 tar.gz，交接给整合源）

tar -czf "$OUT/base-rootfs-$BASE_VERSION.tar.gz" -C "$R" .
echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$BASE_VERSION.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
echo "=== 底座产物就绪 ==="
ls -lh "$OUT"
cat "$OUT/BASE-MANIFEST.txt"
