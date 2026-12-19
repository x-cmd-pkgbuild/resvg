# resvg —— SVG 渲染器

**载荷**：把一段 SVG 渲染成 PNG。

## 里面有什么

| 文件 | 是什么 | 谁加载它 |
|---|---|---|
| `resvg` | resvg 自己的命令行 | —— |
| `libresvg_core.so` | **能力侧**（core）：Rust cdylib，导出 xpkg 的 vtable | 由 shim 在运行时 dlopen |
| `resvg.so` | **多宿主 .so** —— 同一份给多个宿主用 | bash（`enable -f`）、zsh（`zmodload`）、sqlite（`.load`）、python、duckdb、node |
| `lua5.4/resvg.so` | lua 的桥（**单独的 .so**：lua_* 是未定义符号，别的宿主载不了） | lua（`require("resvg")`） |

## 怎么用

```bash
# 命令行
./resvg input.svg output.png

# bash —— 读 stdin → 渲染 → 写 stdout
export XPKG_CORE_SORT=$(pwd)/libresvg_core.so
enable -f ./resvg.so resvg
echo '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>' | resvg

# sqlite
.load ./resvg.so
select render_svg('<svg .../>');

# lua
package.cpath = './lua5.4/?.so'
print(require("resvg").render_svg('<svg .../>'))
```

**core 的路径**：用 `XPKG_CORE_SORT` 指过去（找不到就找 exe 旁边的）。

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定）
- `zilu-sh/mneme`（`feat/xpkg`）—— 一份 core + 一份 shim、双 vtable、七宿主 × 五平台矩阵
