/* resvg 的 **shell 入口**（每个 target 一份文件）—— bash + zsh
 *
 *   enable -f resvg.so resvg_render
 *   resvg_render < a.svg > a.png
 *   resvg_render --dpi 144 < a.svg > a.png
 *
 * 输出：PNG 写到 stdout。
 * 导出层在**运行时** dlopen；本文件不链接它。
 */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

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

/* ——— 共用的那一趟：stdin 的 SVG → stdout 的 PNG ——— */
static int resvg_run(char **argv, int argc) {
    if (layer_ready() != 0) {
        fprintf(stderr, "resvg_render: 找不到导出层（libx_resvg.%s）\n", lib_ext());
        return 1;
    }
    float dpi = 0.0f;
    for (int i = 0; i < argc; i++) {
        if (!argv[i]) continue;
        if (!strcmp(argv[i], "--dpi") && i + 1 < argc) dpi = (float)atof(argv[++i]);
    }
    /* 读 stdin —— **用 read(2)，不用 fread**：
     * stdio 的 stdin 缓冲在第一次读完后停在 EOF；bash 之后又把 fd 0 换回别的文件，
     * 但 stdio 仍以为在 EOF ⇒ 第二次调用读到空。read(2) 没这个问题。 */
    size_t cap = 65536, len = 0;
    char *buf = (char *)malloc(cap);
    if (!buf) return 1;
    for (;;) {
        if (len == cap) {
            cap *= 2;
            char *t = (char *)realloc(buf, cap);
            if (!t) { free(buf); return 1; }
            buf = t;
        }
        ssize_t r = read(0, buf + len, cap - len);
        if (r <= 0) break;
        len += (size_t)r;
    }
    if (getenv("RESVG_DEBUG")) fprintf(stderr, "resvg: len=%zu dpi=%f argv0=%s\n", len, dpi, argc > 0 && argv[0] ? argv[0] : "(none)");
    int64_t need = p_render(buf, len, dpi, NULL, 0);
    if (need < 0) {
        free(buf);
        fprintf(stderr, "resvg_render: 渲染失败（码 %d）\n", (int)need);
        return 1;
    }
    uint8_t *png = (uint8_t *)malloc((size_t)need + 1);
    if (!png) { free(buf); return 1; }
    int64_t got = p_render(buf, len, dpi, png, (size_t)need);
    free(buf);
    if (got < 0) {
        free(png);
        fprintf(stderr, "resvg_render: 渲染失败（码 %d）\n", (int)got);
        return 1;
    }
    fwrite(png, 1, (size_t)got, stdout);
    /* **必须 flush** —— bash 的重定向在 builtin 返回后才恢复 fd 1，
     * 不 flush 的话缓冲会在恢复之后才吐出去 ⇒ 跑到终端去了 */
    fflush(stdout);
    free(png);
    return 0;
}

/* ============ bash ============ */
#ifndef NO_BASH
typedef struct word_desc { char *word; int flags; } WORD_DESC;
typedef struct word_list { struct word_list *next; WORD_DESC *word; } WORD_LIST;
typedef int sh_builtin_func_t(WORD_LIST *);

struct builtin_b {
    char *name;
    sh_builtin_func_t *function;
    int flags;
    char *const *long_doc;
    const char *short_doc;
    char *handle;
};

static int resvg_fn(WORD_LIST *words) {
    char *argv[64];
    int argc = 0;
    for (WORD_LIST *w = words; w && w->word && argc < 63; w = w->next) {
        argv[argc++] = w->word->word;
    }
    argv[argc] = NULL;
    return resvg_run(argv, argc);
}

__attribute__((visibility("default"))) struct builtin_b resvg_render_struct = {
    (char *)"resvg_render",
    &resvg_fn,
    0x01,
    0,
    (char *)"resvg_render —— SVG（stdin）转 PNG（stdout）",
    0,
};
__attribute__((visibility("default"))) int resvg_render_builtin_load(char *name) {
    (void)name;
    return 1;
}
#endif /* NO_BASH */

/* ============ zsh ============ */
#ifndef NO_ZSH
typedef struct module *Module;
typedef struct options *Options;
typedef struct hashnode { void *next; char *nam; int flags; } HashNode;
typedef int (*HandlerFunc)(char *, char **, Options, int);

struct zbuiltin {
    HashNode node;
    HandlerFunc handlerfunc;
    int minargs, maxargs, funcid;
    char *optstr, *defopts;
};
typedef struct zbuiltin ZBuiltin;

struct zfeatures {
    ZBuiltin *bn_list; int bn_size;
    void *cd_list; int cd_size;
    void *mf_list; int mf_size;
    void *pd_list; int pd_size;
    int n_abstract;
};

extern char **featuresarray(Module m, struct zfeatures *f) __attribute__((weak));
extern int handlefeatures(Module m, struct zfeatures *f, int **enables) __attribute__((weak));

static int resvg_zbin(char *nam, char **args, Options ops, int func) {
    (void)nam; (void)ops; (void)func;
    char *argv[64];
    int argc = 0;
    if (args) for (; args[argc] && argc < 63; argc++) argv[argc] = args[argc];
    argv[argc] = NULL;
    return resvg_run(argv, argc);
}

static ZBuiltin resvg_bt = {
    {NULL, (char *)"resvg_render", 0},
    resvg_zbin, 0, -1, 0, (char *)"", NULL,
};
static struct zfeatures resvg_feat = {&resvg_bt, 1, NULL, 0, NULL, 0, NULL, 0, 0};

int setup_(Module m) { (void)m; return 0; }
int features_(Module m, char ***features) {
    if (!featuresarray) return 1;
    *features = featuresarray(m, &resvg_feat);
    return 0;
}
int enables_(Module m, int **enables) {
    if (!handlefeatures) return 1;
    return handlefeatures(m, &resvg_feat, enables);
}
int boot_(Module m) { (void)m; return 0; }
int cleanup_(Module m) {
    if (!handlefeatures) return 0;
    return handlefeatures(m, &resvg_feat, NULL);
}
int finish_(Module m) { (void)m; return 0; }
#endif /* NO_ZSH */
