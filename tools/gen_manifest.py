#!/usr/bin/env python3
"""生成**清单** —— 两份：

- `meta.tt.json`：**包级**（x-cmd pkg 那套格式 + xpkg 的字段）
- `version.tt.json`：**版本级**（每个 tree 的 tar.xz 校验和）

**清单说的是「有哪些文件、给谁用、什么校验和」**；它不管「怎么加载」
（加载是宿主自己的事）。

格式：`zilu-sh/mneme` `wiki/02-架构设计/xpkg-manifest.md`（第一版，允许后面大改）。
x-cmd pkg 那部分沿用它自己的字段名（`path` / `tree` / `rule` / `url` …）。

用法：
    tools/gen_manifest.py --spec capability.json --dist-root dist \
        --platform darwin.arm64.zig:darwin:arm64:zig \
        --out-meta meta.tt.json --out-version version.tt.json
"""

import argparse
import hashlib
import json
import pathlib
import sys

# 宿主 → (ABI 档, 入口符号, 可选的第二个符号)
#   **入口规则是「宿主规则」，不是「能力事实」** —— 各宿主不各写一份
HOST_ENTRY = {
    "shell": ("bash+zsh", "%{name}_struct + setup_/features_/enables_/boot_/cleanup_/finish_", None),
    "sqlite": ("sqlite", "sqlite3_extension_init", None),
    "duckdb": ("capi", "%{filebase}_init_c_api", None),
    "python": ("abi3", "PyInit_%{name}", None),
    "node": ("napi", "napi_register_module_v1", None),
    "lua": ("lua", "luaopen_%{name}", None),
}

# 包里的目录 → 挂到哪个 path key（= 消费者的哪个目录）
PATH_KEYS = {
    "bin": "bin",
    "lib": "lib",
    "include": "include",
    "lib.shell": "lib.shell",
    "lib.sqlite": "lib.sqlite",
    "lib.duckdb": "lib.duckdb",
    "lib.python": "lib.python",
    "lib.node": "lib.node",
    "lib.lua": "lib.lua",
}


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def classify(rel, spec):
    """按**包内的位置**判角色 —— 布局本身就是约定。"""
    parts = rel.split("/")
    top = parts[0]
    base = parts[-1]
    if top == "bin":
        return "cli", "*", "*"
    if top == "include":
        return "header", "*", "*"
    if base == "README.md":
        return "doc", "*", "*"
    if top == "lib":
        # core 的文件名：unix 带 lib 前缀，Windows 不带（cargo 的规矩）
        stem = base.rsplit(".", 1)[0]
        if stem in (spec["core"]["name"], "lib" + spec["core"]["name"]):
            return "core", "*", "*"
        return "upstream-lib", "*", "*"
    if top == "lib.shell":
        # 这一份是 bash + zsh 合出来的（Windows 上只有 bash 段）
        return "host-shim", "shell", "bash+zsh"
    if top.startswith("lib."):
        host = top[len("lib.") :]
        abi = HOST_ENTRY.get(host, ("*", None, None))[0]
        return "host-shim", host, abi
    return "other", "*", "*"


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", required=True)
    ap.add_argument("--dist-root", required=True)
    ap.add_argument("--platform", action="append", default=[],
                    help="<目录名>:<os>:<arch>:<build>")
    ap.add_argument("--toolchain", help="构建时记下的工具链版本（out/toolchain.txt）")
    ap.add_argument("--out-meta", required=True)
    ap.add_argument("--out-version", required=True)
    args = ap.parse_args(argv[1:])

    spec = json.loads(pathlib.Path(args.spec).read_text())
    dist_root = pathlib.Path(args.dist_root)

    artifacts = []
    trees = {}
    for p in args.platform:
        dirname, os_, arch, build = p.split(":")
        root = dist_root / dirname
        if not root.is_dir():
            print(f"跳过：{root} 不在")
            continue
        tree = f"{os_}.{arch}.{build}"
        for path in sorted(root.rglob("*")):
            if not path.is_file():
                continue
            rel = str(path.relative_to(root))
            role, host, abi = classify(rel, spec)
            artifacts.append({
                "role": role,
                "host": host,
                "abi": abi,
                "os": os_,
                "arch": arch,
                "build": build,
                "path": rel,
                "sha256": sha256_of(path),
                "size": path.stat().st_size,
            })

        tarball = dist_root / f"{dirname}.tar.xz"
        if tarball.is_file():
            trees[f"{os_}/{arch}"] = {
                "sha256": sha256_of(tarball),
                "size": tarball.stat().st_size,
                "tree": tree,
            }

    toolchain = {}
    if args.toolchain and pathlib.Path(args.toolchain).is_file():
        for line in pathlib.Path(args.toolchain).read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                toolchain[k] = v

    meta = {
        # —— x-cmd pkg 那部分（字段名沿用它）——
        "name": spec["name"],
        "version": spec["version"],
        "homepage": spec.get("upstream", {}).get("url", ""),
        "license": "Apache-2.0 OR MIT",
        "source": {
            "repack-official": [
                "https://github.com/x-cmd-pkgbuild/resvg/releases",
            ],
        },
        "gh_url": "https://github.com/x-cmd-pkgbuild/resvg/releases/download/v%{semantic_version}",
        "download_file_ext": "tar.xz",
        "zipname": "%{tree}.%{download_file_ext}",
        "unpack": "folder",
        "url": {
            "internet": "%{gh_url}/%{zipname}",
            "cn": "%{gh_url}/%{zipname}",
        },
        "path": PATH_KEYS,
        "_build": "0",
        "tree": "%{os}.%{arch}.%{_build}",
        "rule": {
            "/*": {"version": spec["version"]},
            "*/win/x64": {"bin_suffix": ".exe"},
        },

        # —— xpkg 那部分 ——
        "abi": spec["abi"],
        "core": spec["core"],
        "upstream": spec.get("upstream", {}),
        "slots": spec["slots"],
        "entry": {
            host: ({"symbol": sym} | ({"optional": opt} if opt else {}))
            for host, (_abi, sym, opt) in HOST_ENTRY.items()
        },
        "artifacts": artifacts,
        "toolchain": toolchain,
    }

    pathlib.Path(args.out_meta).write_text(
        json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
    pathlib.Path(args.out_version).write_text(
        json.dumps({spec["version"]: trees}, indent=2, ensure_ascii=False) + "\n")
    print(f"{args.out_meta}: {len(artifacts)} 个 artifact · "
          f"{args.out_version}: {len(trees)} 个 tree")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
