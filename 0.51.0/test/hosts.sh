#!/bin/sh
# **逐个宿主验**：同一份 shim（lib/resvg.so）+ 同一份 core（lib/libresvg_core.*），
# 看各宿主能不能用。
#
# 用法：test/hosts.sh <dist 目录>
#   例：test/hosts.sh dist/macos-arm64
#
# **不设 XPKG_CORE_PATH** —— 验的是「shim 能自己找到 core」（core 就在旁边）。
# 载荷：把一段 SVG 渲染成 PNG —— 验的是「输出是不是 PNG」（魔数 89504E47 ✓）
set -u

D="${1:?usage: hosts.sh <dist dir>}"
# **绝对路径** —— macOS 的 dlopen 拒绝相对路径（enable -f / zmodload / .load 都撞）
D="$(cd "$D" && pwd)"

# shim：linux/macos 是 .so，windows 是 .pyd
SHIM=""
for f in "$D/lib/resvg.so" "$D/lib/resvg.pyd" "$D/lib/resvg.dylib"; do
    [ -f "$f" ] && SHIM="$f" && break
done

# core：cargo 产出的名字
CORE=""
for f in "$D/lib/libresvg_core.so" "$D/lib/libresvg_core.dylib" "$D/lib/resvg_core.dll"; do
    [ -f "$f" ] && CORE="$f" && break
done

# lua 桥：按 ABI 档分目录
LUA_DIR="$D/lib/lua/5.4"
LUA_SHIM=""
for f in "$LUA_DIR/resvg.so" "$LUA_DIR/resvg.pyd"; do
    [ -f "$f" ] && LUA_SHIM="$f" && break
done

SVG='<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>'
PASS=0; FAIL=0
ok(){ printf "  ✓ %-8s %s\n" "$1" "$2"; PASS=$((PASS+1)); }
no(){ printf "  ✗ %-8s %s\n" "$1" "$2"; FAIL=$((FAIL+1)); }

if [ -z "$SHIM" ]; then
    echo "✗ $D/lib 里没有 shim（resvg.so / resvg.pyd）"
    exit 1
fi
if [ -z "$CORE" ]; then
    echo "✗ $D/lib 里没有 core"
    exit 1
fi

echo "== 命令行（上游自己的 CLI）=="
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
if command -v bash >/dev/null 2>&1; then
    o=$(printf '%s\n' "$SVG" | bash -c "enable -f '$SHIM' resvg && resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok bash "PNG ✓";; *) no bash "输出 $o";; esac
else no bash "没 bash"; fi

echo "== zsh =="
if command -v zsh >/dev/null 2>&1; then
    o=$(printf '%s\n' "$SVG" | zsh -c "module_path=('$(dirname "$SHIM")'); zmodload resvg; resvg" 2>&1 | head -c 4 | od -An -tx1 | tr -d ' \n')
    case "$o" in 89504e47) ok zsh "PNG ✓";; *) no zsh "输出 $o";; esac
else no zsh "没 zsh"; fi

echo "== sqlite =="
if command -v sqlite3 >/dev/null 2>&1; then
    o=$(printf ".load '%s'\nselect hex(substr(render_svg('%s'),1,4));\n" "$SHIM" "$SVG" | sqlite3 2>&1 | head -1)
    case "$o" in 89504E47) ok sqlite "PNG ✓";; *) no sqlite "$o";; esac
else no sqlite "没 sqlite3"; fi

echo "== duckdb =="
if command -v duckdb >/dev/null 2>&1; then
    # duckdb 1.4 的 CLI **没有 .load 命令** ⇒ 用 SQL 的 LOAD
    # （我们的扩展没签名 ⇒ 要 -unsigned）
    # 载荷是 bytes ⇒ duckdb 侧是 BLOB ⇒ 用 hex() 整个转（substr 不吃 BLOB）
    o=$(printf "LOAD '%s';\nselect hex(render_svg('%s'));\n" "$SHIM" "$SVG" \
        | duckdb -unsigned -noheader -list 2>&1 | tail -2 | head -1)
    case "$o" in 89504E47*) ok duckdb "PNG ✓";; *) no duckdb "$o";; esac
else no duckdb "没 duckdb"; fi

echo "== python =="
if command -v python3 >/dev/null 2>&1; then
    o=$(cd "$D/lib" && python3 -c "
import sys; sys.path.insert(0, '.')
import resvg
print(resvg.render_svg(b'''$SVG''')[:4].hex().upper())
" 2>&1 | tail -1)
    case "$o" in 89504E47) ok python "PNG ✓";; *) no python "$o";; esac
else no python "没 python3"; fi

echo "== node =="
if command -v node >/dev/null 2>&1; then
    # 载荷是 bytes ⇒ 期望拿到 **Buffer**（这是「形状要声明」的用处）
    o=$(cd "$D/lib" && node -e "
const m = {exports:{}};
process.dlopen(m, '$SHIM');
const r = m.exports.render_svg(process.argv[1]);
console.log((Buffer.isBuffer(r) ? 'buffer:' : 'notbuffer:') + Buffer.from(r).slice(0,4).toString('hex').toUpperCase());
" "$SVG" 2>&1 | tail -1)
    case "$o" in buffer:89504E47) ok node "PNG ✓（Buffer）";; *) no node "$o";; esac
else no node "没 node"; fi

echo "== lua =="
if command -v lua >/dev/null 2>&1 && [ -n "$LUA_SHIM" ]; then
    o=$(cd "$LUA_DIR" && lua -e 'local m = require("resvg"); local p = m.render_svg([[<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>]]); local b = {string.byte(p,1,4)}; print(b[1]..","..b[2]..","..b[3]..","..b[4])' 2>&1 | head -2)
    case "$o" in 137,80,78,71) ok lua "PNG ✓";; *) no lua "$o";; esac
else no lua "没有 lua 或没有桥"; fi

echo
echo "过 $PASS 个，败 $FAIL 个"
[ "$FAIL" -eq 0 ]
