/* resvg 的能力实现（薄壳）—— **C 版**
 *
 * 与 core/（Rust + std）、core-nostd/、core-zig/ 语义一样，只是换了个语言 ——
 * 目的是量「core 用什么语言写」对 overhead 的影响（见 mneme#18）。
 *
 * 为了与另外两版可比，PNG 也用 **stored（不压缩）块**。
 *
 * ABI 直接用 shim/xpkg_core.h（那份头就是 core 与 runtime 之间的契约）。
 */

#include "xpkg_core.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  include <windows.h>
#else
#  include <dlfcn.h>
#endif

/* ——————————————————————————————————————————————————————————————
 * 上游的 C API（crates/c-api/resvg.h）
 * —————————————————————————————————————————————————————————————— */

typedef struct { float width; float height; } resvg_size;
typedef struct { float a, b, c, d, e, f; } resvg_transform;

/* 上游那些类型我们只需要指针 —— 不 include 上游的头（免得依赖它的版本） */
typedef void resvg_options;
typedef void resvg_tree;

typedef resvg_options *(*fn_options_create)(void);
typedef void (*fn_options_destroy)(resvg_options *);
typedef int32_t (*fn_parse_from_data)(const char *data, size_t len,
                                     const resvg_options *opt, resvg_tree **tree);
typedef resvg_size (*fn_get_image_size)(const resvg_tree *tree);
typedef void (*fn_render)(const resvg_tree *tree, resvg_transform transform,
                          uint32_t width, uint32_t height, char *pixmap);
typedef void (*fn_tree_destroy)(resvg_tree *);
typedef resvg_transform (*fn_transform_identity)(void);

static void *g_lib = NULL;
static fn_options_create g_options_create;
static fn_options_destroy g_options_destroy;
static fn_parse_from_data g_parse_from_data;
static fn_get_image_size g_get_image_size;
static fn_render g_render;
static fn_tree_destroy g_tree_destroy;
static fn_transform_identity g_transform_identity;

/* ——————————————————————————————————————————————————————————————
 * 动态加载
 * —————————————————————————————————————————————————————————————— */

static void *open_lib(const char *path) {
#if defined(_WIN32)
    /* LOAD_WITH_ALTERED_SEARCH_PATH：被加载的 DLL 自己的目录先进搜索路径 */
    return (void *)LoadLibraryExA(path, NULL, 0x00000008);
#else
    return dlopen(path, RTLD_NOW);
#endif
}

static void *find_sym(void *handle, const char *name) {
#if defined(_WIN32)
    return (void *)GetProcAddress((HMODULE)handle, name);
#else
    return dlsym(handle, name);
#endif
}

/* ——————————————————————————————————————————————————————————————
 * 渲染
 * —————————————————————————————————————————————————————————————— */

/* 反预乘：上游给的是预乘 alpha 的 RGBA，PNG 要直通 alpha */
static void unpremultiply(unsigned char *rgba, size_t n) {
    size_t i;
    for (i = 0; i + 4 <= n; i += 4) {
        unsigned a = rgba[i + 3];
        unsigned c;
        if (a == 0) {
            rgba[i] = rgba[i + 1] = rgba[i + 2] = 0;
            continue;
        }
        if (a == 255) continue;
        for (c = 0; c < 3; c++) {
            unsigned v = (unsigned)rgba[i + c] * 255u + a / 2u;
            unsigned r = v / a;
            rgba[i + c] = (unsigned char)(r > 255u ? 255u : r);
        }
    }
}

static uint32_t crc32_of(const unsigned char *data, size_t n) {
    uint32_t crc = 0xffffffffu;
    size_t i;
    int k;
    for (i = 0; i < n; i++) {
        crc ^= data[i];
        for (k = 0; k < 8; k++) {
            uint32_t mask = (uint32_t) - (int32_t)(crc & 1u);
            crc = (crc >> 1) ^ (0xedb88320u & mask);
        }
    }
    return ~crc;
}

static uint32_t adler32_of(const unsigned char *data, size_t n) {
    uint32_t a = 1, b = 0;
    size_t i;
    for (i = 0; i < n; i++) {
        a = (a + data[i]) % 65521u;
        b = (b + a) % 65521u;
    }
    return (b << 16) | a;
}

/* zlib 流：stored（不压缩）块 —— 合法但体积大（为了与另外两版比「语言地板」时可比） */
static unsigned char *zlib_stored(const unsigned char *data, size_t n, size_t *out_len) {
    size_t cap = n + n / 65535 * 5 + 64;
    unsigned char *out = (unsigned char *)malloc(cap);
    size_t pos = 0, o = 0;
    if (!out) return NULL;
    out[o++] = 0x78; /* CMF：deflate，32K 窗口 */
    out[o++] = 0x01; /* FLG：无字典，最快 ⇒ (0x78*256+0x01) % 31 == 0 */
    for (;;) {
        size_t blk = n - pos;
        unsigned final;
        unsigned len;
        if (blk > 65535) blk = 65535;
        final = (pos + blk >= n) ? 1u : 0u;
        len = (unsigned)blk;
        out[o++] = (unsigned char)final; /* BFINAL + BTYPE=00 */
        out[o++] = (unsigned char)(len & 0xff);
        out[o++] = (unsigned char)(len >> 8);
        out[o++] = (unsigned char)(~len & 0xff);
        out[o++] = (unsigned char)((~len >> 8) & 0xff);
        if (blk) memcpy(out + o, data + pos, blk);
        o += blk;
        pos += blk;
        if (final) break;
    }
    {
        uint32_t sum = adler32_of(data, n);
        out[o++] = (unsigned char)((sum >> 24) & 0xff);
        out[o++] = (unsigned char)((sum >> 16) & 0xff);
        out[o++] = (unsigned char)((sum >> 8) & 0xff);
        out[o++] = (unsigned char)(sum & 0xff);
    }
    *out_len = o;
    return out;
}

static void put_be32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)((v >> 24) & 0xff);
    p[1] = (unsigned char)((v >> 16) & 0xff);
    p[2] = (unsigned char)((v >> 8) & 0xff);
    p[3] = (unsigned char)(v & 0xff);
}

/* PNG 的一个 chunk：长度（大端）+ 类型 + 数据 + CRC（对 类型+数据 算） */
static unsigned char *png_chunk(unsigned char *out, size_t *o, const char kind[4],
                                const unsigned char *payload, size_t len) {
    unsigned char *tmp = (unsigned char *)malloc(4 + len);
    uint32_t crc;
    if (!tmp) return NULL;
    memcpy(tmp, kind, 4);
    if (len) memcpy(tmp + 4, payload, len);
    crc = crc32_of(tmp, 4 + len);
    free(tmp);
    put_be32(out + *o, (uint32_t)len);
    *o += 4;
    memcpy(out + *o, kind, 4);
    *o += 4;
    if (len) memcpy(out + *o, payload, len);
    *o += len;
    put_be32(out + *o, crc);
    *o += 4;
    return out;
}

static unsigned char *encode_png(const unsigned char *rgba, uint32_t w, uint32_t h,
                                 size_t *out_len) {
    size_t raw_len = (size_t)h * (1 + (size_t)w * 4);
    unsigned char *raw = (unsigned char *)malloc(raw_len);
    unsigned char *z = NULL, *out = NULL;
    size_t z_len = 0, o = 0, cap, y;
    unsigned char ihdr[13];
    if (!raw) return NULL;
    for (y = 0; y < h; y++) {
        unsigned char *row = raw + y * (1 + (size_t)w * 4);
        row[0] = 0; /* filter: None */
        memcpy(row + 1, rgba + y * (size_t)w * 4, (size_t)w * 4);
    }
    z = zlib_stored(raw, raw_len, &z_len);
    free(raw);
    if (!z) return NULL;

    cap = z_len + 128;
    out = (unsigned char *)malloc(cap);
    if (!out) { free(z); return NULL; }
    memcpy(out, "\x89PNG\r\n\x1a\n", 8);
    o = 8;
    put_be32(ihdr, w);
    put_be32(ihdr + 4, h);
    ihdr[8] = 8;  /* bit depth */
    ihdr[9] = 6;  /* color type = RGBA */
    ihdr[10] = 0; /* compression */
    ihdr[11] = 0; /* filter */
    ihdr[12] = 0; /* interlace */
    png_chunk(out, &o, "IHDR", ihdr, sizeof ihdr);
    png_chunk(out, &o, "IDAT", z, z_len);
    png_chunk(out, &o, "IEND", NULL, 0);
    free(z);
    *out_len = o;
    return out;
}

/* ——————————————————————————————————————————————————————————————
 * 入口
 * —————————————————————————————————————————————————————————————— */

XPKG_EXPORT int xpkg_core_bind(const char *path) {
    if (!path) return -1;
    g_lib = open_lib(path);
    if (!g_lib) return -3;
    g_options_create = (fn_options_create)find_sym(g_lib, "resvg_options_create");
    g_options_destroy = (fn_options_destroy)find_sym(g_lib, "resvg_options_destroy");
    g_parse_from_data = (fn_parse_from_data)find_sym(g_lib, "resvg_parse_tree_from_data");
    g_get_image_size = (fn_get_image_size)find_sym(g_lib, "resvg_get_image_size");
    g_render = (fn_render)find_sym(g_lib, "resvg_render");
    g_tree_destroy = (fn_tree_destroy)find_sym(g_lib, "resvg_tree_destroy");
    g_transform_identity = (fn_transform_identity)find_sym(g_lib, "resvg_transform_identity");
    if (!g_options_create || !g_options_destroy || !g_parse_from_data ||
        !g_get_image_size || !g_render || !g_tree_destroy || !g_transform_identity) {
        return -4;
    }
    return 0;
}

/* abi 2 的槽位签名：先参数（这个能力没有参数）后载荷 */
static int core_render_svg(const xpkg_arg *args, uint32_t arg_count,
                           const char *in, size_t in_len,
                           char **out, size_t *out_len) {
    (void)args;
    (void)arg_count;
    resvg_options *opts;
    resvg_tree *tree = NULL;
    resvg_size size;
    uint32_t w, h;
    unsigned char *rgba, *png;
    size_t png_len = 0;
    int rc;

    if (!g_parse_from_data) {
        *out = NULL;
        *out_len = 0;
        return -1;
    }
    opts = g_options_create();
    rc = g_parse_from_data(in, in_len, opts, &tree);
    g_options_destroy(opts);
    if (rc != 0 || !tree) {
        *out = NULL;
        *out_len = 0;
        return -1;
    }
    size = g_get_image_size(tree);
    w = size.width <= 1.0f ? 1u : (uint32_t)(size.width + 0.5f);
    h = size.height <= 1.0f ? 1u : (uint32_t)(size.height + 0.5f);
    rgba = (unsigned char *)calloc((size_t)w * h * 4, 1);
    if (!rgba) {
        g_tree_destroy(tree);
        *out = NULL;
        *out_len = 0;
        return -1;
    }
    g_render(tree, g_transform_identity(), w, h, (char *)rgba);
    g_tree_destroy(tree);
    unpremultiply(rgba, (size_t)w * h * 4);
    png = encode_png(rgba, w, h, &png_len);
    free(rgba);
    if (!png) {
        *out = NULL;
        *out_len = 0;
        return -1;
    }
    *out = (char *)png;
    *out_len = png_len;
    return 0;
}

static void core_free_buf(char *p, size_t n) {
    (void)n;
    if (p) free(p);
}

static xpkg_slot SLOTS[1] = {{
    "render_svg",
    core_render_svg,
    XPKG_SHAPE_TEXT,
    XPKG_SHAPE_BYTES,
    NULL,          /* 参数表（这个能力没有参数） */
    0,             /* 参数个数 */
}};

static int core_describe(xpkg_descriptor *out) {
    if (!out) return -1;
    out->abi_version = XPKG_CORE_ABI;
    out->struct_size = XPKG_DESCRIPTOR_ABI_SIZE;
    out->capability = "resvg";
    out->slots = SLOTS;
    out->slot_count = 1;
    return 0;
}

XPKG_EXPORT int xpkg_core_init(uint32_t abi_version, xpkg_vtable *out) {
    if (!out) return -1;
    if (abi_version != XPKG_CORE_ABI) return -2;
    out->abi_version = XPKG_CORE_ABI;
    out->struct_size = XPKG_VTABLE_ABI_SIZE;
    out->describe = core_describe;
    out->free_buf = core_free_buf;
    return 0;
}
