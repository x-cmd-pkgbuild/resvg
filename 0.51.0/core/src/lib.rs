//! **resvg 的能力侧**（core）—— 零宿主依赖，只提供能力。
//!
//! 载荷只有一个：**把一段 SVG 渲染成 PNG**。
//!
//! 对外是 x-cmd 那套 vtable（能力侧）：宿主拿它去调，core 不认识宿主是谁。
//!
//! **两张表**：
//!   vtable      —— 「怎么找到能力」：describe + free_buf
//!   descriptor  —— 「能力是什么」：能力名 + 一组槽位（名字 + 进/出形状）
//!
//! 槽位**统一签名**（字节进、字节出），文本还是字节由形状声明 ——
//! 宿主按声明选呈现方式（node 给 Buffer、sqlite 给 blob、python 给 bytes）。
//! 换句话说：**载荷形状是能力的事，不是每个 shim 猜的事**。

use std::ffi::{c_char, c_int};


pub const XPKG_CORE_ABI: u32 = 1;
/// vtable 的大小是**写死的常量**（不是 sizeof —— 指针宽度随目标变）。
pub const XPKG_VTABLE_ABI_SIZE: u32 = 24;
/// 描述符的大小同样是写死的常量。
pub const XPKG_DESCRIPTOR_ABI_SIZE: u32 = 32;

/// 载荷形状
pub const XPKG_SHAPE_TEXT: u32 = 0;
pub const XPKG_SHAPE_BYTES: u32 = 1;

/// 一个槽位 —— 所有槽位**同一个签名**（core 侧不需要知道宿主）
#[repr(C)]
#[derive(Clone, Copy)]
pub struct XpkgSlot {
    pub name: *const c_char,
    pub call: Option<
        unsafe extern "C" fn(
            input: *const u8,
            len: usize,
            out: *mut *mut u8,
            out_len: *mut usize,
        ) -> c_int,
    >,
    pub in_shape: u32,
    pub out_shape: u32,
}

/// 能力的描述符 —— core 拥有（字符串与槽位数组都是 core 的静态数据）
#[repr(C)]
pub struct XpkgDescriptor {
    pub abi_version: u32,
    pub struct_size: u32,
    pub capability: *const c_char,
    pub slots: *const XpkgSlot,
    pub slot_count: u32,
}

/// 能力侧 vtable
#[repr(C)]
#[derive(Clone, Copy)]
pub struct XpkgVtable {
    pub abi_version: u32,
    pub struct_size: u32,
    /// 填出这个能力是什么（名字 + 槽位表）。
    pub describe: Option<unsafe extern "C" fn(out: *mut XpkgDescriptor) -> c_int>,
    pub free_buf: Option<unsafe extern "C" fn(p: *mut u8, n: usize)>,
}

/// 把一段 SVG 渲染成 PNG 字节。
pub fn render_svg(svg: &str) -> Result<Vec<u8>, String> {
    let opt = resvg::usvg::Options::default();
    // usvg 0.51 的 from_str 要三个参数 —— resolvers 单独构造（Default ✓）
    let resolvers = resvg::usvg::Resolvers::default();
    let tree = resvg::usvg::Tree::from_str(svg, &opt, &resolvers)
        .map_err(|e| e.to_string())?;
    let size = tree.size();
    // Pixmap::new 收 u32（尺寸是 f32 ⇒ 四舍五入）
    let mut pixmap = resvg::tiny_skia::Pixmap::new(
        size.width().round() as u32,
        size.height().round() as u32,
    )
    .ok_or_else(|| "画布建不起来".to_string())?;
    resvg::render(
        &tree,
        resvg::tiny_skia::Transform::default(),
        &mut pixmap.as_mut(),
    );
    pixmap.encode_png().map_err(|e| e.to_string())
}

unsafe extern "C" fn core_render_svg(
    svg: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    // SAFETY: 宿主保证 svg 指向 len 字节；out / out_len 是有效指针。
    let bytes = unsafe { std::slice::from_raw_parts(svg, len) };
    let text = String::from_utf8_lossy(bytes).to_string();
    match render_svg(&text) {
        Ok(png) => {
            let mut v = png.into_boxed_slice();
            unsafe {
                *out_len = v.len();
                *out = std::ptr::slice_from_raw_parts_mut(v.as_mut_ptr(), v.len()) as *mut u8;
                std::mem::forget(v);
            }
            0
        }
        Err(_) => {
            unsafe {
                *out = std::ptr::null_mut();
                *out_len = 0;
            }
            -1
        }
    }
}

unsafe extern "C" fn core_free_buf(p: *mut u8, n: usize) {
    if p.is_null() {
        return;
    }
    // SAFETY: 缓冲区是 core_render_svg 用 Box<[u8]> 分配的。
    drop(unsafe { Box::from_raw(std::slice::from_raw_parts_mut(p, n)) });
}

/// 槽位表 —— core 的静态数据（描述符里存的是它的指针）。
static SLOTS: [XpkgSlot; 1] = [XpkgSlot {
    name: b"render_svg\0".as_ptr() as *const c_char,
    call: Some(core_render_svg),
    in_shape: XPKG_SHAPE_TEXT,
    out_shape: XPKG_SHAPE_BYTES,
}];

// SAFETY: 槽位表只读 —— 名字是 'static 字节串、函数指针不变 ⇒ 可以跨线程共享。
unsafe impl Sync for XpkgSlot {}

fn slots() -> &'static [XpkgSlot] {
    &SLOTS
}

/// **描述这个能力** —— 宿主靠它知道「有什么槽位、载荷是什么形状」。
///
/// # Safety
/// `out` 必须是有效指针。
unsafe extern "C" fn core_describe(out: *mut XpkgDescriptor) -> c_int {
    if out.is_null() {
        return -1;
    }
    let s = slots();
    unsafe {
        (*out).abi_version = XPKG_CORE_ABI;
        (*out).struct_size = XPKG_DESCRIPTOR_ABI_SIZE;
        (*out).capability = b"resvg\0".as_ptr() as *const c_char;
        (*out).slots = s.as_ptr();
        (*out).slot_count = s.len() as u32;
    }
    0
}

/// **core 的入口** —— 宿主（shim）拿它换到能力侧的 vtable。
///
/// # Safety
/// `out` 必须是有效指针。
#[no_mangle]
pub unsafe extern "C" fn xpkg_core_init(abi_version: u32, out: *mut XpkgVtable) -> c_int {
    if out.is_null() {
        return -1;
    }
    if abi_version != XPKG_CORE_ABI {
        return -2;
    }
    unsafe {
        (*out).abi_version = XPKG_CORE_ABI;
        (*out).struct_size = XPKG_VTABLE_ABI_SIZE;
        (*out).describe = Some(core_describe);
        (*out).free_buf = Some(core_free_buf);
    }
    0
}
