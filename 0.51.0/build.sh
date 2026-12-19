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
#   例：build.sh aarch64-unknown-linux-gnu aarch64-linux-gnu
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
TARGET="${1:?usage: build.sh <rust triple> <zig target> [name]}"
ZIGTARGET="${2:?usage: build.sh <rust triple> <zig target> [name]}"
NAME="${3:-resvg}"
IMAGE="${RUZI_IMAGE:-ghcr.io/sumimi-dev/ruzi}"
PROJECT="${RUZI_PROJECT:-$HERE}"
OUT="${XPKG_OUT:-$HERE/out}"

# macOS 的 dylib 允许未定义符号（zsh 那两个弱符号）⇒ 要 dynamic_lookup
UNDEF=""
case "$ZIGTARGET" in *darwin*|*macos*) UNDEF="-undefined dynamic_lookup" ;; esac

SQLITE_INC="/src/deps/sqlite-amalgamation-3490200"
DUCKDB_INC="/src/deps"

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
        # —— shim（多宿主 .so）——
        mkdir -p /src/out
        # macOS 的 dylib 允许未定义符号（zsh 那两个弱符号）⇒ 要 dynamic_lookup
        # （UNDEF 在宿主侧算好 —— 双引号里的 case 会被打散）
        zig cc -c -fPIC -O2 -target '$ZIGTARGET' -DNO_ZSH \\
            -I /src/shim -I '$SQLITE_INC' -I '$DUCKDB_INC' \\
            -o /tmp/duck.o /src/shim/resvg_duck.c
        zig cc -shared -fPIC -O2 -target '$ZIGTARGET' $UNDEF \\
            -I /src/shim -I '$SQLITE_INC' -I '$DUCKDB_INC' \\
            -o /src/out/$NAME.so /src/shim/resvg_main.c /tmp/duck.o
        ls -la /src/out /src/core/target/$TARGET/release
    "
