/* resvg 的**导出层** —— 把「SVG → PNG」这个能力暴露成 C 函数。
 *
 * **形状 = 上游 API 的直通**：上游 resvg 给的是干净的 C API（`resvg.h`），
 * 这里只把它包成我们约定的形状（两段式输出 / 错误负码 / 不 exit）。
 *
 * **上游那份库**（libresvg）**只编不改、不改名**（社区习惯，别的扩展可能按名依赖它）
 * ⇒ 这里**按名 dlopen**它（它在自己的 loader 路径上），**不 include 上游的头**
 * （免得我们的编译依赖上游那个版本的头）。
 *
 * **约定**（mneme#9）：
 *   - 命名 `<cap>_<verb>`：这里 `resvg_render_png`（避开上游自己的 `resvg_render`）；
 *   - 字符串按 (ptr,len) 传；
 *   - 产出字节**两段式**：`out == NULL` ⇒ 只问需要多少字节；
 *   - 错误一律**负码**；**绝不 exit**；
 *   - 输出缓冲**由调用方分配**。
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  include <windows.h>
#else
#  include <dlfcn.h>
#endif

/* ——————————————————————————————————————————————————————————————
 * 上游的 C ABI（crates/c-api/resvg.h）——我们自己声明这几个符号
 * —————————————————————————————————————————————————————————————— */

typedef struct { float width, height; } resvg_size;
typedef struct { float a, b, c, d, e, f; } resvg_transform;

typedef void resvg_options;
typedef void resvg_tree;

typedef resvg_options *(*fn_options_create)(void);
typedef void (*fn_options_destroy)(resvg_options *);
typedef int32_t (*fn_parse_from_data)(const char *data, size_t len,
                                      const resvg_options *opt, resvg_tree **tree);
typedef resvg_size (*fn_get_image_size)(const resvg_tree *tree);
typedef void (*fn_render)(const resvg_tree *tree, resvg_transform transform,
                          uint32_t width, uint32_t height, char *pixmap);
typedef void (*fn_tree_destroy)(const resvg_tree *);
typedef resvg_transform (*fn_transform_identity)(void);

static void *g_lib;
static fn_options_create g_options_create;
static fn_options_destroy g_options_destroy;
static fn_parse_from_data g_parse_from_data;
static fn_get_image_size g_get_image_size;
static fn_render g_render;
static fn_tree_destroy g_tree_destroy;
static fn_transform_identity g_transform_identity;

/* ——————————————————————————————————————————————————————————————
 * 按名加载上游那份库
 * —————————————————————————————————————————————————————————————— */

#if defined(_WIN32)
static void *open_lib(const char *path) {
    /* LOAD_WITH_ALTERED_SEARCH_PATH：被加载的 DLL 自己的目录先进搜索路径 */
    return (void *)LoadLibraryExA(path, NULL, 0x00000008);
}
static void *find_sym(void *lib, const char *name) {
    return (void *)GetProcAddress((HMODULE)lib, name);
}
#else
static void *open_lib(const char *path) {
    return dlopen(path, RTLD_NOW | RTLD_LOCAL);
}
static void *find_sym(void *lib, const char *name) {
    return dlsym(lib, name);
}
#endif

/* 上游那份库的名字（各平台不同；**不改名**） */
#if defined(_WIN32)
#  define UPSTREAM_LIB "resvg.dll"
#elif defined(__APPLE__)
#  define UPSTREAM_LIB "libresvg.dylib"
#else
#  define UPSTREAM_LIB "libresvg.so"
#endif

/* 按名找不到时 ⇒ 找**自己旁边**（我们与上游那份库住在同一个 lib/ 里） */
static void *open_lib_near_self(void) {
    Dl_info info;
    char dir[4096], cand[4096];
    if (!dladdr((void *)&open_lib_near_self, &info) || !info.dli_fname) return NULL;
    snprintf(dir, sizeof dir, "%s", info.dli_fname);
    char *slash = strrchr(dir, '/');
    if (!slash) return NULL;
    *slash = 0;
    snprintf(cand, sizeof cand, "%s/%s", dir, UPSTREAM_LIB);
    void *h = open_lib(cand);
    if (h) return h;
    snprintf(cand, sizeof cand, "%s/../lib/%s", dir, UPSTREAM_LIB);
    return open_lib(cand);
}

/* 懒加载：第一次用时才找（先按名 —— 它在自己的 loader 路径上；再找自己旁边） */
static int ensure_lib(void) {
    if (g_lib) return 0;
    g_lib = open_lib(UPSTREAM_LIB);
    if (!g_lib) g_lib = open_lib_near_self();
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

/* ——————————————————————————————————————————————————————————————
 * PNG 编码（stored 块：不压缩 —— 与另外两版 core 可比）
 * —————————————————————————————————————————————————————————————— */

static void unpremultiply(unsigned char *rgba, size_t n) {
    size_t i = 0;
    while (i + 3 < n) {
        unsigned char a = rgba[i + 3];
        if (a == 0) {
            rgba[i] = rgba[i + 1] = rgba[i + 2] = rgba[i + 3] = 0;
        } else if (a != 255) {
            unsigned char r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
            rgba[i] = (unsigned char)((r * 255 + a / 2) / a);
            rgba[i + 1] = (unsigned char)((g * 255 + a / 2) / a);
            rgba[i + 2] = (unsigned char)((b * 255 + a / 2) / a);
        }
        i += 4;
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

static unsigned char *zlib_stored(const unsigned char *data, size_t n, size_t *out_len) {
    size_t cap = n + n / 65535 * 5 + 64;
    unsigned char *out = (unsigned char *)malloc(cap);
    size_t pos = 0, o = 0;
    if (!out) return NULL;
    out[o++] = 0x78; /* CMF：deflate，32K 窗口 */
    out[o++] = 0x01; /* FLG：no dict，最小压缩比 */
    while (pos < n) {
        size_t block = n - pos > 65535 ? 65535 : n - pos;
        int final = (pos + block >= n);
        out[o++] = (unsigned char)(final ? 1 : 0);
        out[o++] = (unsigned char)(block & 0xff);
        out[o++] = (unsigned char)((block >> 8) & 0xff);
        out[o++] = (unsigned char)(~block & 0xff);
        out[o++] = (unsigned char)((~block >> 8) & 0xff);
        memcpy(out + o, data + pos, block);
        o += block;
        pos += block;
    }
    {
        uint32_t ad = adler32_of(data, n);
        out[o++] = (unsigned char)((ad >> 24) & 0xff);
        out[o++] = (unsigned char)((ad >> 16) & 0xff);
        out[o++] = (unsigned char)((ad >> 8) & 0xff);
        out[o++] = (unsigned char)(ad & 0xff);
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

static unsigned char *png_chunk(unsigned char *out, size_t *o, const char kind[4],
                                const unsigned char *data, size_t n) {
    put_be32(out + *o, (uint32_t)n);
    *o += 4;
    memcpy(out + *o, kind, 4);
    *o += 4;
    if (n) memcpy(out + *o, data, n);
    *o += n;
    put_be32(out + *o, crc32_of(out + *o - n - 4, n + 4));
    *o += 4;
    return out;
}

static unsigned char *encode_png(const unsigned char *rgba, uint32_t w, uint32_t h,
                                 size_t *out_len) {
    size_t raw_len = (size_t)h * (1 + (size_t)w * 4);
    unsigned char *raw = (unsigned char *)malloc(raw_len);
    size_t z_len = 0;
    unsigned char *z;
    unsigned char ihdr[13];
    unsigned char *out;
    size_t o = 0, need;
    size_t y;

    if (!raw) return NULL;
    for (y = 0; y < h; y++) {
        raw[y * (1 + (size_t)w * 4)] = 0; /* filter: none */
        memcpy(raw + y * (1 + (size_t)w * 4) + 1, rgba + y * (size_t)w * 4, (size_t)w * 4);
    }
    z = zlib_stored(raw, raw_len, &z_len);
    free(raw);
    if (!z) return NULL;

    need = 8 + (12 + 13) + (12 + z_len) + 12;
    out = (unsigned char *)malloc(need);
    if (!out) { free(z); return NULL; }
    out[o++] = 0x89; out[o++] = 'P'; out[o++] = 'N'; out[o++] = 'G';
    out[o++] = 0x0d; out[o++] = 0x0a; out[o++] = 0x1a; out[o++] = 0x0a;
    put_be32(ihdr, w);
    put_be32(ihdr + 4, h);
    ihdr[8] = 8;   /* bit depth */
    ihdr[9] = 6;   /* color type: RGBA */
    ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
    png_chunk(out, &o, "IHDR", ihdr, sizeof ihdr);
    png_chunk(out, &o, "IDAT", z, z_len);
    png_chunk(out, &o, "IEND", NULL, 0);
    free(z);
    *out_len = o;
    return out;
}

/* ——————————————————————————————————————————————————————————————
 * 导出函数
 * —————————————————————————————————————————————————————————————— */

#define ERR_ARG   (-1)
#define ERR_PARSE (-2)
#define ERR_EMPTY (-3)
#define ERR_LIB   (-4)

/** SVG 文本 → PNG 字节（两段式）。`dpi` 传 0 ⇒ 用上游默认。 */
int64_t resvg_render_png(const char *svg, size_t len, float dpi,
                         uint8_t *out, size_t cap) {
    resvg_options *opts;
    resvg_tree *tree = NULL;
    resvg_size size;
    uint32_t w, h;
    unsigned char *rgba, *png;
    size_t png_len = 0;
    int32_t rc;

    if (!svg || len == 0) return ERR_ARG;
    if (ensure_lib() != 0) return ERR_LIB;

    opts = g_options_create();
    if (!opts) return ERR_ARG;
    if (dpi > 0) {
        /* 上游的 dpi 设置在 options 上（我们只声明用到的形式 ⇒ 运行时找符号） */
        void (*set_dpi)(resvg_options *, float) =
            (void (*)(resvg_options *, float))find_sym(g_lib, "resvg_options_set_dpi");
        if (set_dpi) set_dpi(opts, dpi);
    }
    rc = g_parse_from_data(svg, len, opts, &tree);
    g_options_destroy(opts);
    if (rc != 0 || !tree) return ERR_PARSE;
    size = g_get_image_size(tree);
    w = size.width <= 1.0f ? 1u : (uint32_t)(size.width + 0.5f);
    h = size.height <= 1.0f ? 1u : (uint32_t)(size.height + 0.5f);
    rgba = (unsigned char *)calloc((size_t)w * h * 4, 1);
    if (!rgba) {
        g_tree_destroy(tree);
        return ERR_ARG;
    }
    g_render(tree, g_transform_identity(), w, h, (char *)rgba);
    g_tree_destroy(tree);
    unpremultiply(rgba, (size_t)w * h * 4);
    png = encode_png(rgba, w, h, &png_len);
    free(rgba);
    if (!png) return ERR_ARG;

    if (!out) {          /* 两段式：只问长度 */
        free(png);
        return (int64_t)png_len;
    }
    {
        size_t n = png_len < cap ? png_len : cap;
        memcpy(out, png, n);
        free(png);
        return (int64_t)n;
    }
}
