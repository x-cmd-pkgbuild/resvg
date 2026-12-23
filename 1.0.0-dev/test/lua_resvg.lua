-- resvg 的 **Lua 测试**
local resvg = require("resvg")

local function eq(a, b, what)
    if a ~= b then
        io.stderr:write("FAIL " .. what .. ": " .. tostring(a) .. " ~= " .. tostring(b) .. "\n")
        os.exit(1)
    end
    print("ok   " .. what)
end

local f = io.open("test/fixture/a.svg")
local svg = f:read("*a")
f:close()

local png = resvg.render(svg)
eq(type(png), "string", "render 返回字符串")
eq(#png > 0, true, "PNG 非空")
eq(string.byte(png, 1), 137, "PNG 魔数 \137")
eq(string.sub(png, 2, 4), "PNG", "PNG 标识")

local png2 = resvg.render(svg, { dpi = 144 })
eq(#png2 > 0, true, "带 dpi 也出 PNG")

print("all lua tests passed")
