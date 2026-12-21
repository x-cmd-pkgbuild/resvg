#!/bin/sh
# **逐个宿主验**（2026-12-21 定案的布局：各宿主独立目录、独立处理）。
#
# 用法：test/hosts.sh <dist 目录>
#   例：test/hosts.sh dist/darwin.arm64.zig
#
# 布局：
#   bin/resvg                       上游的 CLI
#   lib/libx_resvg.<ext>            我们的能力实现（core）
#   lib/libresvg.<ext>              上游那份库
#   include/                        头文件
#   lib.<宿主>/<入口>               每宿主一份入口（名字按该宿主的规矩）
#
# **入口怎么找到 core**：自己旁边 → 往上，每层试 <这一层>/ 与 <这一层>/lib/
# ⇒ 本脚本**不给 core 设任何环境变量**；下面那些 env 是**宿主自己的搜索路径**
# （PYTHONPATH / NODE_PATH / module_path / loader 路径），不是给我们的。
#
# 载荷：把一段 SVG 渲染成 PNG —— 验的是「输出是不是 PNG」（魔数 89504E47）。
set -u

D="${1:?usage: hosts.sh <dist dir>}"
# **绝对路径** —— macOS 的 dlopen 拒绝相对路径（enable -f / zmodload / .load 都撞）
D="$(cd "$D" && pwd)"

SVG='<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>'
PASS=0; FAIL=0
ok(){ printf "  ✓ %-8s %s\n" "$1" "$2"; PASS=$((PASS+1)); }
no(){ printf "  ✗ %-8s %s\n" "$1" "$2"; FAIL=$((FAIL+1)); }

# 平台后缀（入口的文件名）
case "$(uname -s)" in
    Darwin) SO=".dylib"; LIBPATH_VAR="DYLD_LIBRARY_PATH" ;;
    *)      SO=".so";    LIBPATH_VAR="LD_LIBRARY_PATH" ;;
esac

echo "== 命令行（上游自己的）=="
CLI=""
for f in "$D/bin/resvg" "$D/bin/resvg.exe"; do
    [ -f "$f" ] && CLI="$f" && break
done
if [ -n "$CLI" ]; then
    printf '%s' "$SVG" > /tmp/xpkg-t.svg
    if "$CLI" /tmp/xpkg-t.svg /tmp/xpkg-t.png >/dev/null 2>&1 && [ -s /tmp/xpkg-t.png ]; then
        ok cli "PNG $(wc -c < /tmp/xpkg-t.png | tr -d ' ') 字节"
    else no cli "跑不出 PNG"; fi
else no cli "没有 CLI"; fi

echo "== bash（全路径 enable -f）=="
if command -v bash >/dev/null 2>&1 && [ -f "$D/lib.shell/resvg.so" ]; then
    o=$(printf '%s\n' "$SVG" | bash -c "enable -f '$D/lib.shell/resvg.so' resvg && resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok bash "PNG ✓";; *) no bash "输出 $o";; esac
else no bash "没 bash 或没有入口"; fi

echo "== zsh（shell 内设 module_path，按名 zmodload）=="
if command -v zsh >/dev/null 2>&1 && [ -f "$D/lib.shell/resvg.so" ]; then
    o=$(printf '%s\n' "$SVG" | zsh -c "module_path=('$D/lib.shell'); zmodload resvg; resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok zsh "PNG ✓";; *) no zsh "输出 $o";; esac
else no zsh "没 zsh 或没有入口"; fi

echo "== python（PYTHONPATH，按名 import）=="
PY_ENTRY=""
for f in "$D/lib.python/resvg.abi3.so" "$D/lib.python/resvg.pyd" "$D/lib.python/resvg.so"; do
    [ -f "$f" ] && PY_ENTRY="$f" && break
done
if command -v python3 >/dev/null 2>&1 && [ -n "$PY_ENTRY" ]; then
    o=$(PYTHONPATH="$D/lib.python" python3 -c "
import resvg
print(resvg.render_svg(b'''$SVG''')[:4].hex().upper())
" 2>&1 | tail -1)
    case "$o" in 89504E47) ok python "PNG ✓（$(basename "$PY_ENTRY")）";; *) no python "$o";; esac
else no python "没 python3 或没有入口"; fi

echo "== node（NODE_PATH，按名 require）=="
if command -v node >/dev/null 2>&1 && [ -f "$D/lib.node/resvg.node" ]; then
    o=$(NODE_PATH="$D/lib.node" node -e "
const r = require('resvg').render_svg(process.argv[1]);
console.log((Buffer.isBuffer(r) ? 'buffer:' : 'notbuffer:') + Buffer.from(r).slice(0,4).toString('hex').toUpperCase());
" "$SVG" 2>&1 | tail -1)
    case "$o" in buffer:89504E47) ok node "PNG ✓（Buffer）";; *) no node "$o";; esac
else no node "没 node 或没有入口"; fi

echo "== lua（package.cpath，按名 require）=="
if command -v lua >/dev/null 2>&1 && [ -f "$D/lib.lua/resvg.so" ]; then
    o=$(lua -e "package.cpath = '$D/lib.lua/?.so'; local m = require('resvg'); local p = m.render_svg([[$SVG]]); local b = {string.byte(p,1,4)}; print(b[1]..','..b[2]..','..b[3]..','..b[4])" 2>&1 | head -2)
    case "$o" in 137,80,78,71) ok lua "PNG ✓";; *) no lua "$o";; esac
else no lua "没 lua 或没有入口"; fi

echo "== duckdb（LOAD 全路径；2.0 起要 .duckdb_extension 与 -unsigned）=="
DUCK="${DUCKDB:-duckdb}"
if command -v "$DUCK" >/dev/null 2>&1 && [ -f "$D/lib.duckdb/resvg.duckdb_extension" ]; then
    o=$("$DUCK" -no-agent -unsigned -noheader -list -c \
        "LOAD '$D/lib.duckdb/resvg.duckdb_extension'; select hex(render_svg('$SVG'));" 2>&1 | tail -1 | cut -c1-8)
    case "$o" in 89504E47*) ok duckdb "PNG ✓（$("$DUCK" --version 2>/dev/null | head -1)）";; *) no duckdb "$o";; esac
else no duckdb "没 duckdb（DUCKDB=<路径> 可指定）或没有入口"; fi

echo "== sqlite（loader 路径，按名 .load x-resvg）=="
SQ_ENTRY="$D/lib.sqlite/x-resvg$SO"
if command -v sqlite3 >/dev/null 2>&1 && [ -f "$SQ_ENTRY" ]; then
    o=$(printf ".load x-resvg\nselect hex(substr(render_svg('%s'),1,4));\n" "$SVG" \
        | env "$LIBPATH_VAR=$D/lib.sqlite" sqlite3 2>&1 | head -1)
    case "$o" in 89504E47) ok sqlite "PNG ✓（按名 .load x-resvg）";; *) no sqlite "$o";; esac
    # 全路径也要通（不经 loader 路径）
    o=$(printf ".load '%s'\nselect hex(substr(render_svg('%s'),1,4));\n" "$SQ_ENTRY" "$SVG" | sqlite3 2>&1 | head -1)
    case "$o" in 89504E47) ok sqlite "PNG ✓（全路径）";; *) no sqlite "全路径：$o";; esac
else no sqlite "没 sqlite3 或没有入口（${SQ_ENTRY}）"; fi

echo
echo "过 $PASS 个，败 $FAIL 个"
[ "$FAIL" -eq 0 ]
