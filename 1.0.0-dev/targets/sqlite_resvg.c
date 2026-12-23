/* resvg 的 **sqlite 入口**（每个 target 一份文件）
 *
 *   .load ./resvg.so
 *   select resvg_render('<svg …/>');      -- PNG（blob）
 *   select resvg_render_dpi('<svg…/>', 144);
 *
 * 函数名**带能力前缀**（sqlite 的函数名在连接的全局命名空间里 ⇒ 不带前缀会撞）。
 * 导出层（`libx_resvg.<ext>`）在**运行时** dlopen —— 本文件不链接它。
 */
#include "sqlite3ext.h"
SQLITE_EXTENSION_INIT1

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int64_t (*fn_render)(const char *, size_t, float, uint8_t *, size_t);

static void *g_lib;
static fn_render p_render;

static const char *lib_ext(void) {
#if defined(__APPLE__)
    return "dylib";
#elif defined(_WIN32)
    return "dll";
#else
    return "so";
#endif
}

static void *try_open(const char *dir) {
    char cand[4096];
    snprintf(cand, sizeof cand, "%s/libx_resvg.%s", dir, lib_ext());
    return dlopen(cand, RTLD_NOW | RTLD_LOCAL);
}

static int layer_ready(void) {
    if (g_lib) return 0;
    const char *env = getenv("XPKG_LIB_DIR");
    if (env && *env) {
        char buf[4096];
        snprintf(buf, sizeof buf, "%s", env);
        for (char *p = buf; p && *p;) {
            char *sep = strchr(p, ':');
            if (sep) *sep = 0;
            if (*p) {
                void *h = try_open(p);
                if (h) { g_lib = h; break; }
            }
            p = sep ? sep + 1 : NULL;
        }
    }
    if (!g_lib) {
        Dl_info info;
        if (dladdr((void *)&layer_ready, &info) && info.dli_fname) {
            char dir[4096];
            snprintf(dir, sizeof dir, "%s", info.dli_fname);
            char *slash = strrchr(dir, '/');
            if (slash) {
                *slash = 0;
                g_lib = try_open(dir);
                if (!g_lib) {
                    char up[4096];
                    snprintf(up, sizeof up, "%s/../lib", dir);
                    g_lib = try_open(up);
                }
            }
        }
    }
    if (!g_lib) return -1;
    p_render = (fn_render)dlsym(g_lib, "resvg_render_png");
    if (!p_render) return -1;
    return 0;
}

/* resvg_render(svg) / resvg_render_dpi(svg, dpi) → PNG blob */
static void sql_render(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
    if (layer_ready() != 0) {
        sqlite3_result_error(ctx, "resvg: 找不到导出层", -1);
        return;
    }
    const char *svg = (const char *)sqlite3_value_text(argv[0]);
    if (!svg) {
        sqlite3_result_error(ctx, "resvg_render: 第一个参数要是 SVG 文本", -1);
        return;
    }
    float dpi = 0.0f;
    if (argc > 1) dpi = (float)sqlite3_value_double(argv[1]);

    int64_t need = p_render(svg, strlen(svg), dpi, NULL, 0);
    if (need < 0) {
        sqlite3_result_error(ctx, "resvg: 渲染失败（码）", -1);
        return;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)need + 1);
    if (!buf) { sqlite3_result_error(ctx, "resvg: 内存不够", -1); return; }
    int64_t got = p_render(svg, strlen(svg), dpi, buf, (size_t)need);
    if (got < 0) {
        free(buf);
        sqlite3_result_error(ctx, "resvg: 渲染失败（码）", -1);
        return;
    }
    sqlite3_result_blob(ctx, buf, (int)got, SQLITE_TRANSIENT);
    free(buf);
}

#ifdef _WIN32
__declspec(dllexport)
#endif
int sqlite3_resvg_init(sqlite3 *db, char **pzErrMsg, const sqlite3_api_routines *pApi) {
    SQLITE_EXTENSION_INIT2(pApi);
    if (layer_ready() != 0) {
        if (pzErrMsg) *pzErrMsg = sqlite3_mprintf("resvg: 找不到导出层（libx_resvg.%s）", lib_ext());
        return SQLITE_ERROR;
    }
    sqlite3_create_function(db, "resvg_render", 1, SQLITE_UTF8, NULL, sql_render, NULL, NULL);
    sqlite3_create_function(db, "resvg_render_dpi", 2, SQLITE_UTF8, NULL, sql_render, NULL, NULL);
    return SQLITE_OK;
}
