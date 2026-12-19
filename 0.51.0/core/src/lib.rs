//! **resvg 的能力侧**（core）—— 零宿主依赖，只提供能力。
//!
//! 载荷只有一个：**把一段 SVG 渲染成 PNG**。
//!
//! 对外是 x-cmd pkg 那套 vtable（能力侧）：宿主拿它去调，core 不认识宿主是谁。

use std::ffi::c_int;

pub const XPKG_CORE_ABI: u32 = 1;
/// vtable 的大小是**写死的常量**（不是 sizeof —— 指针宽度随目标变）。
pub const XPKG_VTABLE_ABI_SIZE: u32 = 24;

/// 能力侧 vtable —— 与 core/sortcore.h 同构，只是槽位换成了 resvg 的活。
#[repr(C)]
#[derive(Clone, Copy)]
pub struct XpkgVtable {
    pub abi_version: u32,
    pub struct_size: u32,
    /// 把 SVG 文本渲染成 PNG。输出由 core 分配，**调用方必须用 `free_buf` 释放**。
    pub render_svg: Option<
        unsafe extern "C" fn(svg: *const u8, len: usize, out: *mut *mut u8, out_len: *mut usize) -> c_int,
    >,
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
        (*out).render_svg = Some(core_render_svg);
        (*out).free_buf = Some(core_free_buf);
    }
    0
}
