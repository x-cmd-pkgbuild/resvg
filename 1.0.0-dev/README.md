# resvg —— SVG 渲染器（xpkg 能力包）

**能力名** `resvg` · **槽位** `render_svg`（进：文本 · 出：字节）
**包版本** `1.0.0-dev` · **上游**：linebender/resvg **v0.51.0**

> **这不是上游的官方二进制。** 这是从 [linebender/resvg](https://github.com/linebender/resvg)
> **v0.51.0 的源码**重编的 portable build（源码零改动，vendored 在仓里）。
> 上游的 release 由作者自己发布；构建配方与差异见下面。

## 包里有什么

**各宿主独立目录、独立处理** —— 每个宿主一份入口，文件名按该宿主的规矩。
唯一的例外是 bash 与 zsh：两者认同一个文件名 `resvg.so`，实测能合成一份
（`lib.shell/`）。

```
bin/                            上游自己的 CLI（resvg、usvg）
include/                        头文件
├── resvg.h                       上游的 C API（零改动）
└── xpkg.h                        我们的 xpkg ABI（vtable / 描述符 / 槽位表）
lib/                            实现层
├── libx_resvg.<ext>              我们的能力实现（core，薄壳，走上游的 C API）
└── libresvg.<ext>                上游那份库（社区的代码，我们只编不改）
lib.shell/resvg.so              ┐  bash + zsh 合的一份（实测两版 bash 与 zsh 都能加载；
lib.python/resvg.abi3.so        │   Windows 上只有 bash 段）
lib.node/resvg.node             │  每宿主一份入口
lib.lua/resvg.so                │  （Windows：python 是 resvg.pyd；不编 zsh 与 lua）
lib.duckdb/resvg.duckdb_extension │
lib.sqlite/x-resvg.<ext>        ┘
```

**两条规矩**：

1. **入口名 = 能力名**；只有 sqlite 那份带 `x-` 前缀 —— 它要上 loader 路径，
   名字不能与上游那份库撞。
2. **上游那份库不改名**（社区习惯，而且别的扩展可能按名字依赖它）；
   **入口的 basename 不得等于上游那份库的 basename**，撞了给入口加前缀。

## 怎么用

| 宿主 | 入口 | 怎么找到它 | 怎么调 |
|---|---|---|---|
| bash | `lib.shell/resvg.so` | 全路径 | `enable -f <路径>/lib.shell/resvg.so resvg`，然后 `resvg < in.svg > out.png` |
| zsh | `lib.shell/resvg.so` | shell 内设 `module_path`（`MODULE_PATH` 环境变量被忽略，全路径也不认） | `zmodload resvg` |
| python | `lib.python/resvg.abi3.so` | `PYTHONPATH` | `import resvg; resvg.render_svg(b'<svg …/>')` → bytes |
| node | `lib.node/resvg.node` | `NODE_PATH` | `require('resvg').render_svg('<svg …/>')` → Buffer |
| lua | `lib.lua/resvg.so` | `package.cpath` | `require("resvg").render_svg('<svg …/>')` |
| duckdb | `lib.duckdb/resvg.duckdb_extension` | 消费者把目录配进 `extension_directories` | `LOAD resvg;`（未签名要 `-unsigned`） |
| sqlite | `lib.sqlite/x-resvg.<ext>` | loader 路径（`LD_LIBRARY_PATH` / `DYLD_LIBRARY_PATH` / `PATH`） | `.load x-resvg` |

上游自己的命令行照旧：`./bin/resvg input.svg output.png`。

## 各平台各宿主，行不行

CI（GitHub Actions，windows-latest / ubuntu / macOS）实测：

| 宿主 | linux | macOS | Windows |
|---|---|---|---|
| bash | ✓ | ✓ | ✗ **宿主限制**：MSYS / Git Bash 的 bash 没编 dlopen ⇒ `enable -f` 用不了 |
| zsh | ✓ | ✓ | ✗ 我们不编（zsh 的弱符号过不了 PE 链接）|
| python | ✓ `resvg.abi3.so` | ✓ | ✓ `resvg.pyd` |
| node | ✓ | ✓ | ✓ |
| lua | ✓ | ✓ | ✗ 不编（未定义符号过不了 PE 链接）|
| duckdb | ✓ | ✓ | ✓（全路径 `LOAD`；按名要配 `extension_directories`，还没验）|
| sqlite | ✓ | ✓ | ✓（按名 `.load x-resvg`、全路径都通）|

⇒ **Windows 上能用的是 python / node / sqlite / duckdb**；shell 那两个用不了
（一个是我们不编，一个是宿主不支持）。

**Windows 上那份 shell 入口仍然留着**（现在没人能用）—— 后面可能要自己编
bash 与 zsh（那时的 bash 带 dlopen）⇒ 位置留着，不删。

**macOS 上 zsh 的后缀有两派**（实测）：系统的 zsh 只认 `resvg.so`，brew 的 zsh
只认 `resvg.bundle`（后缀是 zsh **编译期**定的 `DL_EXT`）⇒ **我们两个名字都放**
（`lib.shell/resvg.so` 与 `lib.shell/resvg.bundle`，**硬链**：同一 inode ⇒ 磁盘一份、
tar 里也一份）⇒ 两种 zsh 都能按名加载。

## 入口怎么找到 core

**靠相对位置，不靠环境变量。** 入口在 `lib.<宿主>/`、core 在 `lib/`：

```
自己旁边 → 一层层往上，每层试 <这一层>/ 与 <这一层>/lib/
```

⇒ 只要 `lib/` 与 `lib.<宿主>/` 同级，一步命中。core 旁边就是上游那份库，
core 自己按路径 dlopen 它。零环境变量（`XPKG_CORE_PATH` / `XPKG_LIB_DIR` 是调试用的逃生口）。

## 清单

`meta.tt.json`（包级）与 `version.tt.json`（版本级）—— 照 x-cmd pkg 那套格式，
另加 xpkg 的字段（`core` / `slots` / `entry` / `upstream` / `artifacts[]`）。
格式规范见 `zilu-sh/mneme` 的 `wiki/02-架构设计/xpkg-manifest.md`。

## 构建配方

| | |
|---|---|
| 上游源码 | linebender/resvg **v0.51.0**（vendored，零改动） |
| features | 上游默认（`svgz` `text` `system-fonts` `memmap-fonts` `raster-images`） |
| 工具链 | Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0（容器内交叉编） |
| 目标 | linux-gnu（arm64/x64）· macos（arm64/x64）· windows-gnu（x64） |

**与上游 release 的差异**（都是构建层面，不是源码层面）：

- **Linux**：我们动态链 glibc，最低要求 **GLIBC_2.30**；上游在 ubuntu-24.04 上编，最低 GLIBC_2.39
  ⇒ 我们的下限更低，但都不是 musl-static（很老的发行版仍要自己编一份）。
- **Windows**：我们是 mingw/UCRT（依赖系统的 UCRT DLL）；上游是 MSVC + 静态 CRT。
- **macOS**：我们是 Linux 上交叉编的；上游是 macOS runner 上原生编的。

**Windows 上不编 zsh 与 lua**：zsh 的两个弱符号、lua 桥的未定义符号都过不了 PE 链接。

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定）
- `zilu-sh/mneme`（`feat/xpkg`）—— 一份 core + 一份 runtime、双 vtable、宿主矩阵
