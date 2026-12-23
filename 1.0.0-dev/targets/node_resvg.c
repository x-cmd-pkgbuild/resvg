/* resvg 的 **node 入口**（每个 target 一份文件）
 *
 *   const resvg = require("resvg");
 *   const png = resvg.render(svgString);        -- Buffer
 *   const png2 = resvg.render(svgString, { dpi: 144 });
 *
 * **不直接调用 napi_* 函数** —— 它们是宿主（node/bun/deno）提供的符号，
 * 直接调用会变成未定义符号（Linux 上未定义符号是致命的）⇒ 全部 dlsym(RTLD_DEFAULT)。
 * 入口符号固定是 `napi_register_module_v1`（与文件名无关）⇒ node 用
 * `process.dlopen(module, path)` 加载。
 *
 * 导出层（`libx_resvg.<ext>`）在**运行时** dlopen —— 本文件不链接它。
 */
#ifndef NO_NODE
#include <node_api.h>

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

/* node 的 napi_* 全部运行时解析（宿主提供） */
static napi_value (*p_create_buffer_copy)(napi_env, size_t, void *, void **, napi_value *);
static napi_value (*p_create_string_utf8)(napi_env, const char *, size_t, napi_value *);
static napi_value (*p_create_function)(napi_env, const char *, size_t, napi_callback, void *, napi_value *);
static napi_value (*p_get_value_string_utf8)(napi_env, napi_value, char *, size_t, size_t *);
static napi_value (*p_get_cb_info)(napi_env, napi_callback_info, size_t *, napi_value *, napi_value *, napi_value *);
static napi_value (*p_set_named_property)(napi_env, napi_value, const char *, napi_value);
static napi_value (*p_throw_error)(napi_env, const char *, const char *);
static napi_value (*p_typeof)(napi_env, napi_value, napi_valuetype *);
static napi_value (*p_get_named_property)(napi_env, napi_value, const char *, napi_value *);
static napi_value (*p_get_value_double)(napi_env, napi_value, double *);

/* resvg.render(svg[, {dpi}]) → Buffer */
static napi_value node_render(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    if (p_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc < 1) {
        p_throw_error(env, NULL, "resvg.render: 需要一个 SVG 字符串");
        return NULL;
    }
    napi_valuetype t;
    if (p_typeof(env, argv[0], &t) != napi_ok || t != napi_string) {
        p_throw_error(env, NULL, "resvg.render: 参数必须是字符串");
        return NULL;
    }
    size_t len = 0;
    if (p_get_value_string_utf8(env, argv[0], NULL, 0, &len) != napi_ok) return NULL;
    char *svg = (char *)malloc(len + 1);
    if (!svg) return NULL;
    size_t got = 0;
    if (p_get_value_string_utf8(env, argv[0], svg, len + 1, &got) != napi_ok) {
        free(svg);
        return NULL;
    }
    float dpi = 0.0f;
    if (argc > 1) {
        napi_value v;
        if (p_typeof(env, argv[1], &t) == napi_ok && t == napi_object) {
            napi_value d = NULL;
            if (p_get_named_property(env, argv[1], "dpi", &d) == napi_ok && d != NULL) {
                double dd = 0;
                if (p_get_value_double(env, d, &dd) == napi_ok) dpi = (float)dd;
            }
        }
    }
    if (layer_ready() != 0) {
        free(svg);
        p_throw_error(env, NULL, "resvg: 找不到导出层");
        return NULL;
    }
    int64_t need = p_render(svg, got, dpi, NULL, 0);
    if (need < 0) {
        free(svg);
        p_throw_error(env, NULL, "resvg: 渲染失败");
        return NULL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)need + 1);
    if (!buf) { free(svg); return NULL; }
    int64_t n = p_render(svg, got, dpi, buf, (size_t)need);
    free(svg);
    if (n < 0) {
        free(buf);
        p_throw_error(env, NULL, "resvg: 渲染失败");
        return NULL;
    }
    napi_value r;
    void *data = NULL;
    /* **参数顺序：result_data 在前、result 在后** */
    if (p_create_buffer_copy(env, (size_t)n, buf ? (void *)buf : "", &data, &r) != napi_ok) {
        free(buf);
        p_throw_error(env, NULL, "resvg: 结果造不出来");
        return NULL;
    }
    free(buf);
    return r;
}

NAPI_MODULE_INIT() {
    p_create_buffer_copy = (void *)dlsym(RTLD_DEFAULT, "napi_create_buffer_copy");
    p_create_string_utf8 = (void *)dlsym(RTLD_DEFAULT, "napi_create_string_utf8");
    p_create_function = (void *)dlsym(RTLD_DEFAULT, "napi_create_function");
    p_get_value_string_utf8 = (void *)dlsym(RTLD_DEFAULT, "napi_get_value_string_utf8");
    p_get_cb_info = (void *)dlsym(RTLD_DEFAULT, "napi_get_cb_info");
    p_set_named_property = (void *)dlsym(RTLD_DEFAULT, "napi_set_named_property");
    p_throw_error = (void *)dlsym(RTLD_DEFAULT, "napi_throw_error");
    p_typeof = (void *)dlsym(RTLD_DEFAULT, "napi_typeof");
    p_get_named_property = (void *)dlsym(RTLD_DEFAULT, "napi_get_named_property");
    p_get_value_double = (void *)dlsym(RTLD_DEFAULT, "napi_get_value_double");
    if (!p_create_buffer_copy || !p_create_function || !p_get_cb_info || !p_typeof) {
        return NULL;
    }
    napi_value fn;
    if (p_create_function(env, "render", NAPI_AUTO_LENGTH, node_render, NULL, &fn) != napi_ok)
        return NULL;
    if (p_set_named_property(env, exports, "render", fn) != napi_ok) return NULL;
    return exports;
}
#endif /* NO_NODE */
