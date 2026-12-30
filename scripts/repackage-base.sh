#!/bin/bash
# repackage-base.sh — 复用已发布底座，仅重跑 clean-kmod / 核验 / 打包
set -eu
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/base-common.sh"
R="$WORK/repackage-rootfs"
fetch_base_rootfs "${FROM_TAG:-latest}" "$R"
finish_rootfs "$R" "$BASE_VERSION"
