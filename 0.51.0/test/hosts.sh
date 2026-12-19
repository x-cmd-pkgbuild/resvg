#!/bin/sh
# **逐个宿主验**：每个宿主一份入口（各自目录），同一份能力实现（lib/），
# 同一份上游那份库（lib/）—— 看各宿主能不能用。
#
# 用法：test/hosts.sh <dist 目录>
#   例：test/hosts.sh dist/macos-arm64
#
# 布局：
#   bin/resvg                上游的 CLI
#   lib/libresvg_core.*      我们的能力实现（薄壳）
#   lib/libresvg.*           上游那份库
#   lib.<宿主>/…             每个宿主一份入口
#
# 载荷：把一段 SVG 渲染成 PNG —— 验的是「输出是不是 PNG」（魔数 89504E47 ✓）
set -u

D="${1:?usage: hosts.sh <dist dir>}"
# **绝对路径** —— macOS 的 dlopen 拒绝相对路径（enable -f / zmodload / .load 都撞）
D="$(cd "$D" && pwd)"

# 能力实现与上游那份库在 lib/ ⇒ 入口靠这个 env 指过去（boot.sh 导出的同一个）
export XPKG_LIB_DIR="$D/lib"

# 各宿主的入口（文件名被宿主钉死的那些就叫 resvg.*）
pick() { # pick <dir> <名字...>
    d="$1"; shift
    for n in "$@"; do
        for f in "$d/$n.so" "$d/$n.dylib" "$d/$n.pyd"; do
            [ -f "$f" ] && { printf '%s' "$f"; return 0; }
        done
    done
    return 1
}

SHIM_BASH=$(pick "$D/lib.bash" resvg.bash) || SHIM_BASH=""
SHIM_ZSH=$(pick "$D/lib.zsh" resvg) || SHIM_ZSH=""
SHIM_SQLITE=$(pick "$D/lib.sqlite" resvg) || SHIM_SQLITE=""
SHIM_DUCKDB=$(pick "$D/lib.duckdb" resvg) || SHIM_DUCKDB=""
SHIM_PYTHON=$(pick "$D/lib.python" resvg) || SHIM_PYTHON=""
SHIM_NODE=$(pick "$D/lib.node" resvg.node) || SHIM_NODE=""
SHIM_LUA=$(pick "$D/lib.lua/5.4" resvg) || SHIM_LUA=""

SVG='<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>'
PASS=0; FAIL=0
ok(){ printf "  ✓ %-8s %s\n" "$1" "$2"; PASS=$((PASS+1)); }
no(){ printf "  ✗ %-8s %s\n" "$1" "$2"; FAIL=$((FAIL+1)); }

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

echo "== bash =="
if command -v bash >/dev/null 2>&1 && [ -n "$SHIM_BASH" ]; then
    o=$(printf '%s\n' "$SVG" | bash -c "enable -f '$SHIM_BASH' resvg && resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok bash "PNG ✓";; *) no bash "输出 $o";; esac
else no bash "没 bash 或没有入口"; fi

echo "== zsh =="
if command -v zsh >/dev/null 2>&1 && [ -n "$SHIM_ZSH" ]; then
    o=$(printf '%s\n' "$SVG" | zsh -c "module_path=('$(dirname "$SHIM_ZSH")'); zmodload resvg; resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok zsh "PNG ✓";; *) no zsh "输出 $o";; esac
else no zsh "没 zsh 或没有入口"; fi

echo "== sqlite =="
if command -v sqlite3 >/dev/null 2>&1 && [ -n "$SHIM_SQLITE" ]; then
    o=$(printf ".load '%s'\nselect hex(substr(render_svg('%s'),1,4));\n" "$SHIM_SQLITE" "$SVG" | sqlite3 2>&1 | head -1)
    case "$o" in 89504E47) ok sqlite "PNG ✓（全路径）";; *) no sqlite "$o";; esac
    # **按名加载**：把入口目录加进 loader 的搜索路径 ⇒ `.load resvg` 就能认
    if [ "$(uname -s)" = "Darwin" ]; then
        o=$(printf ".load resvg\nselect hex(substr(render_svg('%s'),1,4));\n" "$SVG" \
            | DYLD_LIBRARY_PATH="$(dirname "$SHIM_SQLITE")" sqlite3 2>&1 | head -1)
    else
        o=$(printf ".load resvg\nselect hex(substr(render_svg('%s'),1,4));\n" "$SVG" \
            | LD_LIBRARY_PATH="$(dirname "$SHIM_SQLITE")" sqlite3 2>&1 | head -1)
    fi
    case "$o" in 89504E47) ok sqlite "PNG ✓（**按名** .load resvg）";; *) no sqlite "按名：$o";; esac
else no sqlite "没 sqlite3 或没有入口"; fi

echo "== duckdb =="
if command -v duckdb >/dev/null 2>&1 && [ -n "$SHIM_DUCKDB" ]; then
    o=$(printf "LOAD '%s';\nselect hex(render_svg('%s'));\n" "$SHIM_DUCKDB" "$SVG" | duckdb -unsigned -noheader -list 2>&1 | tail -2 | head -1)
    case "$o" in 89504E47*) ok duckdb "PNG ✓";; *) no duckdb "$o";; esac
else no duckdb "没 duckdb 或没有入口"; fi

echo "== python =="
if command -v python3 >/dev/null 2>&1 && [ -n "$SHIM_PYTHON" ]; then
    o=$(cd "$(dirname "$SHIM_PYTHON")" && python3 -c "
import sys; sys.path.insert(0, '.')
import resvg
print(resvg.render_svg(b'''$SVG''')[:4].hex().upper())
" 2>&1 | tail -1)
    case "$o" in 89504E47) ok python "PNG ✓";; *) no python "$o";; esac
else no python "没 python3 或没有入口"; fi

echo "== node =="
if command -v node >/dev/null 2>&1 && [ -n "$SHIM_NODE" ]; then
    o=$(node -e "
const m = {exports:{}};
process.dlopen(m, '$SHIM_NODE');
const r = m.exports.render_svg(process.argv[1]);
console.log((Buffer.isBuffer(r) ? 'buffer:' : 'notbuffer:') + Buffer.from(r).slice(0,4).toString('hex').toUpperCase());
" "$SVG" 2>&1 | tail -1)
    case "$o" in buffer:89504E47) ok node "PNG ✓（Buffer）";; *) no node "$o";; esac
else no node "没 node 或没有入口"; fi

echo "== lua =="
if command -v lua >/dev/null 2>&1 && [ -n "$SHIM_LUA" ]; then
    o=$(cd "$(dirname "$SHIM_LUA")" && lua -e 'package.cpath = "./?.so"; local m = require("resvg"); local p = m.render_svg([[<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>]]); local b = {string.byte(p,1,4)}; print(b[1]..","..b[2]..","..b[3]..","..b[4])' 2>&1 | head -2)
    case "$o" in 137,80,78,71) ok lua "PNG ✓";; *) no lua "$o";; esac
else no lua "没有 lua 或没有入口"; fi

echo
echo "过 $PASS 个，败 $FAIL 个"
[ "$FAIL" -eq 0 ]
