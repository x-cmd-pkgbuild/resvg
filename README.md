# resvg —— pkg 试点

> **SVG 渲染器**，按 `x-cmd-pkgbuild` 的 so 包装层打包：
> **~6 个平台 build + 多宿主 `.so`**（sqlite / bash 3-4-5 / zsh 5 / duckdb / js / py / lua）。

## 载荷

**把一段 SVG 渲染成 PNG。**

## 布局（version 平铺）

```
0.51.0/
├── sourcecode/     上游源码 vendored（linebender/resvg v0.51.0，不联网、不引 git）
├── core/           能力侧：Rust cdylib，导出 xpkg 的 vtable
├── shim/           多宿主 .so（各宿主一段入口）
├── build.sh        构建
└── test/           验证
```

## 现状

- ✅ **core**：编出来了，载荷验过（SVG → PNG ✓）
- ⬜ **shim**：多宿主 .so（bash / zsh / sqlite / duckdb / js / py / lua）
- ⬜ **矩阵**：~6 个平台 build + 发布

## 相关

- `x-cmd-pkgbuild/mneme` —— org 设计 HQ（so 包装层的约定在那儿）
- `zilu-sh/mneme`（`feat/xpkg`）—— 一份 core + 一份 shim、双 vtable、七宿主 × 五平台矩阵
- `zilu-sh/lish` —— brush-core 宿主
