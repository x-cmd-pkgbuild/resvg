#!/bin/sh
# resvg：**进程内 vs CLI** 的时间对照
#   in-process = 我们的 Lua target 调一次 render
#   CLI        = 上游自己的 resvg 二进制跑一次
# 用法：sh bench.sh [上游 CLI 的路径] [N]
set -eu
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
VDIR="$(dirname "$HERE")"
CLI="${1:-$VDIR/sourcecode/target/release/resvg}"
N="${2:-50}"
cd "$HERE"

echo "== 进程内（Lua → 导出层）=="
N=$N LUA_CPATH="$VDIR/out/lua/?.so;;" lua bench.lua

echo "== CLI（上游自己的二进制）=="
python3 - "$CLI" "$N" <<'PY'
import subprocess, sys, time, os
cli, n = sys.argv[1], int(sys.argv[2])
here = os.path.dirname(os.path.abspath("bench.sh"))
svg = "fixture.svg"
out = "/tmp/resvg_bench.png"
# 预热一次
subprocess.run([cli, svg, out], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
t0 = time.perf_counter()
for _ in range(n):
    subprocess.run([cli, svg, out], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
t1 = time.perf_counter()
total = (t1 - t0) * 1000
print("CLI\t%d\t%.3f\t%.3f" % (n, total, total / n))
PY
