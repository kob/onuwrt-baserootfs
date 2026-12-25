#!/bin/bash
# apply-overlay.sh — 在 ImmortalWrt 官源树上套用「编译所需」的 config + patch
# 设备级 XG040 补丁（inittab/platform.sh/gpio-switches/firstboot/mount-root 等）
# 已移至整合仓 onuwrt-firmware/patches/base-rootfs/，在底座 rootfs 解包后修整。
# 用法：
#   UPSTREAM=/path/to/immortalwrt bash scripts/apply-overlay.sh [--check]
#   --check 只做 patch --dry-run 预检，不改任何文件
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
UP=${UPSTREAM:-}
[ -n "$UP" ] || { echo "ERROR: 请设置 UPSTREAM=<官源目录>"; exit 1; }
[ -d "$UP/package/base-files" ] || { echo "ERROR: 不是 ImmortalWrt 源码树: $UP"; exit 1; }
CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

echo "=== 底座 overlay: $REPO -> $UP ==="
echo "官源 commit: $(git -C "$UP" rev-parse --short HEAD 2>/dev/null || echo unknown)"

# 1) patch 校验/应用（顺序：target -> packages/base-files，patch 头统一 a/... -p1）
ok=0; fail=0
for p in "$REPO"/patches/target/*.patch "$REPO"/patches/packages/base-files/*.patch; do
    [ -f "$p" ] || continue
    rel=${p#"$REPO"/patches/}
    args="-p1 --batch --forward"
    [ "$CHECK" -eq 1 ] && args="$args --dry-run"
    out=$(cd "$UP" && patch $args < "$p" 2>&1) && st=0 || st=$?
    if [ "$st" -eq 0 ]; then
        echo "  $([ "$CHECK" -eq 1 ] && echo OK || echo APPLIED) $rel"
        ok=$((ok+1))
    elif echo "$out" | grep -q 'Reversed (or previously applied) patch detected' && ! echo "$out" | grep -q 'FAILED'; then
        echo "  ALREADY_APPLIED $rel"
        ok=$((ok+1))
    elif (cd "$UP" && patch -p1 --batch --reverse --dry-run < "$p" >/dev/null 2>&1); then
        echo "  ALREADY_APPLIED $rel"
        ok=$((ok+1))
    else
        echo "  FAIL $rel"
        fail=$((fail+1))
    fi
done
echo "patch: ok=$ok fail=$fail"
[ "$fail" -eq 0 ] || { echo "ERROR: 有 patch 无法应用，先对齐官源 commit"; exit 1; }
# patch 新建的脚本默认 0644，显式补执行位（80_mount_root 也会用 /bin/sh 调用）
chmod 755 "$UP/package/base-files/files/sbin/firstboot" "$UP/package/base-files/files/sbin/xg040-mount-root" 2>/dev/null || true

# 1b) 包内源码补丁（patches/packages/<core-package-path>/*.patch -> $UP/package/<path>/patches/）
#     由 OpenWrt 构建系统在该包编译时自动应用（针对 PKG_SOURCE 下载的源码树，-p1）
pkg_ok=0
while IFS= read -r p; do
    [ -f "$p" ] || continue
    rel=${p#"$REPO"/patches/packages/}
    pkgdir=$(dirname "$rel")
    base=$(basename "$p")
    dest="$UP/package/$pkgdir/patches"
    if [ "$CHECK" -eq 1 ]; then
        [ -f "$dest/$base" ] && cmp -s "$p" "$dest/$base" && st=0 || st=1
        echo "  $([ "$st" -eq 0 ] && echo OK || echo MISSING) package/$pkgdir/patches/$base"
    else
        mkdir -p "$dest"
        cmp -s "$p" "$dest/$base" || cp "$p" "$dest/$base"
        echo "  INSTALLED package/$pkgdir/patches/$base"
    fi
    pkg_ok=$((pkg_ok+1))
done < <(find "$REPO/patches/packages" -mindepth 2 -name '*.patch' ! -path "$REPO/patches/packages/base-files/*" | sort)
echo "package-patches: $pkg_ok"

[ "$CHECK" -eq 1 ] && exit 0

# 2) seed config 叠加（我们的自定义配置，不覆盖官源默认，只追加）
SEED=$(grep '^SEED_CONFIG=' "$REPO/upstream.lock" | cut -d= -f2)
[ -f "$REPO/$SEED" ] || { echo "ERROR: seed 缺失: $REPO/$SEED"; exit 1; }
cd "$UP"
# 必须从 seed 单独起步：seed 自带 target 选择。若先 `make defconfig` 生成默认
# target（mediatek/filogic）的 .config 再追加 seed，默认 target 的包（wpad/mt76/
# u-boot-mt7981 等）会残留进 armsr 配置，defconfig 后也不会被清掉。
if [ -f .config ]; then cp -f .config .config.bak; fi
cp -f "$REPO/$SEED" .config
make defconfig >/dev/null
echo "seed config 已作为 .config 起步并 defconfig: $SEED"

# 2b) 保留 defconfig 完整的 kmod 依赖闭合：用户态包（firewall4/ppp/zerotier 等）
#     会在 Kconfig 里 select PACKAGE_kmod-*，若事后单方面关掉 kmod，
#     package/install 的 opkg 会因依赖缺失而失败。
#     fast-rootfs 通过给 $(LINUX_DIR)/.config 提供空配置文件，让 include/kernel.mk
#     自动把每个 kmod 编译成空 ipk 包（只满足依赖、不含 .ko），无需编译上游内核。

# 3) 生成底座 manifest（交接给整合源）
mkdir -p "$REPO/artifacts"
{
    echo "BASE_VERSION=$(grep '^BASE_VERSION=' "$REPO/upstream.lock" | cut -d= -f2)"
    echo "UPSTREAM_COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "PATCH_COUNT=$ok"
    echo "PACKAGE_PATCH_COUNT=$pkg_ok"
    echo "SEED_CONFIG=$SEED"
    echo "CONFIG_SHA256=$(sha256sum .config | cut -d' ' -f1)"
    for p in "$REPO"/patches/target/*.patch "$REPO"/patches/packages/base-files/*.patch; do
        echo "PATCH_SHA256 ${p#"$REPO"/patches/} $(sha256sum "$p" | cut -d' ' -f1)"
    done
    while IFS= read -r p; do
        [ -f "$p" ] || continue
        echo "PACKAGE_PATCH_SHA256 ${p#"$REPO"/patches/packages/} $(sha256sum "$p" | cut -d' ' -f1)"
    done < <(find "$REPO/patches/packages" -mindepth 2 -name '*.patch' ! -path "$REPO/patches/packages/base-files/*" | sort)
} > "$REPO/artifacts/BASE-MANIFEST.txt"
echo "manifest: $REPO/artifacts/BASE-MANIFEST.txt"
