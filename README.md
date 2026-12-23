# resvg —— 把「SVG → PNG」接成各宿主能直接调的能力

> 上游 **linebender/resvg** 的源码 vendored 在仓里（**零改动**），我们只编不改、不改名。
> 这里做的只有一件事：**把它的语义面暴露成 C 函数，再让各宿主按自己的习惯调它。**

## 能力

把一段 SVG 渲染成 PNG 字节。

## filetree

```
resvg/
├── README.md
├── build.sh               ← 容器构建（多平台）
├── matrix.sh              ← 矩阵
├── deps/                  ← sqlite 的头
├── test/                  ← 共享测试（容器里逐宿主）
└── 1.0.0-dev/
    ├── capability.json    ← 能力描述
    ├── core/c/src/core.c  ← **导出层**：契约 = 导出的函数签名
    ├── targets/           ← **每个 target 一份文件**
    │   ├── lua_resvg.c    ← require("resvg")
    │   ├── shell_resvg.c  ← bash + zsh 内建（同一份）
    │   ├── sqlite_resvg.c ← .load resvg.so
    │   ├── duckdb_resvg.c ← resvg.duckdb_extension
    │   ├── node_resvg.c   ← require("resvg")（node）
    │   └── python_resvg.c ← import resvg
    ├── test/              ← **每个 target 一份测试**
    │   ├── fixture/a.svg
    │   ├── lua_resvg.lua
    │   ├── shell_resvg.sh
    │   ├── zsh_resvg.sh
    │   ├── sqlite_resvg.sql
    │   ├── duckdb_resvg.sql
    │   ├── node_resvg.js
    │   ├── python_resvg.py
    │   └── run.sh
    ├── bench/             ← **进程内 vs CLI** 的时间对照
    │   ├── bench.lua · bench.sh · fixture.svg
    ├── docs/resvg.md      ← 样例文档（AI 的参考）
    └── sourcecode/        ← 上游源码（vendored，零改动）
```

## 跑通的例子（本机 macOS 实测）

### Lua

```lua
local resvg = require("resvg")

local f = io.open("a.svg"); local svg = f:read("*a"); f:close()
local png = resvg.render(svg)              -- PNG 字节（string）
local png2 = resvg.render(svg, { dpi = 144 })
```

实测：`resvg.render(svg)` ⇒ 878 字节，前四字节 `89 50 4e 47`（PNG 魔数）。

### shell（bash）

```sh
enable -f resvg.so resvg_render
resvg_render < a.svg > a.png          # PNG 写到 stdout
resvg_render --dpi 144 < a.svg > a.png
```

实测：`resvg_render < a.svg > a.png` ⇒ a.png 878 字节，魔数 `89504e47`。

### sqlite

```sql
.load ./resvg.so
SELECT resvg_render('<svg …/>');        -- PNG（blob）
SELECT resvg_render_dpi('<svg …/>', 144);
```

实测：`select resvg_render(…)` ⇒ 878 字节 blob，前四字节 `89 50 4e 47`。

## 性能：进程内 vs CLI（本机 macOS 实测）

渲染一次 20×10 的 SVG（50 次）：

| | 每次 |
|---|---|
| **进程内**（Lua → 导出层） | **0.09 ms** |
| **CLI**（上游自己的 `resvg` 二进制） | **5.6 ms** |

⇒ 进程内 **60×**；CLI 那 5.5 ms 是**起进程 + 动态链接 + 退出**的固定开销。

```sh
sh 1.0.0-dev/bench/bench.sh /path/to/resvg 50
```

## 契约（导出层导出的函数）

```c
int64_t resvg_render_png(const char* svg, size_t len, float dpi,
                         uint8_t* out, size_t cap);
```

- 字符串按 `(ptr, len)` 传；
- **两段式**：`out == NULL` ⇒ 只问需要多少字节；否则写入至多 `cap` 字节，返回实写长度；
- 错误一律**负码**（`-1` 参数错 / `-2` 解析失败 / `-3` 空图 / `-4` 找不到上游那份库）；
- **绝不 exit**；输出缓冲**由调用方分配**。

## 上游那份库怎么找

`libresvg.<ext>` 在**自己的 loader 路径上** ⇒ 导出层**按名 dlopen**它；
按名找不到时，再找**自己旁边**（我们与它住在同一个 `lib/` 里）。
**上游那份库不改名**（社区习惯，别的扩展可能按名依赖它）。

## 编与测（本机）

```sh
zig cc -shared -fPIC -O2 -target aarch64-macos -o out/lib/libx_resvg.dylib 1.0.0-dev/core/c/src/core.c
zig cc -shared -fPIC -O2 -target aarch64-macos -undefined dynamic_lookup \
    -I /opt/homebrew/opt/lua/include/lua -o out/lua/resvg.so   1.0.0-dev/targets/lua_resvg.c
zig cc -shared -fPIC -O2 -target aarch64-macos -undefined dynamic_lookup \
    -o out/shell/resvg.so 1.0.0-dev/targets/shell_resvg.c
zig cc -shared -fPIC -O2 -target aarch64-macos -undefined dynamic_lookup \
    -I 1.0.0-dev/deps -o out/sqlite/resvg.so 1.0.0-dev/targets/sqlite_resvg.c

sh 1.0.0-dev/test/run.sh      # 逐 target 跑（duckdb 需要 CLI：DUCKDB=/path/to/duckdb）
```
