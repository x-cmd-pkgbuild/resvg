#!/bin/sh
# 按矩阵编 resvg 的全套产物，并按**角色**落盘。
#
# 产物布局（2026-12-21 定案：各宿主独立目录、独立处理）：
#   bin/            上游 CLI（可执行文件）
#   lib/            实现层：我们的能力实现（core）+ 上游那份库（社区的代码）
#   include/        头文件：上游的 C API（零改动）+ 我们的 xpkg ABI
#   lib.<宿主>/     每宿主一份入口（文件名按该宿主的规矩，见 build.sh 的表）
#
# 矩阵：macos arm64/x64 · linux arm64/x64 · windows x64
# —— 全在 ruzi 容器里编，一台 Linux 搞定，不用 mac runner。
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$HERE"

# rust 三元组 | zig 目标 | 目录名（= x-cmd 的 tree 名）| os | arch | build
TARGETS="
aarch64-apple-darwin|aarch64-macos|darwin.arm64.zig|darwin|arm64|zig
x86_64-apple-darwin|x86_64-macos|darwin.x64.zig|darwin|x64|zig
aarch64-unknown-linux-gnu|aarch64-linux-gnu|linux.arm64.zig|linux|arm64|zig
x86_64-unknown-linux-gnu|x86_64-linux-gnu|linux.x64.zig|linux|x64|zig
x86_64-pc-windows-gnu|x86_64-windows-gnu|win.x64.zig|win|x64|zig
"

# —— 胶水：**宿主入口是模板**，按能力描述生成（换能力时宿主那层不用改）——
python3 tools/gen_glue.py capability.json glue

# 能力名、core 的名字、包版本（都从 capability.json 读，别在脚本里写死）
CAPNAME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' capability.json)
CORENAME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["core"]["name"])' capability.json)

echo "$TARGETS" | while IFS='|' read -r RT ZT NAME OS ARCH BUILD; do
    [ -n "$RT" ] || continue
    echo "==> $NAME ($RT)"

    # core 与上游那份库的文件名（cargo 的规矩：unix 带 lib 前缀，Windows 不带）
    case "$ZT" in
        *darwin*|*macos*) CORE="lib$CORENAME.dylib"; CEXT=".dylib"; UPLIB="libresvg.dylib"; CLI="resvg"; USVG="usvg" ;;
        *windows*)       CORE="$CORENAME.dll";      CEXT=".dll";  UPLIB="resvg.dll";    CLI="resvg.exe"; USVG="usvg.exe" ;;
        *)               CORE="lib$CORENAME.so";    CEXT=".so";   UPLIB="libresvg.so";  CLI="resvg"; USVG="usvg" ;;
    esac

    sh "$HERE/build.sh" "$RT" "$ZT" resvg >/dev/null 2>&1 || {
        echo "   ✗ 编不过"; exit 1; }

    D="$HERE/dist/$NAME"
    rm -rf "$D"
    mkdir -p "$D/bin" "$D/lib" "$D/include"

    # 上游 CLI（bin/）
    cp "$HERE/sourcecode/target/$RT/release/$CLI" "$D/bin/" 2>/dev/null || true
    cp "$HERE/sourcecode/target/$RT/release/$USVG" "$D/bin/" 2>/dev/null || true

    # 实现层：上游那份库（社区的）+ 我们的能力实现（core）
    cp "$HERE/sourcecode/target/$RT/release/$UPLIB" "$D/lib/" 2>/dev/null || true
    cp "$HERE/out/core$CEXT" "$D/lib/$CORE" 2>/dev/null || true

    # 头文件：上游的 C API（零改动）+ 我们的 xpkg ABI
    cp "$HERE/sourcecode/crates/c-api/resvg.h" "$D/include/resvg.h"
    cp "$HERE/shim/xpkg_core.h" "$D/include/xpkg.h"

    # 每宿主一份入口（各自目录；文件名由 build.sh 按宿主与平台定）
    for h in shell sqlite duckdb python node lua; do
        [ -d "$HERE/out/lib.$h" ] || continue
        mkdir -p "$D/lib.$h"
        for f in "$HERE/out/lib.$h"/*; do
            # Windows 会顺带产出 .pdb（调试符号）与 .lib（导入库）—— 不进包
            case "$f" in *.pdb|*.lib|*.exp) continue ;; esac
            [ -f "$f" ] && cp "$f" "$D/lib.$h/"
        done
    done

    # 包里的说明（跟产物一起发）
    cp "$HERE/README.md" "$D/README.md"

    # 打包：每个平台一个 tar.xz（名字 = tree 名，x-cmd 的约定）
    ( cd "$HERE/dist" && tar cJf "$NAME.tar.xz" "$NAME" )

    echo "--- $NAME"
    find "$D" -type f | sed "s|$D/||" | sort
done

# —— 清单（照 x-cmd pkg 那套格式 + xpkg 的字段）——
python3 tools/gen_manifest.py \
    --spec capability.json --dist-root "$HERE/dist" \
    --platform darwin.arm64.zig:darwin:arm64:zig \
    --platform darwin.x64.zig:darwin:x64:zig \
    --platform linux.arm64.zig:linux:arm64:zig \
    --platform linux.x64.zig:linux:x64:zig \
    --platform win.x64.zig:win:x64:zig \
    --out-meta "$HERE/meta.tt.json" \
    --out-version "$HERE/version.tt.json"
