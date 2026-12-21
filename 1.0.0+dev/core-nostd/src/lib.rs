//! **resvg 的能力实现（薄壳）—— no_std 版**
//!
//! 与 `core/`（std 版）语义一样，只是去掉 std —— 目的是量「语言的 floor」
//! （见 mneme#18）：std 那一版的地板是 129 KB(xz)，这里只剩 alloc + 我们自己那点代码。
//!
//! 为了与 Zig 版可比，PNG 也用 **stored（不压缩）块**。
//!
//! 三处与 std 版不同：
//! - 分配器：自己声明 C 的 malloc/free/realloc；
//! - dlopen/dlsym：自己声明（不引 libloading）；
//! - 一次性初始化：`static mut` + 原子标志（不用 OnceLock）。

#![no_std]
#![allow(clippy::missing_safety_doc)]

extern crate alloc;

use alloc::vec;
use alloc::vec::Vec;
use core::ffi::{c_char, c_int, c_void};
use core::sync::atomic::{AtomicBool, Ordering};

// ——————————————————————————————————————————————————————————————
// ABI（与 shim/xpkg_core.h 一一对应）
// ——————————————————————————————————————————————————————————————

pub const XPKG_CORE_ABI: u32 = 1;
pub const XPKG_VTABLE_ABI_SIZE: u32 = 24;
pub const XPKG_DESCRIPTOR_ABI_SIZE: u32 = 32;

pub const XPKG_SHAPE_TEXT: u32 = 0;
pub const XPKG_SHAPE_BYTES: u32 = 1;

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

#[repr(C)]
pub struct XpkgDescriptor {
    pub abi_version: u32,
    pub struct_size: u32,
    pub capability: *const c_char,
    pub slots: *const XpkgSlot,
    pub slot_count: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct XpkgVtable {
    pub abi_version: u32,
    pub struct_size: u32,
    pub describe: Option<unsafe extern "C" fn(out: *mut XpkgDescriptor) -> c_int>,
    pub free_buf: Option<unsafe extern "C" fn(p: *mut u8, n: usize)>,
}

// ——————————————————————————————————————————————————————————————
// libc：分配器 + 动态加载
// ——————————————————————————————————————————————————————————————

extern "C" {
    fn malloc(n: usize) -> *mut c_void;
    fn realloc(p: *mut c_void, n: usize) -> *mut c_void;
    fn free(p: *mut c_void);

    #[cfg(unix)]
    fn dlopen(filename: *const c_char, flags: c_int) -> *mut c_void;
    #[cfg(unix)]
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;

    #[cfg(windows)]
    fn LoadLibraryExA(filename: *const c_char, hfile: *mut c_void, flags: u32) -> *mut c_void;
    #[cfg(windows)]
    fn GetProcAddress(module: *mut c_void, name: *const c_char) -> *mut c_void;
}

/// 全局分配器 —— 直接用 C 的 malloc/free（no_std 没有默认的那个）。
struct CAlloc;

unsafe impl core::alloc::GlobalAlloc for CAlloc {
    unsafe fn alloc(&self, layout: core::alloc::Layout) -> *mut u8 {
        unsafe { malloc(layout.size()) as *mut u8 }
    }
    unsafe fn dealloc(&self, ptr: *mut u8, _layout: core::alloc::Layout) {
        unsafe { free(ptr as *mut c_void) }
    }
    unsafe fn realloc(
        &self,
        ptr: *mut u8,
        layout: core::alloc::Layout,
        new_size: usize,
    ) -> *mut u8 {
        unsafe { realloc(ptr as *mut c_void, new_size) as *mut u8 }
    }
}

#[global_allocator]
static ALLOC: CAlloc = CAlloc;

#[panic_handler]
fn panic(_info: &core::panic::PanicInfo) -> ! {
    loop {}
}

/// cdylib 缺这个符号就 dlopen 不了（panic=abort 也一样要 personality 例程）。
#[no_mangle]
extern "C" fn rust_eh_personality() {}

/// dlopen —— unix 走 dlopen，Windows 走 LoadLibraryExA（带
/// LOAD_WITH_ALTERED_SEARCH_PATH：被加载的 DLL 自己的目录先进搜索路径）。
unsafe fn open_lib(path: *const c_char) -> *mut c_void {
    #[cfg(unix)]
    {
        const RTLD_NOW: c_int = 2;
        unsafe { dlopen(path, RTLD_NOW) }
    }
    #[cfg(windows)]
    {
        const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x0000_0008;
        unsafe { LoadLibraryExA(path, core::ptr::null_mut(), LOAD_WITH_ALTERED_SEARCH_PATH) }
    }
}

unsafe fn sym(handle: *mut c_void, name: &[u8]) -> *mut c_void {
    #[cfg(unix)]
    {
        unsafe { dlsym(handle, name.as_ptr() as *const c_char) }
    }
    #[cfg(windows)]
    {
        unsafe { GetProcAddress(handle, name.as_ptr() as *const c_char) }
    }
}

// ——————————————————————————————————————————————————————————————
// 上游的 C API
// ——————————————————————————————————————————————————————————————

#[repr(C)]
#[derive(Clone, Copy)]
struct ResvgSize {
    width: f32,
    height: f32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ResvgTransform {
    a: f32,
    b: f32,
    c: f32,
    d: f32,
    e: f32,
    f: f32,
}

type FnOptionsCreate = unsafe extern "C" fn() -> *mut c_void;
type FnOptionsDestroy = unsafe extern "C" fn(*mut c_void);
type FnParseFromData =
    unsafe extern "C" fn(*const c_char, usize, *const c_void, *mut *mut c_void) -> c_int;
type FnGetImageSize = unsafe extern "C" fn(*const c_void) -> ResvgSize;
type FnRender = unsafe extern "C" fn(*const c_void, ResvgTransform, u32, u32, *mut c_char);
type FnTreeDestroy = unsafe extern "C" fn(*mut c_void);
type FnTransformIdentity = unsafe extern "C" fn() -> ResvgTransform;

struct Upstream {
    _lib: *mut c_void, // 库不能被卸 ⇒ 一直留着
    options_create: Option<FnOptionsCreate>,
    options_destroy: Option<FnOptionsDestroy>,
    parse_from_data: Option<FnParseFromData>,
    get_image_size: Option<FnGetImageSize>,
    render: Option<FnRender>,
    tree_destroy: Option<FnTreeDestroy>,
    transform_identity: Option<FnTransformIdentity>,
}

static mut UPSTREAM: Upstream = Upstream {
    _lib: core::ptr::null_mut(),
    options_create: None,
    options_destroy: None,
    parse_from_data: None,
    get_image_size: None,
    render: None,
    tree_destroy: None,
    transform_identity: None,
};

static BOUND: AtomicBool = AtomicBool::new(false);

/// **把上游那份库绑进来** —— 由宿主入口调用（它知道路径）。
#[no_mangle]
pub unsafe extern "C" fn xpkg_core_bind(path: *const c_char) -> c_int {
    if path.is_null() {
        return -1;
    }
    unsafe {
        let lib = open_lib(path);
        if lib.is_null() {
            return -3;
        }
        // dlsym 的结果 ⇒ 函数指针：只能 transmute
        let oc: FnOptionsCreate = unsafe { core::mem::transmute(sym(lib, b"resvg_options_create\0")) };
        let od: FnOptionsDestroy = unsafe { core::mem::transmute(sym(lib, b"resvg_options_destroy\0")) };
        let pd: FnParseFromData = unsafe { core::mem::transmute(sym(lib, b"resvg_parse_tree_from_data\0")) };
        let gs: FnGetImageSize = unsafe { core::mem::transmute(sym(lib, b"resvg_get_image_size\0")) };
        let rd: FnRender = unsafe { core::mem::transmute(sym(lib, b"resvg_render\0")) };
        let td: FnTreeDestroy = unsafe { core::mem::transmute(sym(lib, b"resvg_tree_destroy\0")) };
        let ti: FnTransformIdentity = unsafe { core::mem::transmute(sym(lib, b"resvg_transform_identity\0")) };
        UPSTREAM._lib = lib;
        UPSTREAM.options_create = Some(oc);
        UPSTREAM.options_destroy = Some(od);
        UPSTREAM.parse_from_data = Some(pd);
        UPSTREAM.get_image_size = Some(gs);
        UPSTREAM.render = Some(rd);
        UPSTREAM.tree_destroy = Some(td);
        UPSTREAM.transform_identity = Some(ti);
        BOUND.store(true, Ordering::Release);
    }
    0
}

// ——————————————————————————————————————————————————————————————
// 渲染
// ——————————————————————————————————————————————————————————————

/// 正数的四舍五入（core 里没有 f32::round —— 那在 std 里）。
fn round_pos(x: f32) -> u32 {
    if x <= 1.0 {
        return 1;
    }
    (x + 0.5) as u32
}

/// **反预乘**：上游给的是预乘 alpha 的 RGBA，PNG 要直通 alpha。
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

fn adler32(data: &[u8]) -> u32 {
    let mut a: u32 = 1;
    let mut b: u32 = 0;
    for &byte in data {
        a = (a + byte as u32) % 65521;
        b = (b + a) % 65521;
    }
    (b << 16) | a
}

fn crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xffff_ffff;
    for &byte in data {
        crc ^= byte as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

/// zlib 流：**stored（不压缩）块** —— 合法但体积大（为了与 Zig 版可比）。
fn zlib_stored(data: &[u8]) -> Vec<u8> {
    let mut out: Vec<u8> = Vec::with_capacity(data.len() + 64);
    out.push(0x78); // CMF：deflate，32K 窗口
    out.push(0x01); // FLG：无字典，最快 ⇒ (0x78*256+0x01) % 31 == 0
    let mut pos = 0usize;
    loop {
        let n = core::cmp::min(data.len() - pos, 65535);
        let last = pos + n >= data.len();
        out.push(if last { 1 } else { 0 }); // BFINAL + BTYPE=00
        let len = n as u16;
        out.push((len & 0xff) as u8);
        out.push((len >> 8) as u8);
        out.push((!len & 0xff) as u8);
        out.push(((!len >> 8) & 0xff) as u8);
        out.extend_from_slice(&data[pos..pos + n]);
        pos += n;
        if last {
            break;
        }
    }
    let sum = adler32(data);
    out.extend_from_slice(&sum.to_be_bytes());
    out
}

fn png_chunk(out: &mut Vec<u8>, kind: &[u8; 4], payload: &[u8]) {
    out.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    out.extend_from_slice(kind);
    out.extend_from_slice(payload);
    // CRC 是对 type + data 一起算的
    let mut all: Vec<u8> = Vec::with_capacity(4 + payload.len());
    all.extend_from_slice(kind);
    all.extend_from_slice(payload);
    out.extend_from_slice(&crc32(&all).to_be_bytes());
}

fn encode_png(rgba: &[u8], w: u32, h: u32) -> Vec<u8> {
    // 原始扫描行：每行前面加一个 filter 字节（0 = None）
    let mut raw: Vec<u8> = Vec::with_capacity((h as usize) * (1 + (w as usize) * 4));
    for y in 0..h as usize {
        raw.push(0);
        let row = &rgba[y * (w as usize) * 4..][..(w as usize) * 4];
        raw.extend_from_slice(row);
    }
    let z = zlib_stored(&raw);

    let mut out: Vec<u8> = Vec::with_capacity(z.len() + 64);
    out.extend_from_slice(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]);

    let mut ihdr = [0u8; 13];
    ihdr[0..4].copy_from_slice(&w.to_be_bytes());
    ihdr[4..8].copy_from_slice(&h.to_be_bytes());
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type = RGBA
    png_chunk(&mut out, b"IHDR", &ihdr);
    png_chunk(&mut out, b"IDAT", &z);
    png_chunk(&mut out, b"IEND", &[]);
    out
}

/// 把一段 SVG 渲染成 PNG 字节（走上游的 C API）。
fn render_svg(svg: &[u8]) -> Option<Vec<u8>> {
    if !BOUND.load(Ordering::Acquire) {
        return None;
    }
    unsafe {
        let opts = (UPSTREAM.options_create.unwrap())();
        let mut tree: *mut c_void = core::ptr::null_mut();
        let rc = (UPSTREAM.parse_from_data.unwrap())(
            svg.as_ptr() as *const c_char,
            svg.len(),
            opts,
            &mut tree,
        );
        (UPSTREAM.options_destroy.unwrap())(opts);
        if rc != 0 || tree.is_null() {
            return None;
        }
        let size = (UPSTREAM.get_image_size.unwrap())(tree);
        let w = round_pos(size.width);
        let h = round_pos(size.height);
        let mut rgba: Vec<u8> = vec![0u8; (w as usize) * (h as usize) * 4];
        (UPSTREAM.render.unwrap())(
            tree,
            UPSTREAM.transform_identity.unwrap()(),
            w,
            h,
            rgba.as_mut_ptr() as *mut c_char,
        );
        (UPSTREAM.tree_destroy.unwrap())(tree);
        unpremultiply(&mut rgba);
        Some(encode_png(&rgba, w, h))
    }
}

unsafe extern "C" fn core_render_svg(
    svg: *const u8,
    len: usize,
    out: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    let bytes = core::slice::from_raw_parts(svg, len);
    match render_svg(bytes) {
        Some(png) => {
            // 交给 runtime 的 free_buf 释放 ⇒ 用 malloc/free
            let buf = unsafe { malloc(png.len()) as *mut u8 };
            if buf.is_null() {
                unsafe {
                    *out = core::ptr::null_mut();
                    *out_len = 0;
                }
                return -1;
            }
            unsafe {
                core::ptr::copy_nonoverlapping(png.as_ptr(), buf, png.len());
                *out = buf;
                *out_len = png.len();
            }
            0
        }
        None => {
            unsafe {
                *out = core::ptr::null_mut();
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
    unsafe { free(p as *mut c_void) };
}

// ——————————————————————————————————————————————————————————————
// 描述符与入口
// ——————————————————————————————————————————————————————————————

// SAFETY：槽位表只读 —— 名字是静态字节串、函数指针不变。
unsafe impl Sync for XpkgSlot {}

static SLOTS: [XpkgSlot; 1] = [XpkgSlot {
    name: b"render_svg\0".as_ptr() as *const c_char,
    call: Some(core_render_svg),
    in_shape: XPKG_SHAPE_TEXT,
    out_shape: XPKG_SHAPE_BYTES,
}];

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
