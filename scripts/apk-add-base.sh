#!/bin/bash
# apk-add-base.sh — 复用已发布底座，安装上传的 .apk 包，产出新底座
# APK 来源：APK_SOURCE=repo_dir 取 extra-apks/*.apk；APK_SOURCE=release 取 APK_RELEASE_TAG 的 .apk assets
set -eu
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/base-common.sh"
APK_DIR="$REPO/.apk-input"
rm -rf "$APK_DIR" && mkdir -p "$APK_DIR"
case "${APK_SOURCE:-repo_dir}" in
  repo_dir)
    cp -f "$REPO"/extra-apks/*.apk "$APK_DIR/"
    ;;
  release)
    [ -n "${APK_RELEASE_TAG:-}" ] || { echo "ERROR: APK_SOURCE=release 需要 APK_RELEASE_TAG"; exit 1; }
    gh api "repos/$BASE_REPO/releases/tags/$APK_RELEASE_TAG" \
      --jq '.assets[] | select(.name | endswith(".apk")) | [.name, .id] | @tsv' \
    | while IFS=$'\t' read -r name id; do
        gh api "repos/$BASE_REPO/releases/assets/$id" -H 'Accept: application/octet-stream' > "$APK_DIR/$name"
      done
    ;;
  *) echo "ERROR: 未知 APK_SOURCE=${APK_SOURCE}"; exit 1 ;;
esac
[ -n "$(ls -A "$APK_DIR"/*.apk 2>/dev/null)" ] || { echo "ERROR: 没有找到任何 .apk 包"; exit 1; }
R="$WORK/apk-add-rootfs"
fetch_base_rootfs "${FROM_TAG:-latest}" "$R"
required_apps=(ddns-scripts ddns-scripts-aliyun openssl-util luci-app-ddns luci-i18n-ddns-zh-cn dns2socks ipt2socks microsocks ruby libruby3.4 nping libpcap1 idn2 libidn2 luci-app-filemanager luci-i18n-filemanager-zh-cn usbutils dosfstools wpad-basic-openssl hostapd-common iwinfo libiwinfo-lua)
bash "$REPO/scripts/apply-apks.sh" "$R" "$APK_DIR"
finish_rootfs "$R" "$BASE_VERSION"
