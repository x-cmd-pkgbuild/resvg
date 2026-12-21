// 反预乘对不对：半透明红块 ⇒ 直通 alpha 下的 RGB 应接近 (255,0,0)。
// 若忘了反预乘，会拿到 (128,0,0)（上游给的是预乘值）。
use std::ffi::CString;

fn bind() {
    let name = if cfg!(target_os = "macos") { "libresvg.dylib" } else { "libresvg.so" };
    let path = std::env::var("XPKG_UPSTREAM_LIB")
        .unwrap_or_else(|_| format!("../sourcecode/target/release/{}", name));
    let cpath = CString::new(path).unwrap();
    assert_eq!(unsafe { resvg_core::xpkg_core_bind(cpath.as_ptr()) }, 0);
}

#[test]
fn unpremultiplies_alpha() {
    bind();
    let svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><rect width="4" height="4" fill="rgba(255,0,0,0.5)"/></svg>"##;
    let png = resvg_core::render_svg(svg).expect("渲染失败");

    let dec = png::Decoder::new(std::io::Cursor::new(&png));
    let mut reader = dec.read_info().expect("解 PNG 失败");
    let mut buf = vec![0u8; reader.output_buffer_size()];
    let info = reader.next_frame(&mut buf).expect("读帧失败");
    let px = &buf[..info.buffer_size()];
    let (r, g, b, a) = (px[0], px[1], px[2], px[3]);
    println!("像素 = ({}, {}, {}, {})", r, g, b, a);
    assert_eq!((g, b), (0, 0), "绿色/蓝色不该有值");
    assert_eq!(a, 128, "alpha 应是 128，实际 {}", a);
    assert!(r >= 250, "**红色被预乘了**（{}）—— 反预乘没做对", r);
}
