# boot.sh —— x-cmd 在会话启动时 source 它（每个包都可以带一个）
#
# x-cmd .source 它时已经给了我们这些环境变量：
#   ___X_CMD_PKG___META_TGT      包的绝对目录
#   ___X_CMD_PKG___META_NAME     包名
#   ___X_CMD_PKG___META_VERSION  版本
#   ___X_CMD_PKG___META_OS       os
#   ___X_CMD_PKG___META_ARCH     arch
#
# 我们在这里做三件事：
#   ① **XPKG_LIB_DIR** —— 能力实现与上游那份库在哪儿（入口 dlopen 它们靠这个）
#   ② **各宿主的搜索路径** —— 让宿主能**按名**找到自己的那份入口
#      （sqlite ⇒ loader 的搜索路径；python ⇒ PYTHONPATH；lua ⇒ LUA_CPATH）
#   ③ 路径全是**运行时算的** ⇒ 整棵树可以搬（产物里一个字都没写死）

TGT="${___X_CMD_PKG___META_TGT:?boot.sh 要在 x-cmd 里跑（没有 META_TGT）}"

# ① 能力实现 + 上游那份库
XPKG_LIB_DIR="$TGT/lib"
export XPKG_LIB_DIR

# ② **不加 LD_LIBRARY_PATH** ——
#   它是**整个进程的 loader 搜索路径** ⇒ 影响所有进程、所有 dlopen；
#   而且各 pkg 的入口目录都堆上去 ⇒ 同名必撞（谁先命中谁赢）。
#   ⇒ sqlite / duckdb 先走**全路径**（`.load <路径>/resvg.so` ✓ 实测可用）；
#   ⇒ 若哪天要「按名」，正确的位置是 **x-cmd 的 pkg metadata**（它已有 path.lib 机制），
#   ⇒ 不是我们在 boot.sh 里偷偷加。

# python 的入口目录 ⇒ PYTHONPATH（`import resvg` 就能认）
if [ -d "$TGT/lib.python" ]; then
    PYTHONPATH="$PYTHONPATH:$TGT/lib.python"
    export PYTHONPATH
fi

# lua 的入口目录 ⇒ LUA_CPATH（`require("resvg")` 就能认）
if [ -d "$TGT/lib.lua" ]; then
    for d in "$TGT"/lib.lua/*/; do
        [ -d "$d" ] || continue
        LUA_CPATH="$LUA_CPATH;${d%/}/?.so"
    done
    export LUA_CPATH
fi
