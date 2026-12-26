#!/bin/bash
# prepare-source.sh — 在 ImmortalWrt 官源树上应用编译期补丁、套用 seed config 并生成 manifest
# 设备级 XG040 补丁（inittab/platform.sh/gpio-switches/firstboot/mount-root 等）
# 已移至整合仓 onuwrt-firmware/patches/base-rootfs/，在底座 rootfs 解包后修整。
# 本仓只保留编译期补丁：patches/tree/*.patch（官源树文件）与
# patches/packages/<pkg>/*.patch（包内源码补丁）。
# 用法：
#   UPSTREAM=/path/to/immortalwrt bash scripts/prepare-source.sh [--check]
#   --check 只做 patch --dry-run 预检，不改任何文件
set -e
REPO=$(cd "$(dirname "$0")/.." && pwd)
UP=${UPSTREAM:-}
[ -n "$UP" ] || { echo "ERROR: 请设置 UPSTREAM=<官源目录>"; exit 1; }
[ -d "$UP/package/base-files" ] || { echo "ERROR: 不是 ImmortalWrt 源码树: $UP"; exit 1; }
CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

echo "=== 底座源码准备: $REPO -> $UP ==="
echo "官源 commit: $(git -C "$UP" rev-parse --short HEAD 2>/dev/null || echo unknown)"

# 1) patch 校验/应用（顺序：patches/tree，patch 头统一 a/... -p1）
ok=0; fail=0
for p in "$REPO"/patches/tree/*.patch; do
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
        echo "  WOULD_INSTALL package/$pkgdir/patches/$base"
    else
        mkdir -p "$dest"
        cmp -s "$p" "$dest/$base" || cp "$p" "$dest/$base"
        echo "  INSTALLED package/$pkgdir/patches/$base"
    fi
    pkg_ok=$((pkg_ok+1))
done < <(find "$REPO/patches/packages" -mindepth 2 -name '*.patch' ! -path "$REPO/patches/packages/base-files/*" | sort)
echo "package-patches: $pkg_ok"

[ "$CHECK" -eq 1 ] && exit 0

# 1c) feed 包 Makefile 中的 kmod 依赖剥离（feeds install 之后、defconfig 之前执行）
#     24.10 的 zerotier 仍写 DEPENDS:=...+kmod-tun...（25.12 上游已去掉），
#     设备由厂商闭源 6.6.23 提供 tun（vendorroot/平台模块），不在底座里编 kmod。
python3 - "$UP" <<'PYEOF'
import os, re, sys
up = sys.argv[1]
targets = ["feeds/packages/net/zerotier/Makefile"]
for rel in targets:
    p = os.path.join(up, rel)
    if not os.path.isfile(p):
        print("  feed-dep: skip (not present):", rel)
        continue
    lines = open(p, encoding="utf-8").read().splitlines(True)
    out = []
    changed = 0
    for ln in lines:
        if ln.lstrip().startswith("DEPENDS") and "+kmod-" in ln:
            nl = re.sub(r"\s*\+kmod-[A-Za-z0-9_.-]+", "", ln)
            out.append(nl)
            changed += 1
        else:
            out.append(ln)
    if changed:
        open(p, "w", encoding="utf-8").write("".join(out))
        print("  feed-dep: stripped %d kmod dep line(s) from %s" % (changed, rel))
    else:
        print("  feed-dep: clean (no kmod dep):", rel)
PYEOF


# 2) seed config：直接作为 .config 起步并 defconfig（seed 自带 target 选择）
SEED=$(grep '^SEED_CONFIG=' "$REPO/upstream.lock" | cut -d= -f2)
[ -f "$REPO/$SEED" ] || { echo "ERROR: seed 缺失: $REPO/$SEED"; exit 1; }
cd "$UP"
# 必须从 seed 单独起步：若先 `make defconfig` 生成默认 target（mediatek/filogic）
# 的 .config 再追加 seed，默认 target 的包（wpad/mt76/u-boot-mt7981 等）会残留进
# armsr 配置，defconfig 后也不会被清掉。
if [ -f .config ]; then cp -f .config .config.bak; fi
cp -f "$REPO/$SEED" .config
make defconfig >/dev/null
echo "seed config 已作为 .config 起步并 defconfig: $SEED"

# 2b) 清包：25.12 上游 kmod-*（6.12.122 ABI）与 kernel 包由 build-base.sh 第 5 步
#     scripts/clean-kmod.py 从 rootfs 中移除（含 /lib/modules、/etc/modules.d 条目，
#     并剥离剩余包 Depends 里的 kmod-*/kernel 引用）。依赖链在源头由
#     patches/tree/100-drop-kmod-deps.patch 等补丁断开，defconfig 不会再选回这些 kmod。

# 3) 生成底座 manifest（交接给整合源）
mkdir -p "$REPO/artifacts"
{
    echo "BASE_VERSION=$(grep '^BASE_VERSION=' "$REPO/upstream.lock" | cut -d= -f2)"
    echo "UPSTREAM_COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "PATCH_COUNT=$ok"
    echo "PACKAGE_PATCH_COUNT=$pkg_ok"
    echo "SEED_CONFIG=$SEED"
    echo "CONFIG_SHA256=$(sha256sum .config | cut -d' ' -f1)"
    for p in "$REPO"/patches/tree/*.patch; do
        echo "PATCH_SHA256 ${p#"$REPO"/patches/} $(sha256sum "$p" | cut -d' ' -f1)"
    done
    while IFS= read -r p; do
        [ -f "$p" ] || continue
        echo "PACKAGE_PATCH_SHA256 ${p#"$REPO"/patches/packages/} $(sha256sum "$p" | cut -d' ' -f1)"
    done < <(find "$REPO/patches/packages" -mindepth 2 -name '*.patch' ! -path "$REPO/patches/packages/base-files/*" | sort)
} > "$REPO/artifacts/BASE-MANIFEST.txt"
echo "manifest: $REPO/artifacts/BASE-MANIFEST.txt"
