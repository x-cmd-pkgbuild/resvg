#!/usr/bin/env python3
"""从**能力描述**生成宿主胶水 —— 这就是「shim 模板化」的那一步。

**为什么**：能力是原子，一个能力只该写 **core**（能力本体）；
宿主入口（bash/zsh/python/sqlite/duckdb/node/lua）是**模板**，
由这里按能力描述生成 —— 换能力时，**宿主那一层一个字都不用改**。

生成四个文件：
    <cap>_defs.h   能力名 / 槽位表（X 宏）—— 被所有宿主段 include
    <cap>.c        多宿主那份 .so（shell + python + sqlite + duckdb）
    <cap>_node.c   node 段（单独一个编译单元：需要 node 的头）
    <cap>_lua.c    lua 桥（单独一个 .so：lua_* 是未定义符号）

用法：
    tools/gen_glue.py <能力描述.json> <输出目录>
    例：tools/gen_glue.py capability.json glue
"""

import json
import pathlib
import sys

SHAPES = {"text": "XPKG_SHAPE_TEXT", "bytes": "XPKG_SHAPE_BYTES"}

HOSTS_MAIN = ["host_shell.c", "host_python.c", "host_sqlite.c", "host_duckdb.c"]


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    spec_path = pathlib.Path(argv[1])
    outdir = pathlib.Path(argv[2])
    spec = json.loads(spec_path.read_text())

    cap = spec["capability"]
    core = spec["core"]
    slots = spec["slots"]
    if not slots:
        print(f"{spec_path}: 没有槽位")
        return 1
    primary = spec.get("primary", slots[0]["name"])
    if primary not in [s["name"] for s in slots]:
        print(f"{spec_path}: 主槽位 {primary} 不在槽位表里")
        return 1

    outdir.mkdir(parents=True, exist_ok=True)

    STD = "#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n\n"

    slot_macro = " ".join(
        f'X({s["name"]}, {SHAPES[s["in"]]}, {SHAPES[s["out"]]})' for s in slots
    )

    defs = f"""/* **自动生成** —— 别手改。
 * 改 {spec_path.name} 再重新生成：tools/gen_glue.py {spec_path.name} {outdir}
 */
#ifndef XPKG_DEFS_H
#define XPKG_DEFS_H

/* 能力名 —— 既是宿主入口符号的前缀（bash 的 <name>_struct），
 * 也是 core 文件名的基准（lib<core_basename>.so）。 */
#define XPKG_CAP_NAME {cap}
#define XPKG_CAP_STR "{cap}"
#define XPKG_CORE_BASENAME {core}
#define XPKG_CORE_BASENAME_STR "{core}"

/* 主槽位 —— 不带参数时用它 */
#define XPKG_PRIMARY_SLOT {primary}
#define XPKG_PRIMARY_SLOT_STR "{primary}"

/* 槽位表：X(名字, 进形状, 出形状) */
#define XPKG_SLOT_LIST(X) {slot_macro}

#endif
"""
    (outdir / f"{cap}_defs.h").write_text(defs)

    main_c = f"""/* **自动生成** —— 别手改（见 {cap}_defs.h） */
#include "{cap}_defs.h"
{STD}#include "runtime/xpkg_runtime.h"
#include "xpkg_dl.h"
""" + "".join(f'#include "runtime/{h}"\n' for h in HOSTS_MAIN)
    (outdir / f"{cap}.c").write_text(main_c)

    node_c = f"""/* **自动生成** —— 别手改（见 {cap}_defs.h） */
#include "{cap}_defs.h"
{STD}#include "runtime/host_node.c"
"""
    (outdir / f"{cap}_node.c").write_text(node_c)

    lua_c = f"""/* **自动生成** —— 别手改（见 {cap}_defs.h） */
#include "{cap}_defs.h"
{STD}#include "runtime/host_lua.c"
"""
    (outdir / f"{cap}_lua.c").write_text(lua_c)

    print(f"{cap}: {len(slots)} 个槽位 → {outdir}/{cap}_defs.h 等 4 个文件")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
