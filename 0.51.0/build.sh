#!/bin/sh
# 编 resvg 的**全套产物**（按矩阵）：
#   core/    能力侧：Rust cdylib（导出 xpkg vtable + 描述符）
#   lib/     多宿主 shim（bash / zsh / python / sqlite / duckdb / node）+ lua 桥
#   bin/     上游 CLI（resvg 自己的可执行文件；usvg 也一起编，与上游 release 对齐）
#
# **在 ruzi 镜像里编**（Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0）——
# 一台 Linux 编出所有平台，不用 mac runner。
#
# **宿主入口不再手写**：胶水由 tools/gen_glue.py 按 capability.json 生成
# （宿主那层是模板，换能力时它一个字都不用改）。
#
# 用法：
#   build.sh <rust 三元组> <zig 目标> [名字]
#   例：build.sh aarch64-unknown-linux-gnu aarch64-linux-gnu resvg
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
TARGET="${1:?usage: build.sh <rust triple> <zig target> [name]}"
ZIGTARGET="${2:?usage: build.sh <rust triple> <zig target> [name]}"
NAME="${3:-resvg}"
IMAGE="${RUZI_IMAGE:-ghcr.io/sumimi-dev/ruzi}"
PROJECT="${RUZI_PROJECT:-$HERE}"

# —— 容器内的路径（源码挂在 /src）——
SQLITE_INC="/src/deps/sqlite-amalgamation-3490200"
DUCKDB_INC="/src/deps"
LUA_INC="/usr/include/lua5.4"

# macOS 的 dylib 允许未定义符号（zsh 那两个弱符号）⇒ 要 dynamic_lookup
UNDEF=""
case "$ZIGTARGET" in *darwin*|*macos*) UNDEF="-undefined dynamic_lookup" ;; esac

# Linux 上 dladdr/dlopen 在 libdl 里（glibc 2.34 之前）⇒ 显式链上
DLFLAGS=""
case "$ZIGTARGET" in *linux*) DLFLAGS="-ldl" ;; esac

# 宿主扩展名：linux/macos .so · windows .pyd
# **.so 是故意的**：python 的 import 与 lua 的 require 都只认 .so
# （macOS 上 dlopen 不在乎后缀，但 import 不认 .dylib）。
case "$ZIGTARGET" in
    *windows*) SOEXT=".pyd" ;;
    *)        SOEXT=".so" ;;
esac

# **上游那份库的文件名**（runtime 靠它找；core 自己 dlopen 它）
case "$ZIGTARGET" in
    *darwin*|*macos*) UPSTREAM_LIB="libresvg.dylib" ;;
    *windows*)       UPSTREAM_LIB="resvg.dll" ;;
    *)               UPSTREAM_LIB="libresvg.so" ;;
esac

# duckdb 的平台串（**硬匹配**：写在 .so 末尾的元数据尾里）
case "$ZIGTARGET" in
    aarch64-linux-gnu)  DUCK_PLATFORM="linux_arm64" ;;
    x86_64-linux-gnu)   DUCK_PLATFORM="linux_amd64" ;;
    aarch64-macos)      DUCK_PLATFORM="osx_arm64" ;;
    x86_64-macos)       DUCK_PLATFORM="osx_amd64" ;;
    x86_64-windows-gnu) DUCK_PLATFORM="windows_amd64" ;;
    *)                  DUCK_PLATFORM="" ;;
esac

# node 的头文件（只要头）—— 版本在**宿主**侧算好
# （容器里未必有 python3 ⇒ 用 grep 解析，不用 python）
NODE_VER=$(curl -sSL https://nodejs.org/dist/index.json 2>/dev/null \
    | grep -o '"version":"v22\.[0-9]*\.[0-9]*"' | head -1 | cut -d'"' -f4 || true)

# **按本机架构选镜像** —— 跑错架构会落到 qemu 模拟里，rustc 直接崩
case "$(uname -m)" in
    arm64|aarch64) DOCKER_PLATFORM="linux/arm64" ;;
    *)            DOCKER_PLATFORM="linux/amd64" ;;
esac

# 上游那份库的文件名（**写成头文件**，别用 -D 传字符串 —— 引号会穿两层 shell）
# ⇒ 在**宿主侧**生成（容器的 sh 会把引号吃掉）
mkdir -p "$HERE/out"
printf '#define XPKG_UPSTREAM_LIB_NAME "%s"\n' "$UPSTREAM_LIB" > "$HERE/out/xpkg_upstream.h"

docker run --rm --platform "$DOCKER_PLATFORM" \
    -v "${PROJECT}:/src" -w /src \
    -v resvg-cargo:/cargo -e CARGO_HOME=/cargo \
    "$IMAGE" sh -c "
        set -e
        cd /src

        # —— core（能力侧）——
        # 目标没装就装上（镜像里未必有那个目标）
        rustup target add '$TARGET' >/dev/null 2>&1 || true
        ( cd core && cargo zigbuild --release --target '$TARGET' )

        # —— 上游那份库（**能力层要用它**）——
        # crates/c-api 的 Cargo.toml 自带 crate-type = [cdylib, staticlib]
        # ⇒ 不用改上游一个字节，直接编出 .so/.dylib/.dll
        ( cd sourcecode && cargo zigbuild --release --target '$TARGET' -p resvg-capi )

        # —— CLI（上游自己的；usvg 也编，与上游 release 的产物集对齐）——
        ( cd sourcecode && cargo zigbuild --release --target '$TARGET' -p resvg )
        ( cd sourcecode && cargo zigbuild --release --target '$TARGET' -p usvg )

        # —— node 段（NAPI：只取类型，函数全走运行时解析）——
        if [ -n '$NODE_VER' ]; then
            curl -sSL -o /tmp/node-headers.tar.gz 'https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-headers.tar.gz' || true
            mkdir -p /tmp/nodehdr
            tar xzf /tmp/node-headers.tar.gz -C /tmp/nodehdr --strip-components=1 2>/dev/null || true
            if [ -f /tmp/nodehdr/include/node/node_api.h ]; then
                zig cc -c -fPIC -O2 -target '$ZIGTARGET' -DNAPI_VERSION=8 \\
                    -I /tmp/nodehdr/include/node -I /src/shim -I /src/glue \\
                    -o /tmp/node.o /src/glue/$NAME'_node.c'
            fi
        fi

        # —— 多宿主 shim（shell + python + sqlite + duckdb [+ node]）——
        # 胶水是生成的：/src/glue/$NAME.c 里 include 宿主模板
        mkdir -p /src/out
        zig cc -shared -fPIC -O2 -target '$ZIGTARGET' $UNDEF $DLFLAGS \\
            -I /src/shim -I /src/glue -I '$SQLITE_INC' -I '$DUCKDB_INC' \\
            -I /src/out \\
            -o /src/out/$NAME'$SOEXT' \\
            /src/glue/$NAME.c /src/shim/runtime/xpkg_runtime.c /tmp/node.o

        # —— duckdb 的 512 字节元数据尾 ——
        # （必须**链接完再追加**：事后重链会冲掉它；没有它 duckdb 直接拒载）
        if [ -n '$DUCK_PLATFORM' ]; then
            sh /src/tools/add_meta.sh /src/out/$NAME'$SOEXT' '$DUCK_PLATFORM' v1.2.0 0.51.0 C_STRUCT
        fi

        # —— lua 桥（**单独的 .so**：lua_* 是未定义符号，别的宿主载不了）——
        # **不需要 lua 头文件** —— 桥里自己声明用到的 lua_*（见 host_lua.c 顶上的说明）
        # ⇒ 交叉编到哪个平台都行，也不需要装 lua-dev
        # **Windows 例外**：PE 的链接器不接受未定义符号（lua_* 要靠宿主解析）⇒ 不编
        case '$ZIGTARGET' in
            *windows*) echo '   （Windows 不编 lua 桥：PE 链接器不许未定义符号）' ;;
            *)
                mkdir -p /src/out/lua
                zig cc -shared -fPIC -O2 -target '$ZIGTARGET' $UNDEF $DLFLAGS \\
                    -I /src/shim -I /src/glue -I /src/out \\
                    -o /src/out/lua/$NAME'$SOEXT' \\
                    /src/glue/$NAME'_lua.c' /src/shim/runtime/xpkg_runtime.c
                ;;
        esac

        ls -la /src/out /src/out/lua 2>/dev/null || true
        ls -la /src/core/target/$TARGET/release
    "
