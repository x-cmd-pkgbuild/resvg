#!/bin/sh
# resvg 的 **zsh 测试**（zsh 只认**裸名** ⇒ 路径走 module_path）
VDIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
zsh -c "module_path=($VDIR/out/shell); zmodload resvg && resvg_render < $VDIR/test/fixture/a.svg > /tmp/resvg_zsh.png"
[ -s /tmp/resvg_zsh.png ] || { echo "FAIL zsh 没出 PNG"; exit 1; }
magic=$(head -c 4 /tmp/resvg_zsh.png | od -An -tx1 | tr -d ' \n')
[ "$magic" = "89504e47" ] || { echo "FAIL zsh 魔数不对: $magic"; exit 1; }
echo "ok   zsh: zmodload resvg ⇒ PNG"
