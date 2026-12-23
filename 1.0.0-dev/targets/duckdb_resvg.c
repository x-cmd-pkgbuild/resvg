/* resvg 的 **duckdb 入口**（每个 target 一份文件）
 *
 *   LOAD '/path/resvg.duckdb_extension';   -- 要 -unsigned
 *   SELECT resvg_render('<svg …/>');        -- PNG（BLOB）
 *
 * duckdb 的扩展用**稳定的 C ABI**（duckdb_extension.h）：扩展**不链 libduckdb**，
 * 所有 duckdb_* 调用都走宿主交给我们的 api 结构体。
 * **入口符号由文件名推导**：duckdb 找 `<filebase>_init_c_api` ⇒ 文件名要叫
 * `resvg.duckdb_extension` ⇒ 符号 `resvg_init_c_api`。
 *
 * 导出层（`libx_resvg.<ext>`）在**运行时** dlopen —— 本文件不链接它。
 */
#include "duckdb_extension.h"
DUCKDB_EXTENSION_GLOBAL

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

/* resvg_render(svg) → PNG（BLOB） */
static void duck_resvg_render(duckdb_function_info info, duckdb_data_chunk input,
                               duckdb_vector output) {
    (void)info;
    if (layer_ready() != 0) return;
    idx_t n = duckdb_data_chunk_get_size(input);
    if (n == 0) return;
    duckdb_vector in_vec = duckdb_data_chunk_get_vector(input, 0);
    duckdb_string_t *ins = (duckdb_string_t *)duckdb_vector_get_data(in_vec);
    uint64_t *in_valid = duckdb_vector_get_validity(in_vec);
    for (idx_t row = 0; row < n; row++) {
        if (in_valid && !duckdb_validity_row_is_valid(in_valid, row)) continue;
        const char *svg = duckdb_string_t_data(&ins[row]);
        uint32_t len = duckdb_string_t_length(ins[row]);
        int64_t need = p_render(svg, (size_t)len, 0.0f, NULL, 0);
        if (need < 0) continue;
        uint8_t *buf = (uint8_t *)malloc((size_t)need + 1);
        if (!buf) continue;
        int64_t got = p_render(svg, (size_t)len, 0.0f, buf, (size_t)need);
        if (got < 0) { free(buf); continue; }
        duckdb_vector_assign_string_element_len(output, row, (const char *)buf, (idx_t)got);
        free(buf);
    }
}

bool resvg_init_c_api(duckdb_extension_info info, struct duckdb_extension_access *access) {
    duckdb_ext_api_v1 *res =
        (duckdb_ext_api_v1 *)access->get_api(info, DUCKDB_EXTENSION_API_VERSION_STRING);
    if (!res) return false;
    duckdb_ext_api = *res;

    duckdb_database *db = access->get_database(info);
    duckdb_connection conn;
    if (duckdb_connect(*db, &conn) == DuckDBError) {
        access->set_error(info, "connect failed");
        return false;
    }
    if (layer_ready() != 0) {
        access->set_error(info, "resvg: 找不到导出层（libx_resvg）");
        duckdb_disconnect(&conn);
        return false;
    }

    duckdb_scalar_function fn = duckdb_create_scalar_function();
    duckdb_scalar_function_set_name(fn, "resvg_render");
    duckdb_logical_type rt = duckdb_create_logical_type(DUCKDB_TYPE_BLOB);
    duckdb_scalar_function_set_return_type(fn, rt);
    duckdb_logical_type at = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);
    duckdb_scalar_function_add_parameter(fn, at);
    duckdb_destroy_logical_type(&at);
    duckdb_destroy_logical_type(&rt);
    duckdb_scalar_function_set_function(fn, duck_resvg_render);
    if (duckdb_register_scalar_function(conn, fn) != DuckDBSuccess) {
        access->set_error(info, "register failed");
        duckdb_destroy_scalar_function(&fn);
        duckdb_disconnect(&conn);
        return false;
    }
    duckdb_destroy_scalar_function(&fn);
    duckdb_disconnect(&conn);
    return true;
}
