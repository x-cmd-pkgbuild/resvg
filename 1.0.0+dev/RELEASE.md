# resvg v0.51.1

> **这不是上游的官方二进制。** 这是从 [linebender/resvg](https://github.com/linebender/resvg)
> **v0.51.0 的源码**重编的 portable build（源码零改动）。
> 上游的 release 由作者自己发布。

## 这一版改了什么

- **产物按角色分层** —— `bin/`（上游自己的 CLI：**resvg** 与 **usvg**）与
  `lib/`（能力本体 `libresvg_core.*` + 各宿主 shim + `lib/lua/5.4/` 的 lua 桥）。
  以前是平铺的一个目录，可执行文件与共享库混在一起。
- **core 就在 shim 旁边** —— 不用再设环境变量：shim 用 `dladdr` / `GetModuleFileName`
  拿自己的路径，一层层往上找 core。
- **宿主入口改成模板** —— 每个能力只写 core；宿主那一层是模板（`shim/runtime/`）
  + 由 `capability.json` 生成的胶水。
- **载荷形状由能力声明** —— core 导出描述符（能力名 + 槽位 + 进/出形状），
  宿主按声明给结果：**node 给 Buffer**、sqlite 给 blob、python 给 bytes。
  （v0.51.0 的 node 宿主是坏的：NAPI 的 string 装不下二进制。）
- **lua 桥进包了** —— v0.51.0 的五个包里**都没有** lua 桥（README 写了怎么用，包里却没有）。
  这一版的桥不依赖任何 lua 头文件 ⇒ 交叉编到哪个平台都行。
- **补上了 `usvg`** —— 上游 release 发 `resvg` 与 `usvg` 两个命令行。

## 实测（逐宿主）

| 宿主 | macOS arm64 | Linux arm64 | Linux x64 |
|---|---|---|---|
| 命令行（上游自己的） | ✓ PNG 92 字节 | ✓ | ✓ |
| bash | ✓ | ✓ | ✓ |
| zsh | ✓ | ✓ | ✓ |
| sqlite | ✓ blob | ✓ | ✓ |
| duckdb | ⬜ 本机没装 duckdb | ✓ | ⬜ 见下* |
| python | ✓ bytes | ✓ | ✓ |
| node | ✓ **Buffer** | ✓ **Buffer** | ✓ **Buffer** |
| lua | ✓（lua 5.5） | ✓（lua 5.4） | ✓（lua 5.4） |
| | **7/8** | **8/8 全过** | **7/8** |

（Linux x64 是在 amd64 模拟容器里验的 —— 机器是 arm64。）

\* Linux x64 的 duckdb 验不了：**duckdb 自己的 CLI 在 qemu 模拟下就崩**
（`qemu: uncaught target signal 11`），跟我们的扩展无关。
那个平台的元数据尾是静态核过的（platform=linux_amd64 ✓）。

**都不设环境变量** —— shim 自己找到 core。
**duckdb 要 `LOAD '<路径>'` 与 `duckdb -unsigned`**（1.4 的 CLI 没有 `.load` 命令；扩展没签名）。

## 怎么用

```bash
./bin/resvg input.svg output.png          # 上游自己的 CLI
enable -f ./lib/resvg.so resvg            # bash
module_path=(./lib); zmodload resvg        # zsh
.load ./lib/resvg.so                       # sqlite
duckdb -unsigned -c "LOAD './lib/resvg.so'; select render_svg('<svg .../>');"   # duckdb
```

更多（python / node / lua）见包里的 `README.md`。

## 构建配方

| | |
|---|---|
| 上游源码 | linebender/resvg **v0.51.0**（vendored，零改动） |
| features | 上游默认（`svgz` `text` `system-fonts` `memmap-fonts` `raster-images`） |
| 工具链 | Rust 1.100.1 · zig 0.17.1 · cargo-zigbuild 0.25.0（容器内交叉编） |
| 目标 | linux-gnu（arm64/x64）· macos（arm64/x64）· windows-gnu（x64） |

**与上游 release 的差异**（构建层面，不是源码层面）：

- **Linux**：我们动态链 glibc，最低要求 **GLIBC_2.30**；上游在 ubuntu-24.04 上编，
  最低 GLIBC_2.39 ⇒ 我们的下限更低，但都不是 musl-static。
- **Windows**：我们是 mingw/UCRT（依赖系统的 UCRT DLL）；上游是 MSVC + 静态 CRT。
- **macOS**：我们是 Linux 上交叉编的；上游是 macOS runner 上原生编的。

## 已知缺口

- **Windows 只能编、不能验** —— 本机没有 Windows 宿主；**Windows 上不编 lua 桥**
  （PE 的链接器不接受未定义符号，lua_* 要靠宿主解析）。
- **lua 5.1 与 Luau 两档没验**（5.3/5.4/5.5 验过）。
- **Linux x64 的 duckdb 没验** —— duckdb 的 CLI 在 qemu 模拟下自己就崩（与我们的扩展无关）；
  该平台的元数据尾是静态核过的。
- **macOS x64 没逐宿主验**（只编出来了）。
