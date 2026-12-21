#!/bin/sh
# **可复现 build 的自检** —— 同一个平台连编两次，产物逐文件的 sha256 要一样。
#
# 用法：test/repro.sh [rust 三元组] [zig 目标]
#   例：test/repro.sh aarch64-unknown-linux-gnu aarch64-linux-gnu
#
# 判据：清单里记的就是这些 sha256（`version.tt.json` 里是 tar.xz 的）⇒
# tar.xz 由这些文件确定性地打包而成（成员顺序、mtime、uid/gid 都固定）⇒
# 产物一样 ⇒ tar.xz 一样。
set -eu

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH= cd -- "$HERE/.." && pwd)"
RT="${1:-aarch64-unknown-linux-gnu}"
ZT="${2:-aarch64-linux-gnu}"
XPKG_VERSION="${XPKG_VERSION:-1.0.0-dev}"

hashes() {
    # out/ 里所有文件（core + 各宿主入口 + 生成的头）⇒ 逐文件的 sha256
    find "$ROOT/$XPKG_VERSION/out" -type f ! -name build-container.sh ! -name toolchain.txt \
        | LC_ALL=C sort | while read -r f; do
        printf '%s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "${f#"$ROOT/"}"
    done
}

echo "==> 编第一遍"
# 先清掉上一个平台留下的产物（否则两遍的文件集不同 ⇒ 比的是「文件集」不是「内容」）
rm -rf "$ROOT/$XPKG_VERSION/out/lib."* "$ROOT/$XPKG_VERSION/out/core."*
sh "$ROOT/build.sh" "$RT" "$ZT" resvg >/dev/null
hashes > /tmp/repro-a.txt

echo "==> 编第二遍"
rm -rf "$ROOT/$XPKG_VERSION/out/lib."* "$ROOT/$XPKG_VERSION/out/core."*
sh "$ROOT/build.sh" "$RT" "$ZT" resvg >/dev/null
hashes > /tmp/repro-b.txt

echo "==> 比对"
if diff -u /tmp/repro-a.txt /tmp/repro-b.txt; then
    echo "✓ 可复现：$(wc -l < /tmp/repro-a.txt) 个产物逐文件 sha256 一致"
else
    echo "✗ 不可复现：上面的差异就是不稳定的地方"
    exit 1
fi
