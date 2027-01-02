-- The home page's rules for times and highlights. Run on a Kindle, from KOReader's folder:
--   ./luajit /tmp/kr/tests/reading_test.lua /tmp/kr/plugins
require("setupkoenv")
for _, name in ipairs({ "ui/widget/booklist", "docsettings" }) do package.loaded[name] = {} end
local R = dofile((arg[1] or "plugins") .. "/home.koplugin/reading.lua")
local fails = 0
local function check(name, ok, ...) if not ok then fails = fails + 1 end print(ok and "ok  " or "FAIL", name, ...) end

check("minutes", R.duration(45) == "45 min")
check("hours and minutes", R.duration(118) == "1 h 58 min" and R.duration(120) == "2 h")
check("estimates are rounded", R.duration(118, true) == "2 h" and R.duration(74, true) == "1 h 10 min" and R.duration(310, true) == "5 h")
check("quotes inside become single", R.quote(" He said “no”\n to it ") == "“He said ‘no’ to it”")
check("half a pair is dropped", R.quote("“It begins") == "“It begins”" and R.quote("it ends.”") == "“it ends.”")

local function h(file, n, size, day) return { file = file, text = n .. ("x"):rep(size - #n), at = (day or "2026-12-01") .. " 10:00:0" .. n } end
local function first() return 1 end
local long, short, new, tiny = h("a", "1", 400), h("a", "2", 100), h("a", "3", 100, "2027-01-02"), h("a", "4", 10)
local function key(x) return x.file .. "|" .. x.at .. "|" .. x.text:sub(1, 40) end
local seen = {}
check("one that fits comes first", R.pick({ { long, new, tiny, short } }, seen, "2027-01-02", first) == short)
seen[key(short)] = true
check("then a long one", R.pick({ { new, tiny, long, short } }, seen, "2027-01-02", first) == long)
seen[key(long)] = true
check("then what is left", R.pick({ { long, short, new } }, seen, "2027-01-02", first) == new)
seen[key(new)] = true
check("then again from the start", R.pick({ { long, short, new } }, seen, "2027-01-02", first) == long)
check("nothing marked, nothing shown", R.pick({}, {}, "2027-01-02") == nil)
local many, count = {}, 0
for i = 1, 200 do many[i] = h("a", tostring(i), 80) end
for _ = 1, 1000 do if R.pick({ many, { h("b", "1", 80) } }, {}, "2027-01-02").file == "b" then count = count + 1 end end
check("a book with many doesn't drown out the others", count > 400 and count < 600, count)
print(fails == 0 and "ALL OK" or "FAILS " .. fails)
