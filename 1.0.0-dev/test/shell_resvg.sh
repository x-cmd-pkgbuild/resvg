#!/bin/sh
# resvg 的 **shell 测试**
set -eu
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
VDIR="$(dirname "$HERE")"

enable -f "$VDIR/out/shell/resvg.so" resvg_render

resvg_render < "$HERE/fixture/a.svg" > /tmp/resvg_test.png
[ -s /tmp/resvg_test.png ] || { echo "FAIL 没出 PNG"; exit 1; }
magic=$(head -c 4 /tmp/resvg_test.png | od -An -tx1 | tr -d ' \n')
[ "$magic" = "89504e47" ] || { echo "FAIL 魔数不对: $magic"; exit 1; }
echo "ok   resvg_render 出 PNG"

resvg_render --dpi 144 < "$HERE/fixture/a.svg" > /tmp/resvg_test2.png
[ -s /tmp/resvg_test2.png ] || { echo "FAIL --dpi 没出 PNG"; exit 1; }
echo "ok   --dpi"

echo "all shell tests passed"
