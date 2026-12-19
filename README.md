# resvg —— pkg 试点

> **SVG 渲染器**，按 `x-cmd-pkgbuild` 的 so 包装层打包：
> **~6 个平台 build + 多宿主 `.so`**（sqlite / bash 3-4-5 / zsh 5 / duckdb / js / py / lua）。

## 载荷

**把一段 SVG 渲染成 PNG。**

## 布局（version 平铺）

```
0.51.0/
├── sourcecode/     上游源码 vendored（linebender/resvg v0.51.0，不联网、不引 git，零改动）
├── capability.json 能力描述：能力名 + 槽位 + 载荷形状
├── core/           能力本体：Rust cdylib（导出 xpkg 的 vtable + 描述符）
├── shim/
│   ├── xpkg_core.h   能力侧的类型（core 与 runtime 共用这一份）
│   ├── xpkg_dl.h     动态加载的可移植封装
│   └── runtime/      **宿主入口的模板 + 通用 runtime**（每能力共用）
├── tools/          胶水生成器（tools/gen_glue.py）
├── build.sh        构建
├── matrix.sh       矩阵
└── test/           逐宿主验证
```

**宿主入口不再手写**：`tools/gen_glue.py` 按 `capability.json` 生成胶水
（`glue/`，不进仓），胶水 include `shim/runtime/` 里的模板
⇒ **加一个能力只需要写 core，不用碰 C。**

## 产物布局（一个包，两种角色）

```
bin/resvg                    上游自己的 CLI（还有 bin/usvg —— SVG 编辑/优化器）
lib/resvg.so                 多宿主 shim（bash/zsh/sqlite/duckdb/node/python）
lib/libresvg_core.*          能力本体（core，被 shim dlopen）
lib/lua/5.4/resvg.so         lua 桥（单独的 .so）
```

**core 在 shim 旁边** ⇒ 不用设环境变量：shim 自己找（`dladdr` / `GetModuleFileName`）。

## 现状

- ✅ **core**：导出 vtable + 描述符（能力名、槽位、**载荷形状**）
- ✅ **runtime**：每宿主一份模板 + 一份通用 runtime；载荷按声明呈现
  （node 给 **Buffer**、sqlite 给 **blob**、python 给 bytes）
- ✅ **矩阵**：五个平台 build（macos arm64/x64 · linux arm64/x64 · windows x64）
- ✅ **发布**：<https://github.com/x-cmd-pkgbuild/resvg/releases/tag/v0.51.1>（每平台一个 tar.xz）
- ✅ **实测**：macOS arm64 本机 7/8（本机没装 duckdb）；**Linux arm64 容器内 8/8 全过** ✓
  （含 duckdb）；Linux x64 在 amd64 模拟容器里 7/8 ✓（duckdb 的 CLI 在 qemu 模拟下自己就崩，
  跟我们的扩展无关；该平台的元数据尾是静态核过的）

⬜ 还没做完：Windows 只能编不能验（本机没有 Windows 宿主，且 Windows 上不编 lua 桥）；
macOS x64 没逐宿主验；lua 的 5.1 与 Luau 两档还没验。

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定在那儿）
- `zilu-sh/mneme`（`feat/xpkg`）—— 一份 core + 一份 runtime、双 vtable、宿主矩阵
