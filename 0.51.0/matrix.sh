#!/bin/sh
# 按矩阵编 resvg 的全套产物（core + 多宿主 shim + lua 桥 + CLI），并按**角色**落盘。
#
# 产物布局（一个包，两种角色）：
#   bin/    上游 CLI（可执行文件）
#   lib/    能力层：core + 每宿主 shim
#     lib/<cap>.<ext>          多宿主 shim（bash/zsh/python/sqlite/duckdb/node）
#     lib/lib<core>.<ext>      能力本体（core，被 shim dlopen）
#     lib/lua/5.4/<cap>.<ext>  lua 桥（按 ABI 档分目录；luarocks 的 cpath 约定）
#
# 矩阵：macos arm64/x64 · linux arm64/x64 · windows x64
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

# —— 胶水：**宿主入口是模板**，按能力描述生成（换能力时宿主那层不用改）——
python3 tools/gen_glue.py capability.json glue

echo "$TARGETS" | while IFS='|' read -r RT ZT NAME; do
    [ -n "$RT" ] || continue
    echo "==> $NAME ($RT)"

    # 各平台的文件名后缀（shim 一律 .so / .pyd：python 的 import 只认这两个）
    case "$ZT" in
        *darwin*|*macos*) SOEXT=".so";  CORE="libresvg_core.dylib"; UPLIB="libresvg.dylib"; CLI="resvg"; USVG="usvg" ;;
        *windows*)       SOEXT=".pyd"; CORE="resvg_core.dll";    UPLIB="resvg.dll";    CLI="resvg.exe"; USVG="usvg.exe" ;;
        *)               SOEXT=".so";  CORE="libresvg_core.so";  UPLIB="libresvg.so";  CLI="resvg"; USVG="usvg" ;;
    esac

    sh "$HERE/build.sh" "$RT" "$ZT" resvg >/dev/null 2>&1 || {
        echo "   ✗ 编不过"; exit 1; }

    D="$HERE/dist/$NAME"
    rm -rf "$D"
    mkdir -p "$D/bin" "$D/lib"

    # 上游 CLI（bin/）
    cp "$HERE/sourcecode/target/$RT/release/$CLI" "$D/bin/" 2>/dev/null || true
    cp "$HERE/sourcecode/target/$RT/release/$USVG" "$D/bin/" 2>/dev/null || true

    # 能力层：公共的 lib/（上游那份库 + 我们的能力实现）+ 各宿主自己的 lib.<宿主>/
    cp "$HERE/sourcecode/target/$RT/release/$UPLIB" "$D/lib/" 2>/dev/null || true
    cp "$HERE/core/target/$RT/release/$CORE" "$D/lib/" 2>/dev/null || true
    for h in bash zsh sqlite duckdb python node lua; do
        [ -d "$HERE/out/lib.$h" ] || continue
        mkdir -p "$D/lib.$h"
        cp -R "$HERE/out/lib.$h/." "$D/lib.$h/" 2>/dev/null || true
    done

    # 包里的说明（跟产物一起发）+ boot.sh（x-cmd source 它 ⇒ 导出各宿主的搜索路径）
    cp "$HERE/README.md" "$D/README.md"
    cp "$HERE/boot.sh" "$D/boot.sh"

    # 打包：每个平台一个 tar.xz
    ( cd "$HERE/dist" && tar cJf "$NAME.tar.xz" "$NAME" )

    echo "--- $NAME"
    find "$D" -type f | sed "s|$D/||" | sort
done
