# resvg 的 **python 测试**
import sys
import resvg

svg = open(sys.argv[1], "rb").read()
png = resvg.render(svg)
assert png[:4] == b"\x89PNG", png[:8]
print("ok   python: resvg.render ⇒ %d 字节 PNG" % len(png))
png2 = resvg.render(svg, 144)
assert png2[:4] == b"\x89PNG"
print("ok   python: resvg.render(svg, 144)")
