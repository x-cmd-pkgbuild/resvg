# resvg v1.0.0-dev

> **这不是上游的官方二进制。** 这是从 [linebender/resvg](https://github.com/linebender/resvg)
> **v0.51.0 的源码**重编的 portable build（源码零改动）。
> 上游的 release 由作者自己发布。

**包版本从上游版本里独立出来了** —— `1.0.0-dev` 是我们自己的版本号（上游在包里记着：
`0.51.0`）。`-dev` 是**变体后缀**：默认就是 `-dev`（全套），另有 `-slim`（一个自足的文件）。

**tree 名** = `<os>.<arch>.<_build>`，第三位用 `0`（就一种 build，不写变体名）：
`darwin.arm64.0` / `darwin.x64.0` / `linux.arm64.0` / `linux.x64.0` / `win.x64.0`。

## 这一版改了什么

- **布局定案：各宿主独立目录、独立处理** —— 每个宿主一份入口，文件名按该宿主的规矩：

  ```
  bin/                          上游的 CLI（resvg、usvg）
  include/                      resvg.h（上游，零改动）+ xpkg.h（我们的 ABI）
  lib/                          实现层：libx_resvg.<ext>（core）+ libresvg.<ext>（上游那份库）
  lib.shell/resvg.so            bash + zsh 合的一份
  lib.python/resvg.abi3.so      （Windows：resvg.pyd）
  lib.node/resvg.node
  lib.lua/resvg.so
  lib.duckdb/resvg.duckdb_extension
  lib.sqlite/x-resvg.<ext>
  ```

- **入口名 = 能力名**，只有 sqlite 那份带 `x-` 前缀 —— 它要上 loader 路径，
  名字不得与上游那份库撞。
- **上游那份库不改名**（社区习惯，别的扩展可能按名字依赖它）；
  **入口的 basename 不得等于上游那份库的 basename**，撞了给入口加前缀。
- **core 改名** `libresvg_core.*` → `libx_resvg.*` —— 我们的是我们的，社区的是社区的。
- **core 用 C 写**（原先是 Rust + std）—— 地板是**语言的运行时**，不是我们写的代码：
  Rust+std 的 core 光 std 就 129 KB(xz)，C 只要 2.5 KB(xz)。我们这层（core + 六个入口）
  从占 spinip 本体（378 KB）的 54% 降到 7%。四个实现都逐宿主验过（Rust+std / Rust+no_std /
  Zig / C）。调研报告：`x-cmd-pkgbuild/mneme` issue #2。
- **可复现 build** —— 镜像按 digest 钉死、node 头按版本钉死、Rust `--remap-path-prefix`、
  `SOURCE_DATE_EPOCH` 固定 mtime、容器里 GNU tar（`--sort=name --owner=0 --group=0 --format=gnu`）。
  自检：`sh test/repro.sh` ⇒ 连编两遍逐文件 sha256 一致 ✓
- **入口怎么找到 core：相对位置，零环境变量** —— 自己旁边 → 一层层往上，
  每层试 `<这一层>/` 与 `<这一层>/lib/`。core 旁边就是上游那份库。
- **bash + zsh 合成一份** —— 两者认同一个文件名 `resvg.so`，入口符号不冲突。
- **duckdb 只支持 2.x** —— 入口叫 `resvg.duckdb_extension`（2.0 非此后缀直接拒载），
  头文件换成 2.0.1 的，footer 里记 C API 版本 v1.5.6；**1.x 放弃**。
- **Windows 三条**：加载补 `LOAD_WITH_ALTERED_SEARCH_PATH`（否则被加载的 DLL 找不到
  自己同目录的依赖）；不编 zsh 与 lua（未定义符号过不了 PE 链接）；
  磁盘上要只有一份得靠硬链接（x-cmd 的 `ln -s` 在 Windows 退化成 copy）。
- **清单** —— `meta.tt.json`（包级）+ `version.tt.json`（版本级）：x-cmd pkg 那套格式
  另加 xpkg 的字段（`core` / `slots` / `entry` / `upstream` / `artifacts[]`）。
- **runtime 不再猜上游那份库叫什么** —— 只认构建时给的那个名字。

## 实测（逐宿主）

| 宿主 | macOS arm64 | Linux arm64 | Windows |
|---|---|---|---|
| 命令行（上游自己的） | ✓ PNG 92 字节 | ✓ | 编得过，验不了 |
| bash（3.2.57 / 5.2.21） | ✓ | ✓ | |
| zsh（5.9） | ✓ | ✓ | |
| python（`import resvg`） | ✓ bytes | ✓ | |
| node（`require('resvg')`） | ✓ **Buffer** | ✓ | |
| lua（`require("resvg")`） | ✓ | ✓ | |
| duckdb 2.0.1（`LOAD`） | ✓ | ✓ | |
| sqlite（按名 `.load x-resvg` + 全路径） | ✓ | ✓ | |
| | **9/9** | **9/9** | |

**全程不给 core 设任何环境变量** —— 入口靠 `../lib/` 找到 core。
测试里那些 env 是**宿主自己的搜索路径**（PYTHONPATH / NODE_PATH / module_path / loader 路径）。

**bash + zsh 合并的实验**：同一份 `.so` 里同时有 `resvg_struct` 与 `setup_` 那一组，
macOS bash 3.2.57 + zsh 5.9、Linux bash 5.2.21 + zsh 5.9 都能加载并出 PNG。

## 体积

| 平台 | tar.xz |
|---|---|
| darwin.arm64.zig | 3.1 MB |
| darwin.x64.zig | 3.5 MB |
| linux.arm64.zig | 1.7 MB |
| linux.x64.zig | 2.0 MB |
| win.x64.zig | 3.5 MB |

## 没验的

- **Windows**：能编，但按名加载、duckdb 的元数据尾在 PE 上都没验过。
- **macOS x64 / Linux x64**：编了，没逐宿主验。
- **bash 4.x**：本机与容器里都没有 4.x（3.2 与 5.2 都验过）。
- **duckdb 按名 `LOAD resvg`**：验的是 `LOAD '<全路径>'`；走 `extension_directories` 的按名
  加载没验。

## 相关

- 格式规范：`zilu-sh/mneme` `wiki/02-架构设计/xpkg-manifest.md`
- 这一轮的讨论与定案：`zilu-sh/mneme` `story/2026/12/21/08-55-15-xpkg-目录与命名定案/`
- 设计 HQ：`x-cmd-pkgbuild/mneme`
