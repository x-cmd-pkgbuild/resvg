#[test]
fn renders_svg_to_png() {
    let svg = r##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="#f00"/></svg>"##;
    let png = resvg_core::render_svg(svg).expect("渲染失败");
    assert!(png.len() > 8, "PNG 太短：{} 字节", png.len());
    assert_eq!(&png[1..4], b"PNG", "不是 PNG");
    println!("PNG {} 字节 ✓", png.len());
}
