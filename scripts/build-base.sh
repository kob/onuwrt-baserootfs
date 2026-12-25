#!/bin/bash
# build-base.sh — 拉官源 -> feeds -> 套 overlay -> fast-rootfs -> 注入 6.6.23 ko -> 导出 base rootfs + manifest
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

# 4) fast-rootfs：只编 rootfs 所需用户态包，跳过上游内核镜像与 in-tree ko
#    设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，驱动 ko 来自本仓
#    files/lib/modules/6.6.23/；25.12 上游内核为 6.12.122，其 vmlinux、
#    镜像打包与 in-tree ko 全部不会被设备加载，纯属白编。
#    - prepare: 构建 host tools + 交叉工具链（含 kernel-headers）
#    - 给 $(LINUX_DIR)/.config 提供空配置：include/kernel.mk 检测到 KCONFIG 符号
#      全未启用后，自动将每个 kmod 编译为“空 ipk 包”（含正确版本/依赖元数据，
#      但不含 .ko），这样 opkg install 的依赖闭合完整，且完全不编译上游内核。
#    - package/compile + package/install: 编出全部包并装进 root-armsr
#      （package/install 内含 prepare_rootfs，产出完整可用 rootfs）
echo "=== fast-rootfs: 跳过上游内核编译与固件镜像打包 ==="
make -j"$(nproc)" prepare
KDIR=$(echo build_dir/target-*/linux-*/linux-* | awk '{print $1}')
[ -n "$KDIR" ] && [ "$KDIR" != "build_dir/target-*/linux-*/linux-*" ] || {
    echo "ERROR: 未找到 LINUX_DIR"; exit 1
}
mkdir -p "$KDIR"
: > "$KDIR/.config"
: > "$KDIR/.vermagic"
: > "$KDIR/modules.builtin"
: > "$KDIR/modules.builtin.modinfo"
echo "=== 空内核配置已就绪: $KDIR（kmod 将生成空 ipk 仅满足依赖） ==="
# 全局接管 KernelPackage 宏：所有 kmod 一律走“空 ipk”分支、不编译 .ko。
# 部分外部模块包（mac80211 / mt76 / fullconenat-nft 等）自带 Build/Compile
# 直接调用 $(KERNEL_MAKE) 或 allnoconfig，绕过 kernel.mk 的 KCONFIG 判定；
# 逐个改包 Makefile 会一直打地鼠，直接在 KernelPackage 宏里统一覆盖：
#   - KCONFIG 设为不带 =y/=n/=m 的符号：kernel.mk:245 的 filter-out 非空，
#     但该符号在空内核配置中取值为空，于是判定为不可用 → 走空包分支；
#   - FILES 清空、Build/Compile 置为 true，阻止任何自定义内核编译与 .ko 检查。
python3 - <<'PY'
p = 'include/kernel.mk'
s = open(p).read()
anchor = '  $(eval $(call KernelPackage/$(1)/$(BOARD)/$(SUBTARGET)))\n'
assert anchor in s
s = s.replace(anchor, anchor
    + '  $(eval KCONFIG := CONFIG_XG040_FAST_ROOTFS_NONE)\n'
    + '  $(eval FILES :=)\n'
    + '  $(eval override Build/Compile := true)\n', 1)
open(p, 'w').write(s)
# 外部无线驱动（mt76 / ath10k-ct / rtl88* 等）用 STAMP_CONFIGURED_DEPENDS
# 依赖 mac80211-backport/backport/autoconf.h；fast-rootfs 不编译 mac80211，
# 该头文件不存在，会导致 `No rule to make target ... autoconf.h`。
# 所有 kmod 已走空 ipk 分支，直接删掉该依赖（注意：不能只在规则前清空变量，
# 因为 $(STAMP_CONFIGURED_DEPENDS) 在 $(call BuildPackage,...) 展开阶段
# 就被求值成字面路径了，必须从规则行本身移除）。
p = 'include/package.mk'
s = open(p).read()
anchor = '  $(STAMP_CONFIGURED): $(STAMP_PREPARED) $(STAMP_CONFIGURED_DEPENDS)\n'
assert anchor in s
s = s.replace(anchor, '  $(STAMP_CONFIGURED): $(STAMP_PREPARED)\n', 1)
open(p, 'w').write(s)
PY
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
