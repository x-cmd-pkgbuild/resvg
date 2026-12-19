#!/bin/sh
# 编 resvg 的**能力侧**（core）—— 一份 cdylib，导出 xpkg 的 vtable。
#
# **在 ruzi 镜像里编**（Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0）——
# 一台 Linux 编出所有平台，不用 mac runner。
#
# 用法：
#   scripts: build.sh <rust 三元组>          # 在容器里编
#   本地：     build.sh native                # 当前机器的平台
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
TARGET="${1:-native}"
IMAGE="${RUZI_IMAGE:-ghcr.io/sumimi-dev/ruzi}"
PROJECT="${RUZI_PROJECT:-$HERE}"

if [ "$TARGET" = native ]; then
    cd "$HERE/core"
    cargo build --release
    echo "built: $HERE/core/target/release/libresvg_core.$(uname -s | tr 'A-Z' 'a-z')"
    exit 0
fi

docker run --rm \
    -v "${PROJECT}:/src" -w /src \
    -v resvg-cargo:/cargo -e CARGO_HOME=/cargo \
    "$IMAGE" \
    sh -c "cd /src/core && cargo zigbuild --release --target '$TARGET'"
echo "built: core/target/$TARGET/release/libresvg_core.so"
