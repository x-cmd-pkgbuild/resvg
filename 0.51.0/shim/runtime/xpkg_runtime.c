/* xpkg_runtime.c —— **通用 runtime** 的实现
 *
 * 这份代码**不认识任何具体能力**：能力的名字与槽位由生成的胶水传进来。
 * 换能力时，这一份**一个字节都不用改**。
 */

#define _GNU_SOURCE
#include "xpkg_runtime.h"
#include "xpkg_dl.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  include <windows.h>
#  include <io.h>          /* _access */
#  define xpkg_access _access
#else
#  include <dlfcn.h>
#  include <unistd.h>      /* access */
#  define xpkg_access access
#endif

static xpkg_handle_t   g_lib;
static xpkg_vtable     g_vt;
static xpkg_descriptor g_desc;
static char            g_core_path[4096];
static const char     *g_cap;

/* ——— 我们自己这个 .so 的路径 ——— */

static int self_path(char *out, size_t n) {
#if defined(_WIN32)
    HMODULE h = NULL;
    /* FROM_ADDRESS：拿“地址在哪个模块里” —— 不猜文件名 */
    if (!GetModuleHandleExA(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            (LPCSTR)(void *)&self_path, &h)) {
        return -1;
    }
    DWORD w = GetModuleFileNameA(h, out, (DWORD)n);
    return (w && w < n) ? 0 : -1;
#else
    Dl_info info;
    if (!dladdr((void *)&self_path, &info) || !info.dli_fname) return -1;
    /* **要绝对路径** —— dladdr 记的是「宿主加载我们时给的路径」，
     * 而 lua 的 package.cpath 给的就是相对路径（"./?.so"）⇒ 拼出来的目录是错的 */
    char abs[4096];
    if (realpath(info.dli_fname, abs)) {
        snprintf(out, n, "%s", abs);
    } else {
        snprintf(out, n, "%s", info.dli_fname);
    }
    return 0;
#endif
}

/* ——— 找 core ———
 *
 * 顺序：环境变量 → 自己旁边 → 上一层 → 上两层。
 * 候选文件名：<base>.so / lib<base>.so / <base>.dylib / lib<base>.dylib / <base>.dll
 *（Windows 没有 lib 前缀；cargo 产的正是 libresvg_core.so / resvg_core.dll 这种名字）
 */

static int try_dir(const char *dir, const char *base) {
    static const char *exts[] = { ".so", ".dylib", ".dll" };
    for (size_t e = 0; e < sizeof exts / sizeof exts[0]; e++) {
        /* 两种前缀都试：lib<base>.<ext>（cargo 的规矩）与 <base>.<ext> */
        for (int pfx = 0; pfx < 2; pfx++) {
            char cand[4096];
            snprintf(cand, sizeof cand, "%s/%s%s%s", dir, pfx ? "lib" : "", base, exts[e]);
            xpkg_handle_t h = XPKG_DLOPEN(cand);
            if (h) {
                g_lib = h;
                snprintf(g_core_path, sizeof g_core_path, "%s", cand);
                return 0;
            }
        }
    }
    return -1;
}

static xpkg_handle_t open_core(const char *cap, const char *base) {
    const char *env = getenv("XPKG_CORE_PATH");
    if (env && *env) {
        xpkg_handle_t h = XPKG_DLOPEN(env);
        if (h) {
            snprintf(g_core_path, sizeof g_core_path, "%s", env);
            return h;
        }
        fprintf(stderr, "xpkg: 载入 core 失败 (%s): %s\n", env, XPKG_DLERROR());
        return NULL;
    }

    /* ① **XPKG_LIB_DIR**（boot.sh 导出的：能力实现与上游那份库都在那儿）——
     *    入口在 lib.<宿主>/ 里、core 在 lib/ 里 ⇒ 不是祖先 ⇒ 靠这个指过去 */
    const char *libdir = getenv("XPKG_LIB_DIR");
    if (libdir && *libdir && try_dir(libdir, base) == 0) return g_lib;

    /* ② 自己旁边（就地运行 / 整棵树一起搬时的兜底） */
    char self[4096];
    if (self_path(self, sizeof self) != 0) {
        fprintf(stderr, "xpkg: 找不到自己的路径（core 只能靠 XPKG_CORE_PATH 或 XPKG_LIB_DIR）\n");
        return NULL;
    }
    /* **一层层往上**（self 逐轮截短）：
     *   lib/resvg.so            → lib/            （同目录，一步命中）
     *   lib/lua/5.4/resvg.so    → lib/lua/ → lib/（两步命中） */
    for (int up = 0; up < 3; up++) {
        char *slash = strrchr(self, '/');
#if defined(_WIN32)
        char *bslash = strrchr(self, '\\');
        if (bslash && (!slash || bslash > slash)) slash = bslash;
#endif
        if (!slash) break;
        *slash = 0;
        if (getenv("XPKG_DEBUG")) fprintf(stderr, "xpkg: 在 %s 里找 core\n", self);
        if (try_dir(self, base) == 0) return g_lib;
    }
    fprintf(stderr,
            "xpkg: 找不到 core（能力 %s，基准名 %s）—— 设 XPKG_CORE_PATH，"
            "或把 core 放在 shim 旁边\n",
            cap, base);
    return NULL;
}

/* ——— 上游那份库：找它 ———
 *
 * **谁找**：runtime（入口那一侧）⇒ 找到后把**路径**交给 core
 * （core 自己去 dlopen 它 —— 这样 core 里不写任何查找逻辑）。
 */

/* 构建时给的文件名（各平台不同）：libresvg.so / libresvg.dylib / resvg.<版本>.dll
 * —— 由构建生成 out/xpkg_upstream.h（避免 -D 传字符串时那堆引号地狱） */
#if defined(__has_include)
#  if __has_include("xpkg_upstream.h")
#    include "xpkg_upstream.h"
#  endif
#endif
#ifndef XPKG_UPSTREAM_LIB_NAME
#define XPKG_UPSTREAM_LIB_NAME "libresvg.so"
#endif

static char g_upstream_path[4096];

static int try_upstream_in(const char *dir) {
    const char *names[] = {XPKG_UPSTREAM_LIB_NAME, "libresvg.so", "libresvg.dylib",
                           "resvg.dll"};
    for (size_t i = 0; i < sizeof names / sizeof names[0]; i++) {
        char cand[4096];
        snprintf(cand, sizeof cand, "%s/%s", dir, names[i]);
        if (xpkg_access(cand, R_OK) == 0) {
            snprintf(g_upstream_path, sizeof g_upstream_path, "%s", cand);
            return 0;
        }
    }
    return -1;
}

const char *xpkg_rt_find_upstream(void) {
    /* ① 环境变量指死的目录（boot.sh 导出的 XPKG_LIB_DIR） */
    const char *env = getenv("XPKG_LIB_DIR");
    if (env && *env && try_upstream_in(env) == 0) return g_upstream_path;

    /* ② 自己旁边（就地运行 / 整棵树一起搬） */
    char self[4096];
    if (self_path(self, sizeof self) == 0) {
        for (int up = 0; up < 3; up++) {
            char *slash = strrchr(self, '/');
#if defined(_WIN32)
            char *bslash = strrchr(self, '\\');
            if (bslash && (!slash || bslash > slash)) slash = bslash;
#endif
            if (!slash) break;
            *slash = 0;
            if (try_upstream_in(self) == 0) return g_upstream_path;
        }
    }
    return NULL;
}

/* ——— 公开接口 ——— */

int xpkg_rt_load(const char *cap, const char *core_base) {
    if (g_lib) return 0;
    g_lib = open_core(cap, core_base);
    if (!g_lib) return -1;

    /* **上游那份库**：找到就把它绑给 core（core 自己 dlopen）——
     * 没有这个符号的 core（不依赖上游的）就跳过 */
    int (*bind)(const char *) = (int (*)(const char *))XPKG_DLSYM(g_lib, "xpkg_core_bind");
    if (bind) {
        const char *up = xpkg_rt_find_upstream();
        if (!up) {
            fprintf(stderr, "xpkg: 找不到上游那份库（%s）—— 设 XPKG_LIB_DIR 或把它放在旁边\n",
                    XPKG_UPSTREAM_LIB_NAME);
            return -8;
        }
        if (bind(up) != 0) {
            fprintf(stderr, "xpkg: 绑定上游那份库失败（%s）\n", up);
            return -9;
        }
    }

    int (*init)(uint32_t, xpkg_vtable *) =
        (int (*)(uint32_t, xpkg_vtable *))XPKG_DLSYM(g_lib, "xpkg_core_init");
    if (!init) {
        fprintf(stderr, "xpkg: core 里没有 xpkg_core_init\n");
        return -2;
    }
    xpkg_vtable t;
    memset(&t, 0, sizeof t);
    if (init(XPKG_CORE_ABI, &t) != 0) {
        fprintf(stderr, "xpkg: core 的 ABI 对不上\n");
        return -3;
    }
    if (t.struct_size != XPKG_VTABLE_ABI_SIZE) {
        fprintf(stderr, "xpkg: vtable 大小对不上（core %u，我们要 %u）\n", t.struct_size,
                XPKG_VTABLE_ABI_SIZE);
        return -4;
    }
    if (!t.describe) {
        fprintf(stderr, "xpkg: core 没有 describe\n");
        return -5;
    }
    memset(&g_desc, 0, sizeof g_desc);
    if (t.describe(&g_desc) != 0) {
        fprintf(stderr, "xpkg: describe 失败\n");
        return -6;
    }
    if (g_desc.struct_size != XPKG_DESCRIPTOR_ABI_SIZE) {
        fprintf(stderr, "xpkg: 描述符大小对不上（core %u，我们要 %u）\n", g_desc.struct_size,
                XPKG_DESCRIPTOR_ABI_SIZE);
        return -7;
    }
    g_vt = t;
    g_cap = g_desc.capability;
    return 0;
}

const xpkg_slot *xpkg_rt_slot(const char *name) {
    if (!g_lib || !g_desc.slots) return NULL;
    for (uint32_t i = 0; i < g_desc.slot_count; i++) {
        if (g_desc.slots[i].name && strcmp(g_desc.slots[i].name, name) == 0) {
            return &g_desc.slots[i];
        }
    }
    return NULL;
}

int xpkg_rt_call(const char *slot, const char *in, size_t n, char **out, size_t *outlen) {
    const xpkg_slot *s = xpkg_rt_slot(slot);
    if (!s || !s->call) {
        fprintf(stderr, "xpkg: 没有这个槽位：%s\n", slot);
        return -1;
    }
    return s->call(in, n, out, outlen);
}

void xpkg_rt_free(char *p, size_t n) {
    if (p && g_vt.free_buf) g_vt.free_buf(p, n);
}

const char *xpkg_rt_cap(void) { return g_cap ? g_cap : ""; }

const char *xpkg_rt_core_path(void) { return g_core_path; }

int xpkg_rt_read_stdin(char **buf, size_t *len) {
    size_t cap = 65536, n = 0;
    char *b = (char *)malloc(cap);
    if (!b) return -1;
    for (;;) {
        if (n == cap) {
            cap *= 2;
            char *t = (char *)realloc(b, cap);
            if (!t) {
                free(b);
                return -1;
            }
            b = t;
        }
        size_t r = fread(b + n, 1, cap - n, stdin);
        if (r == 0) break;
        n += r;
    }
    *buf = b;
    *len = n;
    return 0;
}
