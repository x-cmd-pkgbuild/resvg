-- resvg 的**进程内 vs CLI** 对照（in-process 那一侧）
local resvg = require("resvg")
local f = io.open("fixture.svg"); local svg = f:read("*a"); f:close()
local n = tonumber(os.getenv("N") or "50")
local t0 = os.clock()
for i = 1, n do
    local png = resvg.render(svg)
end
local t1 = os.clock()
print(string.format("in-process\t%d\t%.3f\t%.3f", n, (t1 - t0) * 1000, (t1 - t0) * 1000 / n))
