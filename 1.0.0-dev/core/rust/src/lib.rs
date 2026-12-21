//! **resvg 的能力实现（薄壳）** —— 零宿主依赖，但知道上游是谁。
//!
//! 它**不再静态嵌上游的库**：运行时 dlopen 上游那份 `.so`（上游层里的 `libresvg.*`），
//! 用它的 **C API** 干活，自己把拿到的 RGBA 编码成 PNG。
//!
//! **为什么这样**：上游的代码在包里只有一份（我们的实现与上游的 CLI 不再各带一份）。
//!
//! ## 薄壳的两步
//!
//! 1. `xpkg_core_bind(上游那份 .so 的路径)` —— 由**宿主入口**算出路径再传进来
//!    （入口那边已经有我们的搜索链：env → 自己旁边 → …）⇒ 薄壳自己不用找。
//! 2. `xpkg_core_init(abi, &vtable)` —— 填出 vtable + 描述符。

use std::ffi::{c_char, c_int, c_void, CStr};
use std::path::PathBuf;
use std::sync::OnceLock;

pub const XPKG_CORE_ABI: u32 = 1;
/// vtable 的大小是**写死的常量**（不是 sizeof —— 指针宽度随目标变）。
pub const XPKG_VTABLE_ABI_SIZE: u32 = 24;
/// 描述符的大小同样是写死的常量。
pub const XPKG_DESCRIPTOR_ABI_SIZE: u32 = 32;

/// 载荷形状
pub const XPKG_SHAPE_TEXT: u32 = 0;
pub const XPKG_SHAPE_BYTES: u32 = 1;

/// 一个槽位 —— 所有槽位**同一个签名**（字节进、字节出）。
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

/// 能力的描述符 —— core 拥有（字符串与槽位数组都是 core 的静态数据）。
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
    pub describe: Option<unsafe extern "C" fn(out: *mut XpkgDescriptor) -> c_int>,
    pub free_buf: Option<unsafe extern "C" fn(p: *mut u8, n: usize)>,
}

// ——————————————————————————————————————————————————————————————
// 上游的 C API（crates/c-api/resvg.h）
// ——————————————————————————————————————————————————————————————

#[repr(C)]
#[derive(Clone, Copy)]
struct ResvgSize {
    width: std::os::raw::c_float,
    height: std::os::raw::c_float,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ResvgTransform {
    a: std::os::raw::c_float,
    b: std::os::raw::c_float,
    c: std::os::raw::c_float,
    d: std::os::raw::c_float,
    e: std::os::raw::c_float,
    f: std::os::raw::c_float,
}

type FnOptionsCreate = unsafe extern "C" fn() -> *mut c_void;
type FnOptionsDestroy = unsafe extern "C" fn(*mut c_void);
type FnParseFromData =
    unsafe extern "C" fn(*const c_char, usize, *const c_void, *mut *mut c_void) -> i32;
type FnGetImageSize = unsafe extern "C" fn(*const c_void) -> ResvgSize;
type FnRender = unsafe extern "C" fn(*const c_void, ResvgTransform, u32, u32, *mut c_char);
type FnTreeDestroy = unsafe extern "C" fn(*mut c_void);
type FnTransformIdentity = unsafe extern "C" fn() -> ResvgTransform;

/// 上游那份库 —— 句柄与函数指针都留着（库不能被卸 ⇒ 放 static 里）。
struct Upstream {
    _lib: libloading::Library,
    options_create: FnOptionsCreate,
    options_destroy: FnOptionsDestroy,
    parse_from_data: FnParseFromData,
    get_image_size: FnGetImageSize,
    render: FnRender,
    tree_destroy: FnTreeDestroy,
    transform_identity: FnTransformIdentity,
}

static UPSTREAM: OnceLock<Upstream> = OnceLock::new();

fn load_upstream(path: &str) -> Result<(), String> {
    // SAFETY: 只在 OnceLock 里初始化一次；失败就返回 Err。
    //
    // **Windows 要带 LOAD_WITH_ALTERED_SEARCH_PATH**（0x8）：被加载的 DLL 自己的目录
    // 先进搜索路径 —— 否则上游那份库同目录的依赖 DLL 找不到（PE 的默认搜索顺序里
    // 没有「被加载者自己的目录」）。libloading 的 `Library::new` 是 flags=0。
    #[cfg(windows)]
    let lib: libloading::Library = unsafe {
        libloading::os::windows::Library::load_with_flags(path, 0x0000_0008)
    }
    .map_err(|e| format!("载入 {} 失败：{}", path, e))?
    .into();
    #[cfg(not(windows))]
    let lib = unsafe { libloading::Library::new(path) }
        .map_err(|e| format!("载入 {} 失败：{}", path, e))?;
    unsafe {
        // 先把**函数指针**取出来（Symbol 只是借用 lib ⇒ 取完就 drop）
        let (options_create, options_destroy, parse_from_data, get_image_size, render, tree_destroy, transform_identity) = {
            let oc: libloading::Symbol<FnOptionsCreate> =
                lib.get(b"resvg_options_create\0").map_err(|e| e.to_string())?;
            let od: libloading::Symbol<FnOptionsDestroy> =
                lib.get(b"resvg_options_destroy\0").map_err(|e| e.to_string())?;
            let pd: libloading::Symbol<FnParseFromData> =
                lib.get(b"resvg_parse_tree_from_data\0").map_err(|e| e.to_string())?;
            let gs: libloading::Symbol<FnGetImageSize> =
                lib.get(b"resvg_get_image_size\0").map_err(|e| e.to_string())?;
            let rd: libloading::Symbol<FnRender> =
                lib.get(b"resvg_render\0").map_err(|e| e.to_string())?;
            let td: libloading::Symbol<FnTreeDestroy> =
                lib.get(b"resvg_tree_destroy\0").map_err(|e| e.to_string())?;
            let ti: libloading::Symbol<FnTransformIdentity> =
                lib.get(b"resvg_transform_identity\0").map_err(|e| e.to_string())?;
            (
                *oc, *od, *pd, *gs, *rd, *td, *ti,
            )
        };
        let _ = UPSTREAM.set(Upstream {
            _lib: lib,
            options_create,
            options_destroy,
            parse_from_data,
            get_image_size,
            render,
            tree_destroy,
            transform_identity,
        });
    }
    Ok(())
}

/// **把上游那份库绑进来** —— 由宿主入口调用（它知道路径）。
///
/// # Safety
/// `path` 必须是 NUL 结尾的 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn xpkg_core_bind(path: *const c_char) -> c_int {
    if path.is_null() {
        return -1;
    }
    let cstr = match CStr::from_ptr(path).to_str() {
        Ok(s) => s,
        Err(_) => return -2,
    };
    match load_upstream(cstr) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("resvg-core: {}", e);
            -3
        }
    }
}

// ——————————————————————————————————————————————————————————————
// 渲染
// ——————————————————————————————————————————————————————————————

/// **反预乘**：上游 C API 给的是**预乘 alpha** 的 RGBA，而 PNG 要**直通 alpha**。
///
/// 预乘：`c' = c * a`（c 是直通值，a ∈ [0,1]）
/// 反算：`c = c' / a` ⇒ 整数算法：`c = min(255, (c' * 255 + a/2) / a)`
fn unpremultiply(rgba: &mut [u8]) {
    for px in rgba.chunks_exact_mut(4) {
        let a = px[3];
        if a == 0 {
            px[0] = 0;
            px[1] = 0;
            px[2] = 0;
            continue;
        }
        if a == 255 {
            continue;
        }
        for c in px[..3].iter_mut() {
            let v = (*c as u32) * 255 + (a as u32) / 2;
            *c = (v / a as u32).min(255) as u8;
        }
    }
}

fn encode_png(rgba: &[u8], w: u32, h: u32) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, w, h);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut writer = enc.write_header().map_err(|e| e.to_string())?;
        writer.write_image_data(rgba).map_err(|e| e.to_string())?;
    }
    Ok(out)
}

/// 把一段 SVG 渲染成 PNG 字节（走上游的 C API）。
pub fn render_svg(svg: &str) -> Result<Vec<u8>, String> {
    let up = UPSTREAM.get().ok_or("上游那份库还没绑定（先调 xpkg_core_bind）")?;
    unsafe {
        let opts = (up.options_create)();
        let mut tree: *mut c_void = std::ptr::null_mut();
        let data = svg.as_bytes();
        let rc = (up.parse_from_data)(
            data.as_ptr() as *const c_char,
            data.len(),
            opts,
            &mut tree,
        );
        (up.options_destroy)(opts);
        // 上游的成功约定是 `resvg_error::OK`（= 0）⇒ **0 是成功**
        if rc != 0 || tree.is_null() {
            return Err(format!("SVG 解析失败（上游错误码 {}）", rc));
        }
        let size = (up.get_image_size)(tree);
        let w = size.width.max(1.0).round() as u32;
        let h = size.height.max(1.0).round() as u32;
        let mut rgba = vec![0u8; (w as usize) * (h as usize) * 4];
        (up.render)(
            tree,
            (up.transform_identity)(),
            w,
            h,
            rgba.as_mut_ptr() as *mut c_char,
        );
        (up.tree_destroy)(tree);
        unpremultiply(&mut rgba);
        encode_png(&rgba, w, h)
    }
}

unsafe extern "C" fn core_render_svg(
    svg: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    let bytes = std::slice::from_raw_parts(svg, len);
    let text = String::from_utf8_lossy(bytes).to_string();
    match render_svg(&text) {
        Ok(png) => {
            let mut v = png.into_boxed_slice();
            *out_len = v.len();
            *out = std::ptr::slice_from_raw_parts_mut(v.as_mut_ptr(), v.len()) as *mut u8;
            std::mem::forget(v);
            0
        }
        Err(_) => {
            *out = std::ptr::null_mut();
            *out_len = 0;
            -1
        }
    }
}

unsafe extern "C" fn core_free_buf(p: *mut u8, n: usize) {
    if p.is_null() {
        return;
    }
    drop(Box::from_raw(std::slice::from_raw_parts_mut(p, n)));
}

// ——————————————————————————————————————————————————————————————
// 描述符与入口
// ——————————————————————————————————————————————————————————————

static SLOTS: [XpkgSlot; 1] = [XpkgSlot {
    name: b"render_svg\0".as_ptr() as *const c_char,
    call: Some(core_render_svg),
    in_shape: XPKG_SHAPE_TEXT,
    out_shape: XPKG_SHAPE_BYTES,
}];

// SAFETY: 槽位表只读 —— 名字是 'static 字节串、函数指针不变 ⇒ 可以跨线程共享。
unsafe impl Sync for XpkgSlot {}

unsafe extern "C" fn core_describe(out: *mut XpkgDescriptor) -> c_int {
    if out.is_null() {
        return -1;
    }
    unsafe {
        (*out).abi_version = XPKG_CORE_ABI;
        (*out).struct_size = XPKG_DESCRIPTOR_ABI_SIZE;
        (*out).capability = b"resvg\0".as_ptr() as *const c_char;
        (*out).slots = SLOTS.as_ptr();
        (*out).slot_count = SLOTS.len() as u32;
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

/// 供测试用：上游那份库的候选路径（入口那边用的是同一套规则）。
pub fn upstream_candidates(dir: &PathBuf) -> Vec<PathBuf> {
    let mut names: Vec<String> = Vec::new();
    if let Ok(v) = std::env::var("XPKG_UPSTREAM_LIBS") {
        names.extend(v.split(';').filter(|s| !s.is_empty()).map(|s| s.to_string()));
    }
    if names.is_empty() {
        names.push("libresvg.so".into());
        names.push("libresvg.dylib".into());
        names.push("resvg.dll".into());
    }
    names.iter().map(|n| dir.join(n)).collect()
}
