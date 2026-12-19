#!/bin/sh
# **逐个宿主验**：同一份 shim（resvg.so）+ 同一份 core，看各宿主能不能用。
#
# 用法：test/hosts.sh <dist 目录>
#   例：test/hosts.sh dist/macos-arm64
#
# 载荷：把一段 SVG 渲染成 PNG —— 验的是「输出是不是 PNG」（魔数 89504E47 ✓）
set -u

D="${1:?usage: hosts.sh <dist dir>}"
# **绝对路径** —— macOS 的 dlopen 拒绝相对路径（enable -f / zmodload / .load 都撞）
D="$(cd "$D" && pwd)"
CORE="$D/libresvg_core.so"
[ -f "$CORE" ] || CORE="$D/libresvg_core.dylib"
[ -f "$CORE" ] || CORE="$D/resvg_core.dll"
SHIM="$D/resvg.so"
export XPKG_CORE_SORT="$(cd "$D" && pwd)/$(basename "$CORE")"

SVG='<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>'
PASS=0; FAIL=0
ok(){ printf "  ✓ %-8s %s\n" "$1" "$2"; PASS=$((PASS+1)); }
no(){ printf "  ✗ %-8s %s\n" "$1" "$2"; FAIL=$((FAIL+1)); }

echo "== 命令行（resvg 自己）=="
if [ -x "$D/resvg" ] || [ -f "$D/resvg.exe" ]; then
    printf '%s' "$SVG" > /tmp/xpkg-t.svg
    if "$D/resvg" /tmp/xpkg-t.svg /tmp/xpkg-t.png >/dev/null 2>&1 && [ -s /tmp/xpkg-t.png ]; then
        ok cli "PNG $(wc -c < /tmp/xpkg-t.png | tr -d ' ') 字节"
    else no cli "跑不出 PNG"; fi
else no cli "没有 CLI"; fi

echo "== bash =="
if command -v bash >/dev/null 2>&1; then
    o=$(printf '%s\n' "$SVG" | bash -c "enable -f '$SHIM' resvg && resvg" 2>&1 | head -c 4 | xxd -p)
    case "$o" in 89504e47) ok bash "PNG ✓";; *) no bash "输出 $o";; esac
else no bash "没 bash"; fi

echo "== zsh =="
if command -v zsh >/dev/null 2>&1; then
    o=$(printf '%s\n' "$SVG" | zsh -c "module_path=('$(dirname "$SHIM")'); zmodload resvg; resvg" 2>&1 | head -c 4 | xxd -p)
    case "$o" in 89504e47) ok zsh "PNG ✓";; *) no zsh "输出 $o";; esac
else no zsh "没 zsh"; fi

echo "== sqlite =="
if command -v sqlite3 >/dev/null 2>&1; then
    o=$(printf ".load '%s'\nselect hex(substr(render_svg('%s'),1,4));\n" "$SHIM" "$SVG" | sqlite3 2>&1 | head -1)
    case "$o" in 89504E47) ok sqlite "PNG ✓";; *) no sqlite "$o";; esac
else no sqlite "没 sqlite3"; fi

echo "== python =="
if command -v python3 >/dev/null 2>&1; then
    o=$(cd "$D" && python3 -c "
import sys; sys.path.insert(0, '.')
import resvg
print(resvg.render_svg(b'''$SVG''')[:4].hex().upper())
" 2>&1 | tail -1)
    case "$o" in 89504E47) ok python "PNG ✓";; *) no python "$o";; esac
else no python "没 python3"; fi

echo "== node =="
if command -v node >/dev/null 2>&1; then
    o=$(cd "$D" && node -e "
const m = {exports:{}};
process.dlopen(m, '$SHIM');
const r = Buffer.from(m.exports.render_svg(process.argv[1]));
console.log(r.slice(0,4).toString('hex').toUpperCase());
" "$SVG" 2>&1 | tail -1)
    case "$o" in 89504E47) ok node "PNG ✓";; *) no node "$o";; esac
else no node "没 node"; fi

echo "== lua =="
if command -v lua >/dev/null 2>&1 && [ -f "$D/lua5.4/resvg.so" ]; then
    o=$(cd "$D/lua5.4" && lua -e 'local m = require("resvg"); local p = m.render_svg([[<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>]]); local b = {string.byte(p,1,4)}; print(b[1]..","..b[2]..","..b[3]..","..b[4])' 2>&1 | head -2)
    case "$o" in 137,80,78,71) ok lua "PNG ✓";; *) no lua "$o";; esac
else no lua "没有 lua 或没有桥"; fi

echo
echo "过 $PASS 个，败 $FAIL 个"
[ "$FAIL" -eq 0 ]
