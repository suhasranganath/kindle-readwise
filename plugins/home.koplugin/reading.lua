--[[ What the home page shows about your reading: time read today, time left in a book, and the highlight of the day.
Times come from KOReader's own reading statistics. Nothing here draws or changes a book. ]]
local BookList = require("ui/widget/booklist")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Reading = {
    FITS = 150,        -- a highlight up to this long shows whole on the home page
    SHORTEST = 60,     -- a word or two says little a month later
    REMEMBERED = 60,   -- highlights not to show again soon
    PAGES_NEEDED = 5,  -- pages read before a book's speed says something
}

-- Time -----------------------------------------------------------------------

local function ask(run)
    local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(path, "mode") ~= "file" then return end
    local ok, result = pcall(function()
        local conn = require("lua-ljsqlite3/init").open(path, "ro")
        local fine, value = pcall(function()
            conn:set_busy_timeout(500)
            return run(conn)
        end)
        conn:close()
        if not fine then error(value, 0) end
        return value
    end)
    if ok then return result end
    logger.warn("Home page: no reading times", result)
end

function Reading.secondsToday(now)
    now = now or os.time()
    local t = os.date("*t", now)
    local midnight = os.time{ year = t.year, month = t.month, day = t.day, hour = 0 }
    return ask(function(conn)
        return tonumber(conn:rowexec(string.format("SELECT sum(duration) FROM page_stat_data WHERE start_time >= %d;", midnight)))
    end) or 0
end

-- Minutes left in a book at the reader's own speed, or nil if too little was read to tell
function Reading.minutesLeft(file, percent)
    if not BookList.hasBookBeenOpened(file) then return end
    local md5 = DocSettings:open(file):readSetting("partial_md5_checksum")
    if type(md5) ~= "string" or not md5:match("^%x+$") then return end
    return ask(function(conn)
        local pages, read, seconds = conn:rowexec("SELECT pages, total_read_pages, total_read_time FROM book WHERE md5 = '"
            .. md5 .. "' ORDER BY total_read_time DESC LIMIT 1;")
        pages, read, seconds = tonumber(pages), tonumber(read), tonumber(seconds)
        if not pages or not read or not seconds or read < Reading.PAGES_NEEDED or seconds <= 0 then return end
        return math.max(1, math.floor((1 - percent) * pages * seconds / read / 60 + 0.5))
    end)
end

-- 58 min, 1 h 58 min; `rough` for estimates: 2 h 10 min, 5 h
function Reading.duration(minutes, rough)
    if rough and minutes >= 180 then return math.floor(minutes / 60 + 0.5) .. " h" end
    if rough and minutes >= 60 then minutes = math.floor(minutes / 10 + 0.5) * 10 end
    local h, m = math.floor(minutes / 60), minutes % 60
    if h == 0 then return m .. " min" end
    return m == 0 and h .. " h" or h .. " h " .. m .. " min"
end

-- Highlights -----------------------------------------------------------------

-- In quotation marks, with those inside it made single
function Reading.quote(text)
    text = text:gsub("%s+", " "):match("^%s*(.-)%s*$")
    local _, opened = text:gsub("“", "")
    local _, closed = text:gsub("”", "")
    if opened == closed + 1 and text:sub(1, 3) == "“" then text = text:sub(4)
    elseif closed == opened + 1 and text:sub(-3) == "”" then text = text:sub(1, -4) end
    return "“" .. text:gsub("“", "‘"):gsub("”", "’") .. "”"
end

local function length(text) return select(2, text:gsub("[^\128-\191]", "")) end

local function highlightsIn(file)
    local list = {}
    if lfs.attributes(file, "mode") ~= "file" or not BookList.hasBookBeenOpened(file) then return list end
    for _, a in ipairs(DocSettings:open(file):readSetting("annotations") or {}) do
        if a.drawer and type(a.text) == "string" and a.text:match("%S") then
            table.insert(list, { file = file, text = a.text, page = a.page, pos = a.pos0, pageno = a.pageno, at = a.datetime or "" })
        end
    end
    return list
end

local function key(h) return h.file .. "|" .. h.at .. "|" .. h.text:sub(1, 40) end

-- One from any source, each with the same chance: a book with 200 highlights must not drown out the others.
-- Those not seen lately come first, and of these the ones that fit the page and weren't marked today.
function Reading.pick(sources, seen, today, random)
    random = random or math.random
    local function fresh(h) return not seen[key(h)] and h.at:sub(1, 10) ~= today and length(h.text) >= Reading.SHORTEST end
    for _, good in ipairs({
        function(h) return fresh(h) and length(h.text) <= Reading.FITS end,
        fresh,
        function(h) return not seen[key(h)] end,
        function() return true end,
    }) do
        local choice = {}
        for _, list in ipairs(sources) do
            local some = {}
            for _, h in ipairs(list) do if good(h) then table.insert(some, h) end end
            if #some > 0 then table.insert(choice, some) end
        end
        if #choice > 0 then
            local some = choice[random(#choice)]
            return some[random(#some)]
        end
    end
end

-- The same one all day, unless it was deleted or `another` is asked for. `files` lists where to look.
function Reading.highlight(files, another, today)
    today = today or os.date("%Y-%m-%d")
    local saved = G_reader_settings:readSetting("home_highlight") or { seen = {} }
    if saved.day == today and saved.key and not another then
        for _, h in ipairs(highlightsIn(saved.file)) do
            if key(h) == saved.key then return h end
        end
    end
    local sources = {}
    for _, file in ipairs(files()) do
        local list = highlightsIn(file)
        if #list > 0 then table.insert(sources, list) end
    end
    local seen = {}
    for _, k in ipairs(saved.seen) do seen[k] = true end
    local h = Reading.pick(sources, seen, today)
    if not h then return end
    saved.day, saved.file, saved.key = today, h.file, key(h)
    table.insert(saved.seen, saved.key)
    while #saved.seen > Reading.REMEMBERED do table.remove(saved.seen, 1) end
    G_reader_settings:saveSetting("home_highlight", saved)
    return h
end

return Reading
