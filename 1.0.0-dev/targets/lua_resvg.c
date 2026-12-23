/* resvg 的 **Lua 入口**（每个 target 一份文件）
 *
 *   local resvg = require("resvg")
 *   local png = resvg.render("<svg …/>")            -- PNG 字节（string）
 *   local png2 = resvg.render(svg, { dpi = 144 })
 *
 * 导出层（`libx_resvg.<ext>`）在**运行时** dlopen —— 本文件不链接它。
 */
#include <lua.h>
#include <lauxlib.h>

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

/* resvg.render(svg [, {dpi=…}]) → PNG（string） */
static int l_render(lua_State *L) {
    if (layer_ready() != 0) {
        return luaL_error(L, "resvg: 找不到导出层（libx_resvg.%s）", lib_ext());
    }
    size_t len = 0;
    const char *svg = luaL_checklstring(L, 1, &len);
    float dpi = 0.0f;
    if (!lua_isnoneornil(L, 2)) {
        lua_getfield(L, 2, "dpi");
        if (!lua_isnil(L, -1)) dpi = (float)lua_tonumber(L, -1);
        lua_pop(L, 1);
    }
    int64_t need = p_render(svg, len, dpi, NULL, 0);
    if (need < 0) {
        return luaL_error(L, "resvg: 渲染失败（码 %d）", (int)need);
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)need + 1);
    if (!buf) return luaL_error(L, "resvg: 内存不够");
    int64_t got = p_render(svg, len, dpi, buf, (size_t)need);
    if (got < 0) {
        free(buf);
        return luaL_error(L, "resvg: 渲染失败（码 %d）", (int)got);
    }
    lua_pushlstring(L, (const char *)buf, (size_t)got);
    free(buf);
    return 1;
}

static const luaL_Reg funcs[] = {
    {"render", l_render},
    {NULL, NULL},
};

int luaopen_resvg(lua_State *L) {
    if (layer_ready() != 0) {
        return luaL_error(L, "resvg: 找不到导出层（libx_resvg.%s）", lib_ext());
    }
    luaL_newlib(L, funcs);
    return 1;
}
