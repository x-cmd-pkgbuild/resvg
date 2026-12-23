#!/bin/sh
# 逐 target 跑测试
set -eu
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
VDIR="$(dirname "$HERE")"
cd "$VDIR"

echo "== lua =="
LUA_CPATH="$VDIR/out/lua/?.so;;" lua test/lua_resvg.lua

echo "== shell =="
sh test/shell_resvg.sh

echo "== sqlite =="
python3 - "$VDIR" <<'PY'
import sqlite3, sys, os
vd = sys.argv[1]
db = sqlite3.connect(':memory:')
db.enable_load_extension(True)
db.load_extension(os.path.join(vd, 'out', 'sqlite', 'resvg.so'))
svg = open(os.path.join(vd, 'test', 'fixture', 'a.svg')).read()
blob = db.execute('select resvg_render(?)', (svg,)).fetchone()[0]
assert blob[:4] == b'\x89PNG', blob[:8]
print("ok   resvg_render 出 PNG（%d 字节）" % len(blob))
n = db.execute('select resvg_render_dpi(?, 144)', (svg,)).fetchone()[0]
assert n[:4] == b'\x89PNG'
print("ok   resvg_render_dpi")
print("all sqlite tests passed")
PY
