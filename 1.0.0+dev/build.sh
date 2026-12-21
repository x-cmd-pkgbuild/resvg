#!/bin/sh
# 编 resvg 的**全套产物**（按矩阵）：
#   core/    能力实现（薄壳）：Rust cdylib（导出 xpkg vtable + 描述符）
#   lib/     上游那份库（社区的代码）
#   lib.*/   **每个宿主一份入口**（bash / zsh / sqlite / duckdb / python / node / lua）
#   bin/     上游 CLI（resvg 自己的可执行文件；usvg 也一起编，与上游 release 对齐）
#
# **在 ruzi 镜像里编**（Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0）——
# 一台 Linux 编出所有平台，不用 mac runner。
#
# **宿主入口不手写**：胶水由 tools/gen_glue.py 按 capability.json 生成；
# 宿主那一层是模板（shim/runtime/host_*.c），换能力时一个字都不用改。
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

# macOS 的 dylib 允许未定义符号（zsh 那两个弱符号）⇒ 要 dynamic_lookup
UNDEF=""
case "$ZIGTARGET" in *darwin*|*macos*) UNDEF="-undefined dynamic_lookup" ;; esac

# Linux 上 dladdr/dlopen 在 libdl 里（glibc 2.34 之前）⇒ 显式链上
DLFLAGS=""
case "$ZIGTARGET" in *linux*) DLFLAGS="-ldl" ;; esac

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
NODE_VER=$(curl -sSL https://nodejs.org/dist/index.json 2>/dev/null \
    | grep -o '"version":"v22\.[0-9]*\.[0-9]*"' | head -1 | cut -d'"' -f4 || true)

# **按本机架构选镜像** —— 跑错架构会落到 qemu 模拟里，rustc 直接崩
case "$(uname -m)" in
    arm64|aarch64) DOCKER_PLATFORM="linux/arm64" ;;
    *)            DOCKER_PLATFORM="linux/amd64" ;;
esac

mkdir -p "$HERE/out"
# 上游那份库的文件名（**写成头文件**，别用 -D 传字符串 —— 引号会穿两层 shell）
printf '#define XPKG_UPSTREAM_LIB_NAME "%s"\n' "$UPSTREAM_LIB" > "$HERE/out/xpkg_upstream.h"

# —— 容器里跑的脚本（宿主写好再挂进去 ⇒ 没有引号地狱）——
cat > "$HERE/out/build-container.sh" <<'CONTAINER_EOF'
#!/bin/sh
set -eu
cd /src

# macOS 的 dylib 允许未定义符号（zsh 那两个弱符号）⇒ 要 dynamic_lookup
UNDEF=""
case "$ZIGTARGET" in *darwin*|*macos*) UNDEF="-undefined dynamic_lookup" ;; esac
# Linux 上 dladdr/dlopen 在 libdl 里（glibc 2.34 之前）⇒ 显式链上
DLFLAGS=""
case "$ZIGTARGET" in *linux*) DLFLAGS="-ldl" ;; esac

# —— core（能力实现：薄壳）——
rustup target add "$TARGET" >/dev/null 2>&1 || true
( cd core && cargo zigbuild --release --target "$TARGET" )

# —— 上游那份库（能力层要用它）——
# crates/c-api 的 Cargo.toml 自带 crate-type = [cdylib, staticlib]
# ⇒ 不用改上游一个字节，直接编出 .so/.dylib/.dll
( cd sourcecode && cargo zigbuild --release --target "$TARGET" -p resvg-capi )

# —— CLI（上游自己的；usvg 也编，与上游 release 的产物集对齐）——
( cd sourcecode && cargo zigbuild --release --target "$TARGET" -p resvg )
( cd sourcecode && cargo zigbuild --release --target "$TARGET" -p usvg )

# —— node 的头文件（只要头）——
if [ -n "$NODE_VER" ]; then
    curl -sSL -o /tmp/node-headers.tar.gz \
        "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-headers.tar.gz" || true
    mkdir -p /tmp/nodehdr
    tar xzf /tmp/node-headers.tar.gz -C /tmp/nodehdr --strip-components=1 2>/dev/null || true
fi

# —— **每个宿主一份入口**（各自目录、各自文件名）——
# 文件名基准来自生成的 defs 头（XPKG_FILE_<HOST>）：
#   钉死的（zsh/sqlite/duckdb/python）⇒ 就是能力名
#   自由的（bash/node/lua）⇒ 带宿主名
rm -rf /src/out/lib.bash /src/out/lib.zsh /src/out/lib.sqlite /src/out/lib.duckdb \
       /src/out/lib.python /src/out/lib.node /src/out/lib.lua
mkdir -p /src/out
for h in bash zsh sqlite duckdb python node lua; do
    key=$(printf '%s' "$h" | tr 'a-z' 'A-Z')
    base=$(grep -m1 "define XPKG_FILE_$key " "/src/glue/$NAME"_defs.h | tr -d '"' | awk '{print $NF}')
    [ -n "$base" ] || { echo "no XPKG_FILE_$key in defs"; exit 1; }

    # 扩展名：sqlite 在 macOS 上是 .dylib（dlopen 按名会补后缀）；python 在 Windows 上是 .pyd
    case "$ZIGTARGET:$h" in
        *darwin*|*macos*:sqlite) ext=".dylib" ;;
        *windows*:python)        ext=".pyd" ;;
        *windows*)               ext=".dll" ;;
        *)                       ext=".so" ;;
    esac

    # 目录：lib.<宿主>[/<ABI档>]
    case "$h" in
        lua) outdir="/src/out/lib.lua/5.4" ;;
        *)   outdir="/src/out/lib.$h" ;;
    esac
    mkdir -p "$outdir"

    # 额外的头文件路径与宏
    incs="-I /src/shim -I /src/glue -I /src/out"
    defs=""
    case "$h" in
        sqlite) incs="$incs -I $SQLITE_INC" ;;
        duckdb) incs="$incs -I $DUCKDB_INC" ;;
        node)   incs="$incs -I /tmp/nodehdr/include/node" ;;
    esac
    case "$h" in
        bash) defs="-DNO_ZSH" ;;
        zsh)  defs="-DNO_BASH" ;;
        node) defs="-DNAPI_VERSION=8" ;;
    esac

    echo "   编 $h → $outdir/$base$ext"
    # shellcheck disable=SC2086
    zig cc -shared -fPIC -O2 -target "$ZIGTARGET" $UNDEF $DLFLAGS $defs \
        $incs -o "$outdir/$base$ext" \
        "/src/glue/$NAME.$h.c" /src/shim/runtime/xpkg_runtime.c
done

# —— duckdb 的 512 字节元数据尾 ——
# （必须**链接完再追加**：事后重链会冲掉它；没有它 duckdb 直接拒载）
if [ -n "$DUCK_PLATFORM" ] && [ -f "/src/out/lib.duckdb/$NAME.so" ]; then
    sh /src/tools/add_meta.sh "/src/out/lib.duckdb/$NAME.so" "$DUCK_PLATFORM" v1.2.0 0.51.0 C_STRUCT
fi

find /src/out -type f | sort
CONTAINER_EOF

docker run --rm --platform "$DOCKER_PLATFORM" \
    -v "${PROJECT}:/src" -w /src \
    -v resvg-cargo:/cargo -e CARGO_HOME=/cargo \
    -e TARGET="$TARGET" -e ZIGTARGET="$ZIGTARGET" -e NAME="$NAME" \
    -e SQLITE_INC="$SQLITE_INC" -e DUCKDB_INC="$DUCKDB_INC" \
    -e UPSTREAM_LIB="$UPSTREAM_LIB" -e DUCK_PLATFORM="$DUCK_PLATFORM" \
    -e NODE_VER="$NODE_VER" \
    "$IMAGE" sh /src/out/build-container.sh
