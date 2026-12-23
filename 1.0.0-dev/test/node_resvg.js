// resvg 的 **node 测试**
const fs = require("fs");
const m = { exports: {} };
process.dlopen(m, process.argv[2]);
const resvg = m.exports;
const svg = fs.readFileSync(process.argv[3], "utf8");
const png = resvg.render(svg);
if (png.length <= 0) { console.error("FAIL 空 PNG"); process.exit(1); }
if (png.slice(0, 4).toString("hex") !== "89504e47") { console.error("FAIL 魔数不对"); process.exit(1); }
console.log("ok   node: resvg.render ⇒ " + png.length + " 字节 PNG");
const png2 = resvg.render(svg, { dpi: 144 });
if (png2.length <= 0) { console.error("FAIL dpi 没出 PNG"); process.exit(1); }
console.log("ok   node: resvg.render(svg, {dpi:144})");
