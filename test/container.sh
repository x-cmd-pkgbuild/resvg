#!/bin/sh
# 在 **Linux 容器**里逐宿主验 —— 加载那半在共享仓，断言是本包的。
#
# 用法：test/container.sh <dist 目录> [平台]
XPKG="${XPKG:-$HOME/.x-repo/github.com/x-cmd-pkgbuild/xpkg}"
[ -d "$XPKG" ] || { echo "缺 x-cmd-pkgbuild/xpkg：$XPKG"; exit 1; }

D="${1:?usage: container.sh <dist 目录> [平台]}"
PLATFORM="${2:-linux/arm64}"
D="$(cd "$D" && pwd)"
VDIR="$(cd "$D/../.." && pwd)"

sh "$XPKG/test/container.sh" "$D" "$VDIR/capability.json" "$VDIR/test" "$PLATFORM"
