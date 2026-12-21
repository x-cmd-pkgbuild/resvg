# resvg —— pkg 试点

> **SVG 渲染器**，按 `x-cmd-pkgbuild` 的 so 包装层打包：
> **五个平台 build + 每宿主一份入口**（sqlite / bash+zsh / zsh / duckdb / node / python / lua）。

## 载荷

**把一段 SVG 渲染成 PNG。**

## 布局（version 平铺）

```
1.0.0+dev/
├── sourcecode/     上游源码 vendored（linebender/resvg v0.51.0，不联网、不引 git，零改动）
├── capability.json 能力描述：能力名 + 槽位 + 载荷形状 + core + 上游
├── core/           能力本体（**C** cdylib，导出 xpkg 的 vtable + 描述符）
├── core-rust/      参考实现（Rust + std，带 cargo 单测）
├── core-nostd/     实验：Rust no_std（自己写分配器 / dlopen / PNG 容器）
├── core-zig/       实验：Zig
├── shim/
│   ├── xpkg_core.h   能力侧的类型（core 与 runtime 共用这一份）
│   ├── xpkg_dl.h     动态加载的可移植封装
│   └── runtime/      **宿主入口的模板 + 通用 runtime**（每能力共用）
├── tools/          胶水生成器（gen_glue.py）+ 清单生成器（gen_manifest.py）
├── build.sh        构建
├── matrix.sh       矩阵
└── test/           逐宿主验证（本机 + Linux 容器）
```

**宿主入口不再手写**：`tools/gen_glue.py` 按 `capability.json` 生成胶水
（`glue/`，不进仓），胶水 include `shim/runtime/` 里的模板
⇒ **加一个能力只需要写 core，不用碰 C。**

## 产物布局（一个包，四种角色）

```
bin/                       上游自己的 CLI（resvg、usvg）
include/                   resvg.h（上游的 C API，零改动）+ xpkg.h（我们的 ABI）
lib/                       实现层：libx_resvg.<ext>（core）+ libresvg.<ext>（上游那份库）
lib.shell/resvg.so         bash + zsh 合的一份
lib.python/resvg.abi3.so   （Windows：resvg.pyd）
lib.node/resvg.node
lib.lua/resvg.so           lua 桥（单独一份内容：lua_* 是未定义符号）
lib.duckdb/resvg.duckdb_extension
lib.sqlite/x-resvg.<ext>   sqlite 那份带 `x-` 前缀（它要上 loader 路径，不能与上游那份库同名）
```

**入口靠相对位置找 core** —— 自己旁边 → 一层层往上，每层试 `<这一层>/` 与 `<这一层>/lib/`
⇒ **零环境变量**（`XPKG_CORE_PATH` / `XPKG_LIB_DIR` 只是调试用的逃生口）。

## core 的四种实现

| 目录 | 语言 | 角色 |
|---|---|---|
| `core/` | **C** | **默认（发出去的那份）** |
| `core-rust/` | Rust + std | 参考实现（带 cargo 单测：反预乘后的像素） |
| `core-nostd/` | Rust no_std | 实验：自己写分配器 / dlopen / PNG 容器 |
| `core-zig/` | Zig | 实验：`std.DynLib` + 自己拼 PNG 容器 |

切换：`CORE_LANG=c|rust|zig|nostd`（默认 `c`）。

**为什么是 C**：地板是**语言的运行时**，不是我们写的代码 —— Rust+std 的 core 光 std 就
129 KB(xz)，C 只要 2.5 KB(xz)；我们这层不能比被包裹的东西还大（拿 spinip 的 378 KB 当尺子：
Rust+std 占 54%，C 占 7%）。core 的语言也不能跟着上游走 —— 上游是 Rust 就会把 std 拉回来。

调研报告与决策：**`x-cmd-pkgbuild/mneme` issue #2**
（story：`x-cmd-pkgbuild/mneme` `story/2026/12/21/03-48-40-core-语言选型/`）。

## 现状

- ✅ **core**（C）：导出 vtable + 描述符（能力名、槽位、**载荷形状**）
- ✅ **runtime**：每宿主一份模板 + 一份通用 runtime；载荷按声明呈现
  （node 给 **Buffer**、sqlite 给 **blob**、python 给 bytes）
- ✅ **清单**：`meta.tt.json`（包级）+ `version.tt.json`（版本级），自动生成
- ✅ **矩阵**：五个平台 build（macos arm64/x64 · linux arm64/x64 · windows x64）
- ✅ **实测**：macOS arm64 与 Linux arm64（容器）各 **9/9** ✓
  （CLI / bash / zsh / python / node / lua / duckdb 2.0.1 / sqlite 的按名与全路径）
- ✅ **体积**：我们这层（core + 六个入口）压缩后 25 KB —— 占 spinip 本体的 7%

⬜ 还没做完：Windows 只能编不能验（本机没有 Windows 宿主，且 Windows 上不编 lua 桥）；
macOS x64 / Linux x64 没逐宿主验；duckdb 按名 `LOAD`（走 `extension_directories`）没验；
release 还没发（tar.xz 已出）。

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定、决策记录都在那儿）
- `zilu-sh/mneme`（`feat/xpkg`）—— zilu 侧的来龙去脉（目录与命名的定案、宿主矩阵）
