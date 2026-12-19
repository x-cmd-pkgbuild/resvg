/* host_duckdb.c —— **DuckDB 入口**（由生成的胶水 include 进来）
 *
 * 用 duckdb 的稳定 C ABI（duckdb_ext_api_v1），与 sqlite3ext.h 同构：
 * 扩展不链 libduckdb，所有 duckdb_* 调用都走宿主交给我们的 api 结构体。
 *
 * **入口符号由文件名推导**：duckdb 找 `<filebase>_init_c_api` ⇒
 * 我们的 .so 必须叫 `<能力名>.so`（resvg.so → resvg_init_c_api）。
 *
 * 返回类型按形状给：bytes → BLOB，text → VARCHAR。
 */
#ifndef XPKG_CAP_STR
#error "这个文件只能被生成的胶水 include（胶水先定义 XPKG_CAP_*）"
#endif

#ifndef NO_DUCKDB
#include "duckdb_extension.h"
DUCKDB_EXTENSION_GLOBAL

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* duckdb_string_t 是不拥有内存的结构：≤12 字节内联，>12 字节时 prefix 内联前 4 字节、
 * ptr 指向剩余部分（内存必须活得比 vector 久 —— 这里用 duckdb 的拷贝接口）。 */
#define X(name, in_shape, out_shape)                                                    \
    static void XPKG_CAT(duck_, name)(duckdb_function_info info,                       \
                                      duckdb_data_chunk input, duckdb_vector output) {  \
        (void)info;                                                                     \
        idx_t n = duckdb_data_chunk_get_size(input);                                    \
        if (n == 0) return;                                                              \
        if (xpkg_rt_load(XPKG_CAP_STR, XPKG_CORE_BASENAME_STR) != 0) return;             \
        duckdb_vector in_vec = duckdb_data_chunk_get_vector(input, 0);                   \
        duckdb_string_t *ins = (duckdb_string_t *)duckdb_vector_get_data(in_vec);        \
        uint64_t *in_valid = duckdb_vector_get_validity(in_vec);                         \
        for (idx_t row = 0; row < n; row++) {                                            \
            if (in_valid && !duckdb_validity_row_is_valid(in_valid, row)) continue;     \
            const char *in = duckdb_string_t_data(&ins[row]);                            \
            uint32_t len = duckdb_string_t_length(ins[row]);                             \
            char *out = NULL;                                                             \
            size_t outlen = 0;                                                            \
            if (xpkg_rt_call(#name, in, (size_t)len, &out, &outlen) != 0) continue;       \
            duckdb_vector_assign_string_element_len(output, row, out ? out : "",         \
                                                     (idx_t)outlen);                      \
            xpkg_rt_free(out, outlen);                                                    \
        }                                                                                \
    }
XPKG_SLOT_LIST(X)
#undef X

/* 入口：duckdb 按 <filebase>_init_c_api 查找 —— filebase = .so 文件名去扩展名后小写 */
XPKG_EXPORT bool XPKG_CAT(XPKG_CAP_NAME, _init_c_api)(
    duckdb_extension_info info, struct duckdb_extension_access *access) {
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

#define X(name, in_shape, out_shape)                                                  \
    {                                                                                 \
        duckdb_scalar_function fn = duckdb_create_scalar_function();                  \
        duckdb_scalar_function_set_name(fn, #name);                                   \
        duckdb_logical_type rt = duckdb_create_logical_type(                         \
            (out_shape) == XPKG_SHAPE_BYTES ? DUCKDB_TYPE_BLOB : DUCKDB_TYPE_VARCHAR);\
        duckdb_scalar_function_set_return_type(fn, rt);                               \
        duckdb_logical_type at = duckdb_create_logical_type(DUCKDB_TYPE_VARCHAR);     \
        duckdb_scalar_function_add_parameter(fn, at);                                 \
        duckdb_destroy_logical_type(&at);                                             \
        duckdb_destroy_logical_type(&rt);                                             \
        duckdb_scalar_function_set_function(fn, XPKG_CAT(duck_, name));               \
        if (duckdb_register_scalar_function(conn, fn) != DuckDBSuccess) {            \
            access->set_error(info, "register failed");                               \
            duckdb_destroy_scalar_function(&fn);                                      \
            duckdb_disconnect(&conn);                                                 \
            return false;                                                             \
        }                                                                             \
        duckdb_destroy_scalar_function(&fn);                                          \
    }
    XPKG_SLOT_LIST(X)
#undef X

    duckdb_disconnect(&conn);
    return true;
}
#endif /* NO_DUCKDB */
