#!/bin/sh
# 编 resvg 的**全套产物**（按矩阵）：
#   core/    能力侧：Rust cdylib（导出 xpkg vtable）
#   shim/    多宿主 .so（bash / zsh / python / sqlite / duckdb / node）+ lua 桥（单独的）
#   CLI      resvg 自己的可执行文件
#
# **在 ruzi 镜像里编**（Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0）——
# 一台 Linux 编出所有平台，不用 mac runner。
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

# node 的头文件（只要头）—— 版本在**宿主**侧算好
# （容器里未必有 python3 ⇒ 用 grep 解析，不用 python）
NODE_VER=$(curl -sSL https://nodejs.org/dist/index.json 2>/dev/null \
    | grep -o '"version":"v22\.[0-9]*\.[0-9]*"' | head -1 | cut -d'"' -f4 || true)

docker run --rm \
    -v "${PROJECT}:/src" -w /src \
    -v resvg-cargo:/cargo -e CARGO_HOME=/cargo \
    "$IMAGE" sh -c "
        set -e
        cd /src

        # —— core（能力侧）——
        # 目标没装就装上（镜像里未必有那个 target）
        rustup target add '$TARGET' >/dev/null 2>&1 || true
        ( cd core && cargo zigbuild --release --target '$TARGET' )

        # —— CLI（resvg 自己）——
        ( cd sourcecode && cargo zigbuild --release --target '$TARGET' -p resvg )

        # —— duckdb 段（要 duckdb 的头文件）——
        zig cc -c -fPIC -O2 -target '$ZIGTARGET' -DNO_ZSH \\
            -I /src/shim -I '$SQLITE_INC' -I '$DUCKDB_INC' \\
            -o /tmp/duck.o /src/shim/resvg_duck.c

        # —— node 段（NAPI：只取类型，函数全走运行时解析）——
        if [ -n '$NODE_VER' ]; then
            curl -sSL -o /tmp/node-headers.tar.gz 'https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-headers.tar.gz' || true
            mkdir -p /tmp/nodehdr
            tar xzf /tmp/node-headers.tar.gz -C /tmp/nodehdr --strip-components=1 2>/dev/null || true
            if [ -f /tmp/nodehdr/include/node/node_api.h ]; then
                zig cc -c -fPIC -O2 -target '$ZIGTARGET' -DNAPI_VERSION=8 \\
                    -I /tmp/nodehdr/include/node -o /tmp/node.o /src/shim/resvg_node.c
            fi
        fi

        # —— shim（多宿主 .so）——
        mkdir -p /src/out
        zig cc -shared -fPIC -O2 -target '$ZIGTARGET' $UNDEF \\
            -I /src/shim -I '$SQLITE_INC' -I '$DUCKDB_INC' \\
            -o /src/out/$NAME.so /src/shim/resvg_main.c /tmp/duck.o /tmp/node.o

        # —— lua 桥（**单独的 .so**：lua_* 是未定义符号，别的宿主载不了）——
        apt-get update -qq >/dev/null 2>&1 || true
        apt-get install -y -qq lua5.4-dev >/dev/null 2>&1 || true
        if [ -f '$LUA_INC/lua.h' ]; then
            mkdir -p /src/out/lua5.4
            zig cc -shared -fPIC -O2 -target '$ZIGTARGET' $UNDEF \\
                -I '$LUA_INC' -I '/usr/include/$(uname -m)-linux-gnu' \
                -o /src/out/lua5.4/$NAME.so /src/shim/resvg_lua.c
        fi

        ls -la /src/out /src/core/target/$TARGET/release
    "
