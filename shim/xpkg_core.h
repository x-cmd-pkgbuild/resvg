/* xpkg_core.h —— **能力侧的类型定义**（core 与 runtime 共用这一份）
 *
 * 这里定义的东西**与宿主无关**：core 填，宿主读。
 *
 * 两张表：
 *   xpkg_vtable     —— 「怎么找到能力」：描述 + 释放
 *   xpkg_descriptor —— 「能力是什么」：名字 + 一组槽位
 *
 * **槽位统一签名**（字节进、字节出），文本还是字节由 in_shape/out_shape 声明 ——
 * 宿主按声明选呈现方式（node 给 Buffer、sqlite 给 blob、python 给 bytes）。
 * 这就是「载荷形状」不再靠每个 shim 猜的地方。
 */
#ifndef XPKG_CORE_H
#define XPKG_CORE_H

#include <stddef.h>
#include <stdint.h>

#define XPKG_CORE_ABI 1

/* 大小都是**写死的常量**（不是 sizeof —— 指针宽度随目标变） */
#define XPKG_VTABLE_ABI_SIZE 24u
#define XPKG_DESCRIPTOR_ABI_SIZE 32u

/* 载荷形状 */
#define XPKG_SHAPE_TEXT  0u
#define XPKG_SHAPE_BYTES 1u

/* Windows 默认不导出符号 —— 入口必须显式 dllexport */
#if defined(_WIN32)
#  define XPKG_EXPORT __declspec(dllexport)
#else
#  define XPKG_EXPORT __attribute__((visibility("default")))
#endif

/* token 拼接：XPKG_CAT(XPKG_CAP_NAME, _struct) */
#define XPKG_CAT_(a, b) a##b
#define XPKG_CAT(a, b) XPKG_CAT_(a, b)

/** 一个槽位 —— 所有槽位**同一个签名**（core 侧不需要知道宿主） */
typedef struct xpkg_slot {
    const char *name;                                          /* "render_svg" */
    int (*call)(const char *in, size_t in_len, char **out, size_t *out_len);
    uint32_t in_shape;                                         /* XPKG_SHAPE_* */
    uint32_t out_shape;
} xpkg_slot;

/** 能力的描述符 —— core 拥有（里面的字符串与槽位数组都是 core 的静态数据） */
typedef struct xpkg_descriptor {
    uint32_t abi_version;
    uint32_t struct_size;
    const char *capability;      /* "resvg" */
    const xpkg_slot *slots;      /* 静态数组 */
    uint32_t slot_count;
} xpkg_descriptor;

/** 能力侧 vtable */
typedef struct xpkg_vtable {
    uint32_t abi_version;
    uint32_t struct_size;
    int  (*describe)(xpkg_descriptor *out);
    void (*free_buf)(char *p, size_t n);
} xpkg_vtable;

#endif
