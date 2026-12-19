#ifndef RESVG_CORE_H
#define RESVG_CORE_H
#include <stddef.h>
#include <stdint.h>

#define XPKG_CORE_ABI 1

/* vtable 的大小是**写死的常量**（不是 sizeof —— 指针宽度随目标变） */
#define XPKG_VTABLE_ABI_SIZE 24u

/* 能力侧 vtable —— 与 core/src/lib.rs 里的结构一一对应。
 * 槽位是「文本进、字节出」：把 SVG 文本变成 PNG 字节。 */
typedef struct xpkg_vtable {
    uint32_t abi_version;
    uint32_t struct_size;
    int  (*render_svg)(const char *svg, size_t len, char **png, size_t *png_len);
    void (*free_buf)(char *p, size_t n);
} xpkg_vtable;

int xpkg_core_init(uint32_t abi_version, xpkg_vtable *out);
#endif
