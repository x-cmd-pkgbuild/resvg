/* resvg 的 **python 入口**（每个 target 一份文件）
 *
 *   import resvg
 *   png = resvg.render(b"<svg …/>")        -- bytes
 *   png = resvg.render(svg, 144)           -- 带 dpi
 *
 * 导出层（`libx_resvg.<ext>`）在**运行时** dlopen —— 本文件不链接它。
 */
#define PY_SSIZE_T_CLEAN
#include <Python.h>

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

/* render(svg: bytes|str, dpi: float = 0) → bytes */
static PyObject *py_render(PyObject *self, PyObject *args) {
    (void)self;
    PyObject *svg_obj = NULL, *dpi_obj = NULL;
    if (!PyArg_ParseTuple(args, "O|O", &svg_obj, &dpi_obj)) return NULL;
    if (layer_ready() != 0) {
        PyErr_SetString(PyExc_RuntimeError, "resvg: 找不到导出层");
        return NULL;
    }
    Py_buffer view;
    if (PyObject_GetBuffer(svg_obj, &view, PyBUF_SIMPLE) != 0) return NULL;
    float dpi = 0.0f;
    if (dpi_obj && dpi_obj != Py_None) {
        dpi = (float)PyFloat_AsDouble(dpi_obj);
        if (dpi == -1.0 && PyErr_Occurred()) { PyBuffer_Release(&view); return NULL; }
    }
    int64_t need = p_render((const char *)view.buf, (size_t)view.len, dpi, NULL, 0);
    if (need < 0) {
        PyBuffer_Release(&view);
        PyErr_SetString(PyExc_RuntimeError, "resvg: 渲染失败");
        return NULL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)need + 1);
    if (!buf) { PyBuffer_Release(&view); return PyErr_NoMemory(); }
    int64_t got = p_render((const char *)view.buf, (size_t)view.len, dpi, buf, (size_t)need);
    PyBuffer_Release(&view);
    if (got < 0) {
        free(buf);
        PyErr_SetString(PyExc_RuntimeError, "resvg: 渲染失败");
        return NULL;
    }
    PyObject *out = PyBytes_FromStringAndSize((const char *)buf, (Py_ssize_t)got);
    free(buf);
    return out;
}

static PyMethodDef methods[] = {
    {"render", py_render, METH_VARARGS, "SVG → PNG（bytes）"},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef module = {
    PyModuleDef_HEAD_INIT, "resvg", "resvg —— SVG → PNG", -1, methods,
};

PyMODINIT_FUNC PyInit_resvg(void) { return PyModule_Create(&module); }
