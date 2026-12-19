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
#else
#  include <dlfcn.h>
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
        const char *pfx = (strcmp(exts[e], ".dll") == 0) ? "" : "lib";
        char cand[4096];
        snprintf(cand, sizeof cand, "%s/%s%s%s", dir, pfx, base, exts[e]);
        xpkg_handle_t h = XPKG_DLOPEN(cand);
        if (h) {
            g_lib = h;
            snprintf(g_core_path, sizeof g_core_path, "%s", cand);
            return 0;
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

    char self[4096];
    if (self_path(self, sizeof self) != 0) {
        fprintf(stderr, "xpkg: 找不到自己的路径（core 只能靠 XPKG_CORE_PATH）\n");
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

/* ——— 公开接口 ——— */

int xpkg_rt_load(const char *cap, const char *core_base) {
    if (g_lib) return 0;
    g_lib = open_core(cap, core_base);
    if (!g_lib) return -1;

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
