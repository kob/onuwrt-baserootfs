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

# 4) fast-rootfs：只编 rootfs 所需用户态包，跳过上游内核镜像与 in-tree ko
#    设备启动的是 mainimg FIT 里的厂商闭源 6.6.23 内核，驱动 ko 来自本仓
#    files/lib/modules/6.6.23/；25.12 上游内核为 6.12.122，其 vmlinux、
#    镜像打包与 in-tree ko 全部不会被设备加载，纯属白编。
#    - prepare: 构建 host tools + 交叉工具链（含 kernel-headers）
#    - target/compile: 仅跑 Kernel/Configure 生成 .config/.vermagic，供
#      package/kernel/linux 虚拟包解析版本；Kernel/CompileModules/Default
#      用命令行变量替换为空操作 + 生成 modules.builtin* 空桩
#    - package/compile + package/install: 编出全部用户态包并装进 root-armsr
#      （package/install 内含 prepare_rootfs，产出完整可用 rootfs）
echo "=== fast-rootfs: 跳过上游内核编译与固件镜像打包 ==="
make -j"$(nproc)" \
  'Kernel/CompileModules/Default=@mkdir -p $(LINUX_DIR); : > $(LINUX_DIR)/modules.builtin; : > $(LINUX_DIR)/modules.builtin.modinfo' \
  prepare target/compile package/compile
make -j"$(nproc)" package/install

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
