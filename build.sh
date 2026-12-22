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
# **版本目录**（版本平铺）：sourcecode / capability.json / core 在里面；
# shim / tools / deps / test 与版本无关 ⇒ 在仓根。
XPKG_VERSION="${XPKG_VERSION:-1.0.0-dev}"
VDIR="$HERE/$XPKG_VERSION"
CORE_KIND="${CORE_KIND:-c}"
TARGET="${1:?usage: build.sh <rust triple> <zig target> [name]}"
ZIGTARGET="${2:?usage: build.sh <rust triple> <zig target> [name]}"
NAME="${3:-resvg}"

# 包版本（duckdb 的 footer 要它）
PKGVER=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$VDIR/capability.json")

# core 用什么语言写（rust | zig）—— 见 mneme#18：core 的语言决定 overhead
CORE_LANG="${CORE_LANG:-c}"
case "$CORE_LANG" in c|rust|zig|nostd) ;; *) echo "CORE_LANG 只能是 c / rust / zig / nostd"; exit 1 ;; esac

# core 的名字（cargo 的规矩：unix 带 lib 前缀，Windows 不带）
CORENAME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["core"]["name"])' "$VDIR/capability.json")
case "$ZIGTARGET" in
    *darwin*|*macos*) CORE_FILE="lib$CORENAME.dylib"; CORE_EXT=".dylib" ;;
    *windows*)       CORE_FILE="$CORENAME.dll";     CORE_EXT=".dll" ;;
    *)               CORE_FILE="lib$CORENAME.so";   CORE_EXT=".so" ;;
esac
# —— 共享构建库（goruzi）：镜像 / epoch / 缓存卷的**单一出处** ——
# —— 共享件（xpkg）：ABI 头 / 通用 runtime / 宿主入口模板 / 胶水生成器 ——
XPKG="${XPKG:-$HOME/.x-repo/github.com/x-cmd-pkgbuild/xpkg}"
[ -d "$XPKG" ] || { echo "缺 x-cmd-pkgbuild/xpkg（$XPKG）—— clone 到那儿，或设 XPKG"; exit 1; }

GORUZI="${GORUZI:-$HOME/.x-repo/github.com/goruzi/build}"
[ -d "$GORUZI" ] || { echo "缺 goruzi/build（$GORUZI）—— clone 到那儿，或设 GORUZI"; exit 1; }
# shellcheck source=/dev/null
. "$GORUZI/lib/common.sh"
IMAGE="$GORUZI_IMAGE"
SOURCE_DATE_EPOCH="$GORUZI_EPOCH"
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

# duckdb 的 C API 版本（footer 的 field[2]）—— 与 deps/duckdb_extension.h 里的
# DUCKDB_EXTENSION_API_VERSION_* 对齐（2.0.1 的头是 v1.5.6）
DUCK_VER="${DUCK_VER:-v1.5.6}"

# duckdb 的平台串（**硬匹配**：写在 .so 末尾的元数据尾里）
case "$ZIGTARGET" in
    aarch64-linux-gnu)  DUCK_PLATFORM="linux_arm64" ;;
    x86_64-linux-gnu)   DUCK_PLATFORM="linux_amd64" ;;
    aarch64-macos)      DUCK_PLATFORM="osx_arm64" ;;
    x86_64-macos)       DUCK_PLATFORM="osx_amd64" ;;
    x86_64-windows-gnu) DUCK_PLATFORM="windows_amd64" ;;
    *)                  DUCK_PLATFORM="" ;;
esac

# node 的头文件（只要头）—— **版本钉死**（可复现 build：不能取「最新的 v22」）
NODE_VER="${NODE_VER:-v22.24.0}"

# **按本机架构选镜像** —— 跑错架构会落到 qemu 模拟里，rustc 直接崩
case "$(uname -m)" in
    arm64|aarch64) DOCKER_PLATFORM="linux/arm64" ;;
    *)            DOCKER_PLATFORM="linux/amd64" ;;
esac

mkdir -p "$VDIR/out"
# 上游那份库与 core 的文件名（**写成头文件**，别用 -D 传字符串 —— 引号会穿两层 shell）
# ⇒ runtime 每个目录只试**一个**名字，不用把 3 种后缀 × 2 种前缀都试一遍
printf '#define XPKG_UPSTREAM_LIB_NAME "%s"\n' "$UPSTREAM_LIB" > "$VDIR/out/xpkg_upstream.h"
printf '#define XPKG_CORE_FILE_NAME "%s"\n' "$CORE_FILE" > "$VDIR/out/xpkg_core.h"

# —— 容器里跑的脚本（宿主写好再挂进去 ⇒ 没有引号地狱）——
cat > "$VDIR/out/build-container.sh" <<'CONTAINER_EOF'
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
# 两种语言都产出**同一个路径** /src/$XPKG_VERSION/out/core<ext>（打包时再改成 lib/ 里的正式名字）
case "$ZIGTARGET" in
    *darwin*|*macos*) cext=".dylib" ;;
    *windows*)       cext=".dll" ;;
    *)               cext=".so" ;;
esac
if [ "$CORE_LANG" = zig ]; then
    # Zig 版：没有运行时 ⇒ 体积小得多（见 mneme#18）
    zig build-lib /src/$XPKG_VERSION/core/zig/src/root.zig -dynamic -target "$ZIGTARGET" -lc \
        -O ReleaseSmall --name "$CORENAME" -femit-bin="/src/$XPKG_VERSION/out/core$cext"
elif [ "$CORE_LANG" = c ]; then
    # C 版：没有运行时 ⇒ 体积小（见 mneme#18）
    # C 版是**默认**（mneme#18：C 与 Zig 体积一样，C 没有工具链要求）
    zig cc -shared -fPIC -Os -target "$ZIGTARGET" $UNDEF $DLFLAGS \
        -I /xpkg/shim -o "/src/$XPKG_VERSION/out/core$cext" /src/$XPKG_VERSION/core/c/src/core.c
elif [ "$CORE_LANG" = nostd ]; then
    # no_std 版：Rust 但去掉 std（自己写分配器 / dlopen / PNG 编码）
    rustup target add "$TARGET" >/dev/null 2>&1 || true
    ( cd "$XPKG_VERSION/core/nostd" && RUSTFLAGS="--remap-path-prefix=/src/$XPKG_VERSION=/xpkg" \
        cargo zigbuild --release --target "$TARGET" )
    cp "/src/$XPKG_VERSION/core/nostd/target/$TARGET/release/libx_resvg_nostd.so" "/src/$XPKG_VERSION/out/core$cext"
else
    rustup target add "$TARGET" >/dev/null 2>&1 || true
    ( cd "$XPKG_VERSION/core/rust" && RUSTFLAGS="--remap-path-prefix=/src/$XPKG_VERSION=/xpkg" \
        cargo zigbuild --release --target "$TARGET" )
    cp "/src/$XPKG_VERSION/core/rust/target/$TARGET/release/$CORE_FILE" "/src/$XPKG_VERSION/out/core$cext"
fi

# —— 上游那份库（能力层要用它）——
# crates/c-api 的 Cargo.toml 自带 crate-type = [cdylib, staticlib]
# ⇒ 不用改上游一个字节，直接编出 .so/.dylib/.dll
( cd "$XPKG_VERSION/sourcecode" && RUSTFLAGS="--remap-path-prefix=/src/$XPKG_VERSION=/xpkg" cargo zigbuild --release --target "$TARGET" -p resvg-capi )

# —— CLI（上游自己的；usvg 也编，与上游 release 的产物集对齐）——
( cd "$XPKG_VERSION/sourcecode" && RUSTFLAGS="--remap-path-prefix=/src/$XPKG_VERSION=/xpkg" cargo zigbuild --release --target "$TARGET" -p resvg )
( cd "$XPKG_VERSION/sourcecode" && RUSTFLAGS="--remap-path-prefix=/src/$XPKG_VERSION=/xpkg" cargo zigbuild --release --target "$TARGET" -p usvg )

# —— node 的头文件（只要头）——
if [ -n "$NODE_VER" ]; then
    curl -sSL -o /tmp/node-headers.tar.gz \
        "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-headers.tar.gz" || true
    mkdir -p /tmp/nodehdr
    tar xzf /tmp/node-headers.tar.gz -C /tmp/nodehdr --strip-components=1 2>/dev/null || true
fi

# —— **每个宿主一份入口**（2026-12-21 定案：各宿主独立目录、独立处理）——
#
# 文件名 = 基准名（defs 里的 XPKG_FILE_<HOST>）+ 扩展名：
#
#            基准            unix                macOS               Windows
#   shell    resvg           resvg.so            resvg.so            resvg.dll（只有 bash 段）
#   python   resvg           resvg.abi3.so       resvg.abi3.so       resvg.pyd
#   node     resvg           resvg.node          resvg.node          resvg.node
#   lua      resvg           resvg.so            resvg.so            —（未定义符号过不了 PE）
#   duckdb   resvg           resvg.duckdb_extension（2.0 起强制这个后缀）
#   sqlite   x-resvg         x-resvg.so          x-resvg.dylib       x-resvg.dll
#
# **shell 那份是 bash + zsh 合出来的**（实测：macOS bash 3.2.57 + zsh 5.9、
# Linux bash 5.2.21 + zsh 5.9 都能加载同一份）—— 两个宿主认同一个文件名 `resvg.so`，
# 入口符号也不冲突（bash 的 `resvg_struct` 与 zsh 的裸 `setup_` 一组）。
# Windows 上 zsh 编不出来（弱符号过不了 PE）⇒ 那份只有 bash 段。
#
# sqlite 那份带 `x-` 前缀：它要上 loader 路径，名字不得与上游那份库撞。
rm -rf /src/$XPKG_VERSION/out/lib.shell /src/$XPKG_VERSION/out/lib.sqlite /src/$XPKG_VERSION/out/lib.duckdb \
       /src/$XPKG_VERSION/out/lib.python /src/$XPKG_VERSION/out/lib.node /src/$XPKG_VERSION/out/lib.lua
mkdir -p /src/$XPKG_VERSION/out
for h in shell sqlite duckdb python node lua; do
    case "$h" in
        shell) key="BASH"; src="$NAME.bash.c" ;;
        *)     key=$(printf '%s' "$h" | tr 'a-z' 'A-Z'); src="$NAME.$h.c" ;;
    esac
    base=$(grep -m1 "define XPKG_FILE_$key " "/src/$XPKG_VERSION/glue/$NAME"_defs.h | tr -d '"' | awk '{print $NF}')
    [ -n "$base" ] || { echo "no XPKG_FILE_$key in defs"; exit 1; }

    # Windows 上不编 lua —— 未定义符号过不了 PE 链接
    case "$ZIGTARGET:$h" in
        *windows*:lua)
            echo "   跳过 ${h}（Windows：未定义符号过不了 PE 链接）"; continue ;;
    esac

    case "$h" in
        node)   ext=".node" ;;
        duckdb) ext=".duckdb_extension" ;;
        python)
            case "$ZIGTARGET" in
                *windows*) ext=".pyd" ;;
                *)         base="$base.abi3"; ext=".so" ;;
            esac ;;
        sqlite)
            case "$ZIGTARGET" in
                *darwin*|*macos*) ext=".dylib" ;;
                *windows*)       ext=".dll" ;;
                *)               ext=".so" ;;
            esac ;;
        shell)
            case "$ZIGTARGET" in *windows*) ext=".dll" ;; *) ext=".so" ;; esac ;;
        *)  ext=".so" ;;   # lua
    esac

    outdir="/src/$XPKG_VERSION/out/lib.$h"
    mkdir -p "$outdir"

    # 额外的头文件路径与宏
    incs="-I /xpkg/shim -I /src/$XPKG_VERSION/glue -I /src/$XPKG_VERSION/out"
    defs=""
    case "$h" in
        sqlite) incs="$incs -I $SQLITE_INC" ;;
        duckdb) incs="$incs -I $DUCKDB_INC" ;;
        node)   incs="$incs -I /tmp/nodehdr/include/node" ;;
    esac
    case "$h" in
        # shell：unix 上两段都编（bash + zsh）；Windows 上 zsh 编不出来 ⇒ 只留 bash 段
        shell)
            case "$ZIGTARGET" in *windows*) defs="-DNO_ZSH" ;; *) defs="" ;; esac ;;
        node) defs="-DNAPI_VERSION=8" ;;
    esac

    echo "   编 $h → $outdir/$base$ext"
    # **-Os**：入口是薄胶水（热路径在 core 与上游那份库里），体积差别巨大 ——
    # 实测同一个 sqlite 入口：linux -O2 45 KB → -Os 9 KB；windows 246 KB → 77 KB；
    # macOS 52 → 51 KB（页对齐吃掉了）。
    # shellcheck disable=SC2086
    zig cc -shared -fPIC -Os -target "$ZIGTARGET" $UNDEF $DLFLAGS $defs \
        $incs -o "$outdir/$base$ext" \
        "/src/$XPKG_VERSION/glue/$src" /xpkg/shim/runtime/xpkg_runtime.c
done

# —— duckdb 的 512 字节元数据尾 ——
# （必须**链接完再追加**：事后重链会冲掉它；没有它 duckdb 直接拒载）
DUCK_BASE=$(grep -m1 "define XPKG_FILE_DUCKDB " "/src/$XPKG_VERSION/glue/$NAME"_defs.h | tr -d '"' | awk '{print $NF}')
if [ -n "$DUCK_PLATFORM" ] && [ -f "/src/$XPKG_VERSION/out/lib.duckdb/$DUCK_BASE.duckdb_extension" ]; then
    sh /xpkg/tools/add_meta.sh "/src/$XPKG_VERSION/out/lib.duckdb/$DUCK_BASE.duckdb_extension" \
        "$DUCK_PLATFORM" "$DUCK_VER" "$PKGVER" C_STRUCT
fi

# 工具链版本（清单里写上 —— 可复现 build 的一部分）
{
    echo "rustc=$(rustc --version 2>/dev/null | head -1)"
    echo "zig=$(zig version 2>/dev/null)"
    echo "cargo=$(cargo --version 2>/dev/null)"
    echo "node_headers=$NODE_VER"
} > /src/$XPKG_VERSION/out/toolchain.txt

find /src/$XPKG_VERSION/out -type f | sort
CONTAINER_EOF

docker run --rm --platform "$DOCKER_PLATFORM" \
    -v "${PROJECT}:/src" -w /src \
    -v "${XPKG}:/xpkg:ro" \
    -v "$GORUZI_CARGO_VOLUME":/cargo -e CARGO_HOME=/cargo \
    -e TARGET="$TARGET" -e ZIGTARGET="$ZIGTARGET" -e NAME="$NAME" \
    -e SQLITE_INC="$SQLITE_INC" -e DUCKDB_INC="$DUCKDB_INC" \
    -e UPSTREAM_LIB="$UPSTREAM_LIB" -e DUCK_PLATFORM="$DUCK_PLATFORM" -e DUCK_VER="$DUCK_VER" \
    -e PKGVER="$PKGVER" -e XPKG_VERSION="$XPKG_VERSION" -e CORE_LANG="$CORE_LANG" -e CORE_FILE="$CORE_FILE" -e CORENAME="$CORENAME" \
    -e NODE_VER="$NODE_VER" -e SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
    "$IMAGE" sh /src/$XPKG_VERSION/out/build-container.sh
