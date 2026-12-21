# resvg —— SVG 渲染器

**载荷**：把一段 SVG 渲染成 PNG。

> **这不是上游的官方二进制。** 这是从 [linebender/resvg](https://github.com/linebender/resvg)
> **v0.51.0 的源码**重编的 portable build（源码零改动，vendored 在仓里）。
> 上游的 release 由作者自己发布；这里的构建配方与差异见下面「构建配方」。

## 包里有什么

| 路径 | 是什么 | 谁加载它 |
|---|---|---|
| `bin/resvg` | **上游自己的命令行**（`bin/usvg` 也是 —— SVG 编辑/优化器） | 人 |
| `lib/libresvg_core.*` | **能力本体**（core）：Rust cdylib，导出 xpkg 的 vtable + 描述符 | 由 shim 在运行时 dlopen |
| `lib/resvg.so` | **多宿主 shim** —— 同一份给多个宿主用 | bash（`enable -f`）、zsh（`zmodload`）、sqlite（`.load`）、python、duckdb、node |
| `lib/lua/5.4/resvg.so` | lua 的桥（**单独的 .so**：lua_* 是未定义符号，别的宿主载不了） | lua（`require("resvg")`） |

**为什么 shim 叫 `.so`**：python 的 `import` 与 lua 的 `require` 只认 `.so`
（macOS 上 dlopen 不在乎后缀，但 import 不认 `.dylib`）；Windows 上是 `.pyd`（python 的规矩）。

## 怎么用

### 命令行（上游自己的）

```bash
./bin/resvg input.svg output.png
```

### bash —— 读 stdin → 渲染 → 写 stdout

```bash
enable -f ./lib/resvg.so resvg
echo '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>' | resvg > out.png
```

### zsh

```zsh
module_path=(./lib); zmodload resvg
```

### sqlite

```sql
.load ./lib/resvg.so
select render_svg('<svg .../>');   -- 返回 BLOB（载荷是字节，形状由能力声明）
```

### duckdb

```sql
LOAD './lib/resvg.so';          -- duckdb 1.4 的 CLI 没有 .load 命令
select render_svg('<svg .../>'); -- 返回 BLOB
```

**要加 `-unsigned`**（`duckdb -unsigned`）—— 我们的扩展**没有签名**
（duckdb 会验扩展末尾的签名；未签名的要显式放行）。
`.so` 末尾那 512 字节元数据尾（平台串 / 版本 / ABI）是 duckdb 硬要的，
由 `tools/add_meta.sh` 在链接后追加。

### python

```python
import sys; sys.path.insert(0, 'lib')
import resvg
resvg.render_svg(b'<svg .../>')      # 返回 bytes
```

### node

```js
const m = {exports:{}};
process.dlopen(m, './lib/resvg.so');
m.exports.render_svg('<svg .../>');   // 返回 Buffer
```

### lua

```lua
package.cpath = './lib/lua/5.4/?.so'
local resvg = require("resvg")
resvg.render_svg('<svg .../>')
```

## core 在哪

**就在 shim 旁边** —— shim 自己找（`dladdr` / `GetModuleFileName` 拿自己的路径，
往上一层层试）。要指到别处就设 `XPKG_CORE_PATH`。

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

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定）
- `zilu-sh/mneme`（`feat/xpkg`）—— 一份 core + 一份 runtime、双 vtable、宿主矩阵
