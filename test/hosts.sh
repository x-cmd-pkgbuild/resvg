#!/bin/sh
# **逐宿主验证** —— 加载那半在共享仓（x-cmd-pkgbuild/xpkg），断言是本包的。
#
# 用法：test/hosts.sh <dist 目录>
#   例：test/hosts.sh 1.0.0-dev/dist/darwin.arm64.0
XPKG="${XPKG:-$HOME/.x-repo/github.com/x-cmd-pkgbuild/xpkg}"
[ -d "$XPKG" ] || { echo "缺 x-cmd-pkgbuild/xpkg：$XPKG"; exit 1; }

D="${1:?usage: hosts.sh <dist 目录>}"
D="$(cd "$D" && pwd)"
# dist 目录在版本目录下面 ⇒ 版本目录 = dist/../..
VDIR="$(cd "$D/../.." && pwd)"

sh "$XPKG/test/hosts.sh" "$D" "$VDIR/capability.json" "$VDIR/test"
