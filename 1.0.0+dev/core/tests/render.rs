// 薄壳的测试：先绑上游那份库，再渲染。
//
// 上游那份库在哪：构建时用 XPKG_UPSTREAM_LIB 指过来（默认找 ../sourcecode/target/release/libresvg.dylib）。
use std::ffi::CString;

fn upstream_path() -> String {
    if let Ok(p) = std::env::var("XPKG_UPSTREAM_LIB") {
        return p;
    }
    let name = if cfg!(target_os = "macos") {
        "libresvg.dylib"
    } else if cfg!(target_os = "windows") {
        "resvg.dll"
    } else {
        "libresvg.so"
    };
    format!("../sourcecode/target/release/{}", name)
}

#[test]
fn renders_svg_to_png() {
    let path = upstream_path();
    let cpath = CString::new(path.clone()).unwrap();
    let rc = unsafe { resvg_core::xpkg_core_bind(cpath.as_ptr()) };
    assert_eq!(rc, 0, "绑定上游那份库失败（{}）", path);

    let svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="#f00"/></svg>"##;
    let png = resvg_core::render_svg(svg).expect("渲染失败");
    assert!(png.len() > 8, "PNG 太短：{} 字节", png.len());
    assert_eq!(&png[1..4], b"PNG", "不是 PNG");
    println!("PNG {} 字节 ✓", png.len());
}
