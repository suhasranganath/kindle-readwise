-- The article rules against a pretend Readwise Reader. Run on a Kindle, from KOReader's folder:
--   ./luajit /tmp/kr/tests/articles_test.lua /tmp/kr/plugins
require("setupkoenv")
local PLUGINS = arg[1] or "plugins"
local lfs = require("libs/libkoreader-lfs")
local STORE, DIR = os.tmpname(), "/tmp/readwise_articles"
local fails = 0
local function check(name, ok, ...) if not ok then fails = fails + 1 end print(ok and "ok  " or "FAIL", name, ...) end
os.execute("rm -rf " .. DIR) lfs.mkdir(DIR)
local A = dofile(PLUGINS .. "/readwisesync.koplugin/articles.lua")
local N = os.time{ year = 2027, month = 1, day = 2, hour = 18 }
local DAY = 86400
local null = require("json").null or function() end

-- The pretend Reader
local R, calls, down, busy, lag = {}, {}, false, 0, false
local function add(id, location, age, o)
    o = o or {}
    R[id] = { id = id, title = o.title or "T " .. id, category = o.kind or "article", location = location, reading_progress = o.p or 0,
        reading_time = o.time or "11 mins", source_url = "https://x.org/" .. id, parent_id = null, author = null, site_name = "Site",
        saved_at = A.utc(N - age * DAY) .. ".5+00:00", last_moved_at = A.utc(N - (o.moved or age) * DAY) .. "+00:00",
        last_opened_at = o.opened and A.utc(N - o.opened * DAY) .. "+00:00" or null, first_opened_at = o.opened and "2026-01-01T00:00:00" or null,
        html_content = o.html or "<p>Text of " .. id .. "</p>" }
end
local core = { request = function(method, path, body)
    calls[#calls + 1] = { method, path, body }
    if down then return nil end
    if busy > 0 then busy = busy - 1 return 429 end
    if method == "PATCH" then
        local results = {}
        for _, u in ipairs(body.updates) do
            local d = R[u.id]
            if d and not lag then
                if u.location then d.location = u.location d.last_moved_at = A.utc(N) end
                if u.seen then d.first_opened_at = "2027-01-02T00:00:00" end
            end
            results[#results + 1] = { id = u.id, success = d ~= nil }
        end
        return 200, { results = results }
    end
    local id, location, kind = path:match("[?&]id=(%w+)"), path:match("location=(%w+)"), path:match("category=(%w+)")
    local limit, at = tonumber(path:match("limit=(%d+)")) or 100, tonumber(path:match("pageCursor=(%d+)")) or 0
    local all = {}
    for _, d in pairs(R) do
        if (not id or d.id == id) and (not location or d.location == location) and (not kind or d.category == kind) then all[#all + 1] = d end
    end
    table.sort(all, function(x, y) return x.last_moved_at .. x.id > y.last_moved_at .. y.id end)
    local results = {}
    for i = at + 1, math.min(#all, at + limit) do results[#results + 1] = all[i] end
    return 200, { results = results, nextPageCursor = at + limit < #all and tostring(at + limit) or null }
end }
local slept = 0
A.pause = function(s) slept = slept + s end
local function count(method) local c = 0 for _, x in ipairs(calls) do if x[1] == method then c = c + 1 end end return c end
local function ids(list) local t = {} for _, a in ipairs(list) do t[#t + 1] = a.id end return table.concat(t, " ") end

os.remove(STORE)
local store = require("luasettings"):open(STORE)
local a = A:new(store, core, DIR)
local built = {}
a.builder = { build = function(_, d, html, path) built[#built + 1] = d.id local f = io.open(path, "w") f:write(html) f:close() return true end }

add("s1", "shortlist", 3) add("s2", "shortlist", 2, { kind = "email" }) add("s3", "shortlist", 1, { kind = "epub" })
add("l1", "later", 9, { p = 0.5, opened = 2 }) add("l2", "later", 8, { p = 0.4, opened = 200 }) add("l3", "later", 20, { moved = 1 })
add("l4", "later", 5, { kind = "video" }) add("l5", "later", 5, { kind = "pdf" }) add("l6", "later", 4, { p = 1, opened = 1 })
add("f1", "feed", 1, { kind = "email" }) add("f2", "feed", 3) add("f3", "feed", 30)
add("h1", "later", 1, { kind = "highlight" }) R.h1.parent_id = "l1"

check("nothing known yet", #a:tab("later", N) == 0)
local r = a:fetch(N) check("list arrives", r.list ~= nil and a:apply(r, N))
check("later: newest move first, no books, videos, PDFs or highlights", ids(a:tab("later", N)) == "l3 l6 l2 l1", ids(a:tab("later", N)))
check("shortlist", ids(a:tab("shortlist", N)) == "s2 s1")
check("feed: last 7 days", ids(a:tab("feed", N)) == "f1 f2", ids(a:tab("feed", N)))
check("continue: started, lately, not finished", ids(a:tab("continue", N)) == "l1", ids(a:tab("continue", N)))
R.f1.author, R.f1.site_name = "Writer", "Substack" a:apply(a:fetch(N), N)
check("newsletters go by their writer, articles by their site", a:get("f1").from == "Writer" and a:get("l1").from == "Site")
package.loaded["socketutil"] = {} -- would start the whole device
local F = dofile(PLUGINS .. "/readwisesync.koplugin/articlefile.lua")
local look = F.plainLook('<table width="600"><tr><td style="line-height:9px"><p class=x style=\'font-size:30px\'>A <a href="u" style="color:red">b</a></p><i style="display: none">c</i></td></tr></table>', true)
check("mail styling goes, links and hidden parts stay", look:gsub("%s+", " "):gsub(" >", ">") == '<div><div><div><p>A <a href="u">b</a></p><i style="display:none">c</i></div></div></div>', look)
G_reader_settings = { readSetting = function() end }
local C = dofile(PLUGINS .. "/readwisesync.koplugin/core.lua")
check("emoji arrive whole", require("json").decode(C.joinHalves('{"a":"x \\ud83d\\udc4b \\u2019"}')).a == "x \240\159\145\139 \226\128\153")
check("tables stay in articles", F.plainLook("<table><tr><td>1</td></tr></table>", false) == "<table><tr><td>1</td></tr></table>")
check("minutes read", a:get("l1").minutes == 11)

calls = {} local n, all = a:download(N)
check("downloads all but the feed", n == 6 and all and a:has("s1") and a:has("l2") and not a:has("f1"), n)
calls = {} a:download(N) check("nothing twice", #calls == 0)
for i = 10, 99 do add("m" .. i, "later", i) end
a:apply(a:fetch(N), N) built, calls = {}, {} n = a:download(N)
check("only the newest 50 of Later, in few requests", n == 46 and #calls <= 4, n, #calls)
check("no leftovers among the wanted", #a:leftovers(function() return false end, function() return false end, N) == 0)

-- next one
local function any() return true end
check("next goes down the list", a:nextAfter("l3", "later", any).id == "l6")
check("and starts over at its end", a:nextAfter("s1", "shortlist", any).id == "s2")
check("without Wi-Fi only what is here", a:nextAfter("f1", "feed", function(x) return a:has(x.id) end) == nil)

-- moving
calls = {} check("only to Later and Archive", not a:move("s1", "shortlist", N) and not a:move("zz", "archive", N))
a:move("l3", "archive", N) check("gone at once", not ids(a:tab("later", N)):find("l3") and a:waiting())
check("its file waits for Readwise to know", #a:leftovers(any, function() return false end, N) == 0)
lag = true a:apply(a:fetch(N + 1), N + 1)
check("stays gone though Readwise's list is behind", not ids(a:tab("later", N)):find("l3") and not a:waiting())
lag = false R.l3.location = "archive" a:apply(a:fetch(N + 400), N + 400)
check("then its file can go", ids({ { id = a:leftovers(any, function() return false end, N)[1] } }) == "l3")
check("unless something in it was not sent", #a:leftovers(any, function(id) return id == "l3" end, N) == 0)
a:forget("l3") check("forgotten", not a:has("l3") and a:get("l3") == nil)

down = true a:move("l6", "archive", N + 500) r = a:fetch(N + 500)
check("offline: the move waits and the list stays", not a:apply(r, N + 500) and a:waiting() and #a:tab("later", N) > 50)
store = require("luasettings"):open(STORE) local b = a.builder a = A:new(store, core, DIR) a.builder = b
check("also after a restart", a:waiting() and a:get("l6").location == "archive")
down = false a:apply(a:fetch(N + 9000), N + 9000) check("sent later", R.l6.location == "archive" and not a:waiting())
a:move("l2", "archive", N + 9000) R.l2.last_moved_at = A.utc(N + 9500) .. "+00:00"
a:apply(a:fetch(N + 20000), N + 20000) check("moved in Readwise since: that counts", R.l2.location == "later" and a:get("l2").location == "later" and not a:waiting())
a:move("f2", "later", N + 20000) a:apply(a:fetch(N + 20001), N + 20001) check("saved from the feed", R.f2.location == "later" and ids(a:tab("feed", N)) == "f1")
R.s2 = nil a:move("s2", "archive", N + 20002) a:apply(a:fetch(N + 20003), N + 20003) check("deleted there: not asked for ever", not a:waiting())

-- seen and progress
a:markSeen("f1", N + 20100) a:apply(a:fetch(N + 20101), N + 20101) check("seen is sent", R.f1.first_opened_at ~= null and a:get("f1").seen)
a:touch("m10", N + 20200, 0.6) r = a:fetch(N + 20201) a:apply(r, N + 20201)
check("own progress holds while Readwise catches up", a:get("m10").progress == 0.6 and ids(a:tab("continue", N + 20201)):find("m10") ~= nil)
a:apply(a:fetch(N + 21000), N + 21000) check("then Readwise's counts", a:get("m10").progress == 0)
local sig = a:signature() a:apply(a:fetch(N + 21001), N + 21001) check("same list, same look", a:signature() == sig)

busy = 2 slept = 0 r = a:fetch(N + 21002) check("too many requests: waits and goes on", r.list ~= nil and slept == 30, slept)
busy = 99 r = a:fetch(N + 21003) check("still too many: old list kept", r.list == nil and not a:apply(r, N) and #a:tab("later", N) > 50) busy = 0
-- the other process and back, through JSON
local json = require("json") r = json.decode(json.encode(a:fetch(N + 21004))) check("survives JSON", a:apply(r, N + 21004) and a:signature() == sig)
check("link from the file name", a:link(DIR .. "/s1.epub").id == "s1" and a:link(DIR .. "/s1.epub").article and a:link("/mnt/us/documents/Books/x.epub") == nil)
os.remove(STORE) os.execute("rm -rf " .. DIR)
print(fails == 0 and "ALL OK" or fails .. " FAILED")
os.exit(fails == 0 and 0 or 1)
