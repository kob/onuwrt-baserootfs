#!/bin/bash
# apply-overlay.sh — 在 ImmortalWrt 官源树上套用我们的 config + patch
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
[ "$CHECK" -eq 1 ] && exit 0

# 2) seed config 叠加（我们的自定义配置，不覆盖官源默认，只追加）
SEED=$(grep '^SEED_CONFIG=' "$REPO/upstream.lock" | cut -d= -f2)
[ -f "$REPO/$SEED" ] || { echo "ERROR: seed 缺失: $REPO/$SEED"; exit 1; }
cd "$UP"
if [ ! -f .config ]; then
    make defconfig >/dev/null
fi
cat "$REPO/$SEED" >> .config
make defconfig >/dev/null
echo "seed config 已叠加: $SEED"

# 3) 生成底座 manifest（交接给整合源）
mkdir -p "$REPO/artifacts"
{
    echo "BASE_VERSION=$(grep '^BASE_VERSION=' "$REPO/upstream.lock" | cut -d= -f2)"
    echo "UPSTREAM_COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "PATCH_COUNT=$ok"
    echo "SEED_CONFIG=$SEED"
    echo "CONFIG_SHA256=$(sha256sum .config | cut -d' ' -f1)"
    for p in "$REPO"/patches/target/*.patch "$REPO"/patches/packages/base-files/*.patch; do
        echo "PATCH_SHA256 ${p#"$REPO"/patches/} $(sha256sum "$p" | cut -d' ' -f1)"
    done
} > "$REPO/artifacts/BASE-MANIFEST.txt"
echo "manifest: $REPO/artifacts/BASE-MANIFEST.txt"
