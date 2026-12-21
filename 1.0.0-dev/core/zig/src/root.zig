//! **resvg 的能力实现（薄壳）—— Zig 版**
//!
//! 与 Rust 版（`core/`）**语义完全一样**，只是换了个语言 —— 目的是量「core 用什么
//! 语言写」对 overhead 的影响（见 mneme#18）。
//!
//! 两步：
//! 1. `xpkg_core_bind(上游那份 .so 的路径)` —— 由宿主入口算出路径再传进来；
//! 2. `xpkg_core_init(abi, &vtable)` —— 填出 vtable + 描述符。
//!
//! ABI 与 `shim/xpkg_core.h` 一致（结构体的大小是**写死的常量**，不随指针宽度变）。

const std = @import("std");

// ——————————————————————————————————————————————————————————————
// ABI（与 shim/xpkg_core.h 一一对应）
// ——————————————————————————————————————————————————————————————

pub const XPKG_CORE_ABI: u32 = 1;
pub const XPKG_VTABLE_ABI_SIZE: u32 = 24;
pub const XPKG_DESCRIPTOR_ABI_SIZE: u32 = 32;

pub const XPKG_SHAPE_TEXT: u32 = 0;
pub const XPKG_SHAPE_BYTES: u32 = 1;

/// 一个槽位 —— 所有槽位同一个签名（字节进、字节出）。
pub const XpkgSlot = extern struct {
    name: [*:0]const u8,
    call: ?*const fn (input: [*]const u8, len: usize, out: *?[*]u8, out_len: *usize) callconv(.c) c_int,
    in_shape: u32,
    out_shape: u32,
};

pub const XpkgDescriptor = extern struct {
    abi_version: u32,
    struct_size: u32,
    capability: [*:0]const u8,
    slots: [*]const XpkgSlot,
    slot_count: u32,
};

pub const XpkgVtable = extern struct {
    abi_version: u32,
    struct_size: u32,
    describe: ?*const fn (out: *XpkgDescriptor) callconv(.c) c_int,
    free_buf: ?*const fn (p: ?[*]u8, n: usize) callconv(.c) void,
};

// ——————————————————————————————————————————————————————————————
// 上游的 C API（crates/c-api/resvg.h）
// ——————————————————————————————————————————————————————————————

const ResvgSize = extern struct { width: f32, height: f32 };
const ResvgTransform = extern struct { a: f32, b: f32, c: f32, d: f32, e: f32, f: f32 };

const FnOptionsCreate = *const fn () callconv(.c) ?*anyopaque;
const FnOptionsDestroy = *const fn (?*anyopaque) callconv(.c) void;
const FnParseFromData = *const fn ([*]const u8, usize, ?*const anyopaque, *?*anyopaque) callconv(.c) i32;
const FnGetImageSize = *const fn (*const anyopaque) callconv(.c) ResvgSize;
const FnRender = *const fn (*const anyopaque, ResvgTransform, u32, u32, [*]u8) callconv(.c) void;
const FnTreeDestroy = *const fn (*anyopaque) callconv(.c) void;
const FnTransformIdentity = *const fn () callconv(.c) ResvgTransform;

const Upstream = struct {
    lib: std.DynLib, // 库不能被卸 ⇒ 一直留着
    options_create: FnOptionsCreate,
    options_destroy: FnOptionsDestroy,
    parse_from_data: FnParseFromData,
    get_image_size: FnGetImageSize,
    render: FnRender,
    tree_destroy: FnTreeDestroy,
    transform_identity: FnTransformIdentity,
};

var upstream: ?Upstream = null;

/// **把上游那份库绑进来** —— 由宿主入口调用（它知道路径）。
export fn xpkg_core_bind(path: [*:0]const u8) c_int {
    const p = std.mem.span(path);
    var lib = std.DynLib.open(p) catch return -3;

    const oc = lib.lookup(FnOptionsCreate, "resvg_options_create\x00") orelse return -4;
    const od = lib.lookup(FnOptionsDestroy, "resvg_options_destroy\x00") orelse return -4;
    const pd = lib.lookup(FnParseFromData, "resvg_parse_tree_from_data\x00") orelse return -4;
    const gs = lib.lookup(FnGetImageSize, "resvg_get_image_size\x00") orelse return -4;
    const rd = lib.lookup(FnRender, "resvg_render\x00") orelse return -4;
    const td = lib.lookup(FnTreeDestroy, "resvg_tree_destroy\x00") orelse return -4;
    const ti = lib.lookup(FnTransformIdentity, "resvg_transform_identity\x00") orelse return -4;

    upstream = .{
        .lib = lib,
        .options_create = oc,
        .options_destroy = od,
        .parse_from_data = pd,
        .get_image_size = gs,
        .render = rd,
        .tree_destroy = td,
        .transform_identity = ti,
    };
    return 0;
}

// ——————————————————————————————————————————————————————————————
// 渲染
// ——————————————————————————————————————————————————————————————

/// **反预乘**：上游 C API 给的是**预乘 alpha** 的 RGBA，而 PNG 要**直通 alpha**。
/// 整数算法：`c = min(255, (c' * 255 + a/2) / a)`
fn unpremultiply(rgba: []u8) void {
    var i: usize = 0;
    while (i + 4 <= rgba.len) : (i += 4) {
        const a = rgba[i + 3];
        if (a == 0) {
            rgba[i] = 0;
            rgba[i + 1] = 0;
            rgba[i + 2] = 0;
            continue;
        }
        if (a == 255) continue;
        var c: usize = 0;
        while (c < 3) : (c += 1) {
            const v = @as(usize, rgba[i + c]) * 255 + (@as(usize, a) / 2);
            rgba[i + c] = @intCast(@min(v / @as(usize, a), 255));
        }
    }
}

fn adler32(data: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

/// zlib 流：**stored（不压缩）块** —— 合法但体积大。
/// 这里的目的是量 core 的**地板**，不是做压缩器。
fn zlibStored(allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();
    // zlib 头：CMF=0x78（deflate，32K 窗口）、FLG=0x01（无字典，最快）
    //   ⇒ (0x78 * 256 + 0x01) % 31 == 0（zlib 的校验规则）
    try out.append(0x78);
    try out.append(0x01);

    var pos: usize = 0;
    while (true) {
        const n = @min(data.len - pos, 65535);
        const final: u8 = if (pos + n >= data.len) 1 else 0;
        try out.append(final); // BFINAL + BTYPE=00
        const len: u16 = @intCast(n);
        try out.append(@intCast(len & 0xff));
        try out.append(@intCast(len >> 8));
        try out.append(@intCast(~len & 0xff));
        try out.append(@intCast((~len >> 8) & 0xff));
        try out.appendSlice(data[pos .. pos + n]);
        pos += n;
        if (pos >= data.len) break;
    }

    const sum = adler32(data);
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        try out.append(@intCast((sum >> @intCast(8 * (3 - i))) & 0xff));
    }
    return out.toOwnedSlice();
}

fn pngChunk(list: *std.array_list.Managed(u8), kind: *const [4]u8, payload: []const u8) !void {
    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @intCast(payload.len), .big); // PNG 的长度是大端
    try list.appendSlice(&len_buf);
    try list.appendSlice(kind);
    try list.appendSlice(payload);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(payload);
    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc.final(), .big);
    try list.appendSlice(&crc_buf);
}

fn encodePng(allocator: std.mem.Allocator, rgba: []const u8, w: u32, h: u32) ![]u8 {
    // 原始扫描行：每行前面加一个 filter 字节（0 = None）
    const raw = try allocator.alloc(u8, (@as(usize, h) * (1 + @as(usize, w) * 4)));
    defer allocator.free(raw);
    var p: usize = 0;
    var y: usize = 0;
    while (y < h) : (y += 1) {
        raw[p] = 0;
        p += 1;
        const row = rgba[y * @as(usize, w) * 4 ..][0 .. @as(usize, w) * 4];
        @memcpy(raw[p..][0..row.len], row);
        p += row.len;
    }

    const z = try zlibStored(allocator, raw);
    defer allocator.free(z);

    var out = std.array_list.Managed(u8).init(allocator);
    errdefer out.deinit();
    try out.appendSlice(&[_]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a });

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], w, .big);
    std.mem.writeInt(u32, ihdr[4..8], h, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type = RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    try pngChunk(&out, "IHDR", &ihdr);
    try pngChunk(&out, "IDAT", z);
    try pngChunk(&out, "IEND", "");

    // 交给 runtime 的 free_buf 释放 ⇒ 用 malloc/free（不是 Zig 的 allocator）
    const items = out.items;
    const buf = std.c.malloc(items.len) orelse return error.OutOfMemory;
    @memcpy(@as([*]u8, @ptrCast(buf))[0..items.len], items);
    return @as([*]u8, @ptrCast(buf))[0..items.len];
}

fn renderSvg(allocator: std.mem.Allocator, svg: []const u8) ![]u8 {
    const up = upstream orelse return error.NoUpstream;
    const opts = up.options_create();
    defer up.options_destroy(opts);

    var tree: ?*anyopaque = null;
    const rc = up.parse_from_data(svg.ptr, svg.len, opts, &tree);
    // 上游的成功约定是 resvg_error::OK（= 0）⇒ 0 是成功
    if (rc != 0 or tree == null) return error.ParseFailed;
    defer up.tree_destroy(tree.?);

    const size = up.get_image_size(tree.?);
    const w: u32 = @intFromFloat(@round(@max(size.width, 1.0)));
    const h: u32 = @intFromFloat(@round(@max(size.height, 1.0)));

    const rgba = try allocator.alloc(u8, @as(usize, w) * @as(usize, h) * 4);
    defer allocator.free(rgba);
    up.render(tree.?, up.transform_identity(), w, h, rgba.ptr);
    unpremultiply(rgba);
    return encodePng(allocator, rgba, w, h);
}

fn coreRenderSvg(svg: [*]const u8, len: usize, out: *?[*]u8, out_len: *usize) callconv(.c) c_int {
    const allocator = std.heap.c_allocator;
    const bytes = svg[0..len];
    const png = renderSvg(allocator, bytes) catch {
        out.* = null;
        out_len.* = 0;
        return -1;
    };
    out.* = png.ptr;
    out_len.* = png.len;
    return 0;
}

fn coreFreeBuf(p: ?[*]u8, n: usize) callconv(.c) void {
    const q = p orelse return;
    _ = n;
    std.c.free(@ptrCast(q));
}

// ——————————————————————————————————————————————————————————————
// 描述符与入口
// ——————————————————————————————————————————————————————————————

const SLOTS = [_]XpkgSlot{.{ .name = "render_svg\x00", .call = coreRenderSvg, .in_shape = XPKG_SHAPE_TEXT, .out_shape = XPKG_SHAPE_BYTES }};

fn coreDescribe(out: *XpkgDescriptor) callconv(.c) c_int {
    out.abi_version = XPKG_CORE_ABI;
    out.struct_size = XPKG_DESCRIPTOR_ABI_SIZE;
    out.capability = "resvg\x00";
    out.slots = &SLOTS;
    out.slot_count = SLOTS.len;
    return 0;
}

/// **core 的入口** —— 宿主（shim）拿它换到能力侧的 vtable。
export fn xpkg_core_init(abi_version: u32, out: *XpkgVtable) c_int {
    if (abi_version != XPKG_CORE_ABI) return -2;
    out.abi_version = XPKG_CORE_ABI;
    out.struct_size = XPKG_VTABLE_ABI_SIZE;
    out.describe = coreDescribe;
    out.free_buf = coreFreeBuf;
    return 0;
}
