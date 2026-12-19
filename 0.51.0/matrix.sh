#!/bin/sh
# 按矩阵编 resvg 的全套产物（core + 多宿主 shim + lua 桥 + CLI）。
#
# 矩阵（约六个平台）：macos arm64/x64 · linux arm64/x64 · windows x64
# —— 全在 ruzi 容器里编，一台 Linux 搞定，不用 mac runner。
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$HERE"

# rust 三元组 | zig 目标 | 目录名
TARGETS="
aarch64-apple-darwin|aarch64-macos|macos-arm64
x86_64-apple-darwin|x86_64-macos|macos-x64
aarch64-unknown-linux-gnu|aarch64-linux-gnu|linux-arm64
x86_64-unknown-linux-gnu|x86_64-linux-gnu|linux-x64
x86_64-pc-windows-gnu|x86_64-windows-gnu|windows-x64
"

echo "$TARGETS" | while IFS='|' read -r RT ZT NAME; do
    [ -n "$RT" ] || continue
    echo "==> $NAME ($RT)"
    XPKG_OUT="$HERE/out/$NAME" sh "$HERE/build.sh" "$RT" "$ZT" resvg >/dev/null 2>&1 || {
        echo "   ✗ 编不过"; exit 1; }
    mkdir -p "$HERE/dist/$NAME"
    # shim 与 lua 桥（容器写在 out/ 下 —— 逐个平台收）
    cp "$HERE/out/resvg.so" "$HERE/dist/$NAME/" 2>/dev/null || true
    cp -R "$HERE/out/lua5.4" "$HERE/dist/$NAME/" 2>/dev/null || true
    cp "$HERE/core/target/$RT/release/libresvg_core.so" "$HERE/dist/$NAME/" 2>/dev/null ||
        cp "$HERE/core/target/$RT/release/libresvg_core.dylib" "$HERE/dist/$NAME/" 2>/dev/null ||
        cp "$HERE/core/target/$RT/release/resvg_core.dll" "$HERE/dist/$NAME/" 2>/dev/null || true
    cp "$HERE/sourcecode/target/$RT/release/resvg" "$HERE/dist/$NAME/" 2>/dev/null ||
        cp "$HERE/sourcecode/target/$RT/release/resvg.exe" "$HERE/dist/$NAME/" 2>/dev/null || true
    ls -la "$HERE/dist/$NAME"
done
