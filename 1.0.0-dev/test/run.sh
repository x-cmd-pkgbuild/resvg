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

echo "== zsh =="
sh test/zsh_resvg.sh

echo "== duckdb =="
DUCK="${DUCKDB:-duckdb}"
if command -v "$DUCK" >/dev/null 2>&1; then
    "$DUCK" -unsigned -c "LOAD '$PWD/out/duckdb/resvg.duckdb_extension'; SELECT octet_length(resvg_render('<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"10\"><rect width=\"20\" height=\"10\" fill=\"red\"/></svg>')) AS png_bytes;"
else
    echo "skip（没有 duckdb CLI）"
fi

echo "== node =="
if command -v node >/dev/null 2>&1 && [ -f "$VDIR/out/node/resvg.node" ]; then
    node test/node_resvg.js "$VDIR/out/node/resvg.node" "$VDIR/test/fixture/a.svg"
else
    echo "skip（没有 node 或没编 node target）"
fi

echo "== python =="
if [ -f "$VDIR/out/python/resvg.so" ]; then
    PYTHONPATH="$VDIR/out/python" python3 test/python_resvg.py "$VDIR/test/fixture/a.svg"
else
    echo "skip（没编 python target）"
fi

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
