#!/bin/bash
# base-common.sh — 底座工作流共用的核验与发布前处理
set -e
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$REPO/upstream.lock"
WORK=${WORK:-$REPO/.work/immortalwrt-base}
OUT="$REPO/artifacts"
mkdir -p "$OUT"
: > "$OUT/BASE-MANIFEST.txt"
BASE_REPO=${BASE_REPO:-kob/onuwrt-baserootfs}
BASE_REPO=${BASE_REPO#https://github.com/}

required_apps=(ddns-scripts ddns-scripts-aliyun openssl-util luci-app-ddns luci-i18n-ddns-zh-cn dns2socks ipt2socks microsocks ruby libruby3.4 nping libpcap1 idn2 libidn2 luci-app-filemanager luci-i18n-filemanager-zh-cn usbutils dosfstools wpad-basic-openssl hostapd-common iwinfo libiwinfo-lua)

verify_rootfs() {
    local R="$1" pkg
    if grep -q '^P:kmod-' "$R/lib/apk/db/installed"; then
        echo "ERROR: base apk db still contains upstream kmod packages"
        grep '^P:kmod-' "$R/lib/apk/db/installed" | head
        return 1
    fi
    for pkg in "${required_apps[@]}"; do
        grep -Fxq "P:$pkg" "$R/lib/apk/db/installed" || { echo "Missing installed package: $pkg"; return 1; }
    done
    printf "Verified installed: %s\n" "${required_apps[@]}" >> "$OUT/BASE-MANIFEST.txt"
}

latest_base_tag() {
    gh api "repos/$BASE_REPO/releases?per_page=100" \
        --jq '[.[] | select(.tag_name | startswith("base-"))] | sort_by(.created_at) | last.tag_name'
}

# fetch_base_rootfs <from_tag|latest> <rootfs_dir>
fetch_base_rootfs() {
    local FROM="$1" R="$2" DL="$REPO/out/downloads" ASSET ID
    [ "$FROM" = "latest" ] && FROM=$(latest_base_tag)
    [ -n "$FROM" ] || { echo "ERROR: 无法确定基础底座 tag"; return 1; }
    echo "=== 复用底座 $BASE_REPO @ $FROM ==="
    echo "BASE_FROM=$FROM" >> "$OUT/BASE-MANIFEST.txt"
    mkdir -p "$DL"
    ASSET="base-rootfs-$FROM.tar.gz"
    ID=$(gh api "repos/$BASE_REPO/releases/tags/$FROM" \
        | jq -r --arg n "$ASSET" '.assets[] | select(.name==$n) | .id')
    [ -n "$ID" ] && [ "$ID" != "null" ] || { echo "ERROR: 找不到 $ASSET"; return 1; }
    gh api "repos/$BASE_REPO/releases/assets/$ID" -H 'Accept: application/octet-stream' > "$DL/$ASSET"
    rm -rf "$R" && mkdir -p "$R"
    tar --same-permissions -xzf "$DL/$ASSET" -C "$R"
}

# finish_rootfs <rootfs_dir> <version_tag>
finish_rootfs() {
    local R="$1" V="$2"
    python3 "$REPO/scripts/clean-kmod.py" "$R"
    verify_rootfs "$R"
    tar -czf "$OUT/base-rootfs-$V.tar.gz" -C "$R" .
    echo "BASE_ROOTFS_SHA256=$(sha256sum "$OUT/base-rootfs-$V.tar.gz" | cut -d' ' -f1)" >> "$OUT/BASE-MANIFEST.txt"
    echo "=== 底座产物就绪: base-rootfs-$V.tar.gz ==="
    ls -lh "$OUT"
    cat "$OUT/BASE-MANIFEST.txt"
}
