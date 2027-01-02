--[[ Articles from Readwise Reader: which there are, where they are, and what still has to be told to Readwise.
No screens here. fetch() and download() are slow, so the plugin runs them in a separate process; that process only
writes files and hands back what it found. Everything in the settings file is changed by KOReader itself. ]]
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

local Articles = {
    kinds = { article = true, email = true, rss = true, tweet = true }, -- EPUBs are in the library; PDFs and videos don't suit the screen
    names = { new = "Inbox", later = "Later", shortlist = "Shortlist", feed = "Feed", archive = "Archive" },
    OFFLINE = 50, -- newest articles of Later (and of the inbox) kept on the Kindle
    FEED_DAYS = 7,
    STARTED_DAYS = 180,
}
Articles.__index = Articles

local DAY = 24 * 3600
local FRESH = 300 -- what was done here counts for this long, even if Readwise's list doesn't show it yet

local function str(v) if type(v) == "string" and v ~= "" then return v end end
local function num(v) if type(v) == "number" then return v end end
local function stamp(v) return str(v) and v:sub(1, 19) end
function Articles.utc(time) return os.date("!%Y-%m-%dT%H:%M:%S", time) end

function Articles:new(store, core, dir)
    return setmetatable({ store = store, core = core, dir = dir }, self)
end

function Articles:list() return self.store:readSetting("list", {}) end
function Articles:moves() return self.store:readSetting("moves", {}) end
function Articles:waiting() return next(self:moves()) ~= nil end
function Articles:get(id) return id and self:list()[id] end

-- Files -------------------------------------------------------------------------

function Articles:file(id) return self.dir .. "/" .. id .. ".epub" end
function Articles:has(id) return lfs.attributes(self:file(id), "mode") == "file" end
function Articles.idOf(file) return file and file:match("/readwise_articles/([%w]+)%.epub$") end

-- What the sync needs to know about an open article. Kept apart from the list, which only has what Readwise still shows.
function Articles:link(file)
    local id = self.idOf(file)
    if not id then return end
    local links, a = self.store:readSetting("links", {}), self:get(id)
    if not links[id] and a then links[id] = { id = id, title = a.title, url = a.url, article = true } end
    return links[id]
end

-- Lists -------------------------------------------------------------------------

function Articles.read(d)
    local author, site = str(d.author), str(d.site_name)
    return {
        from = d.category == "email" and (author or site) or site or author, -- a newsletter's site is only "Substack"
        id = d.id, title = str(d.title) or str(d.source_url) or "Untitled", author = author, site = site,
        kind = d.category, location = d.location, url = str(d.source_url), summary = str(d.summary),
        minutes = tonumber((str(d.reading_time) or ""):match("^(%d+)")) or num(d.word_count) and math.ceil(d.word_count / 250) or nil,
        progress = num(d.reading_progress) or 0, seen = str(d.first_opened_at) ~= nil, opened = stamp(d.last_opened_at),
        saved = stamp(d.saved_at), moved = stamp(d.last_moved_at) or stamp(d.saved_at), published = stamp(d.published_date) or str(d.published_date),
    }
end

local function isStarted(a, now)
    return a.location ~= "archive" and a.progress >= 0.02 and a.progress < 0.98
        and (a.opened or "") > Articles.utc(now - Articles.STARTED_DAYS * DAY)
end

-- "continue", or a place in Reader: "new", "later", "shortlist", "feed". Newest first.
function Articles:tab(name, now)
    now = now or os.time()
    local list, key = {}, name == "continue" and "opened" or name == "feed" and "saved" or "moved"
    for _, a in pairs(self:list()) do
        if name == "continue" and isStarted(a, now) or a.location == name then table.insert(list, a) end
    end
    table.sort(list, function(x, y)
        local i, j = x[key] or "", y[key] or ""
        if i ~= j then return i > j end
        return x.id > y.id
    end)
    return list
end

-- The one to read after this: the next further down the tab, else the first above it. `can` tells if it can be opened.
function Articles:nextAfter(id, tab, can)
    local list, at = self:tab(tab), 0
    for i, a in ipairs(list) do if a.id == id then at = i end end
    for i = 1, #list do
        local a = list[(at + i - 1) % #list + 1]
        if a.id ~= id and can(a) then return a end
    end
end

-- Those to keep here for reading without Wi-Fi
function Articles:wanted(now)
    local list, added = {}, {}
    for _, tab in ipairs({ "continue", "shortlist", "later", "new" }) do
        for i, a in ipairs(self:tab(tab, now)) do
            if (tab == "continue" or tab == "shortlist" or i <= self.OFFLINE) and not added[a.id] then
                added[a.id] = true
                table.insert(list, a)
            end
        end
    end
    return list, added
end

-- Changes made here -------------------------------------------------------------

local function change(self, id, now)
    local moves = self:moves()
    moves[id] = moves[id] or {}
    moves[id].at = now or os.time()
    return moves[id]
end

-- Readwise can't be told to put something on the shortlist, so only these
function Articles:move(id, location, now)
    local a = self:get(id)
    if not a or not (location == "later" or location == "archive") then return false end
    now = now or os.time()
    change(self, id, now).location = location
    a.location, a.moved, a.moved_here = location, self.utc(now), now
    self.store:flush()
    return true
end

function Articles:markSeen(id, now)
    local a = self:get(id)
    if not a then return end
    a.seen, a.read_here = true, now or os.time()
    change(self, id, now).seen = true
    self.store:flush()
end

-- Called when an article is opened and, with its progress, when it is closed
function Articles:touch(id, now, progress)
    local a = self:get(id)
    if not a then return end
    now = now or os.time()
    if not a.seen then change(self, id, now).seen = true end
    a.seen, a.read_here, a.opened, a.progress = true, now, self.utc(now), progress or a.progress
    self.store:flush()
end

-- Talking to Readwise, in the separate process ------------------------------------

-- Readwise allows 20 lists a minute, so a refusal is waited out
function Articles:ask(method, path, body)
    local code, data
    for _ = 1, 5 do
        code, data = self.core.request(method, path, body)
        if code ~= 429 then break end
        self.pause(15)
    end
    return code, data
end
Articles.pause = function(seconds) require("ffi/util").sleep(seconds) end

function Articles:sendMoves(now)
    local sent, updates, at = {}, {}, {}
    local function send()
        if #updates == 0 then return true end
        local code, data = self:ask("PATCH", "/api/v3/bulk_update/", { updates = updates })
        if (code ~= 200 and code ~= 207) or not data or type(data.results) ~= "table" then return false end
        for _, r in ipairs(data.results) do
            if r.success ~= true then logger.warn("Readwise articles: change refused", r.id) end
            sent[r.id] = at[r.id] -- a refused one would be refused again; the list then shows Readwise's side
        end
        updates = {}
        return true
    end
    for id, move in pairs(self:moves()) do
        local location = move.location
        -- One that waited may have been moved in Readwise since: the later one counts
        if location and now - move.at > 2 * FRESH then
            local code, data = self:ask("GET", "/api/v3/list/?id=" .. id)
            if code ~= 200 or not data or not data.results then return sent, false end
            local d = data.results[1]
            if not d or (stamp(d.last_moved_at) or "") > self.utc(move.at) then location = nil end
        end
        at[id] = move.at
        if location or move.seen then
            table.insert(updates, { id = id, location = location, seen = move.seen })
        else
            sent[id] = move.at
        end
        if #updates == 50 and not send() then return sent, false end
    end
    return sent, send()
end

-- Everything Reader shows now, or nil if an answer is missing
function Articles:fetchList(now)
    local list = {}
    for _, location in ipairs({ "shortlist", "later", "new", "feed" }) do
        local since = self.utc(now - self.FEED_DAYS * DAY)
        local query = "/api/v3/list/?location=" .. location .. (location == "feed" and "&updatedAfter=" .. since .. "Z" or "")
        local cursor
        for page = 1, 20 do
            local code, data = self:ask("GET", query .. (cursor and "&pageCursor=" .. cursor or ""))
            if code ~= 200 or not data or not data.results then return nil end
            for _, d in ipairs(data.results) do
                if self.kinds[d.category] and not str(d.parent_id)
                        and (location ~= "feed" or (stamp(d.saved_at) or "") >= since) then
                    table.insert(list, self.read(d))
                end
            end
            cursor = str(data.nextPageCursor)
            if not cursor then break end
            if page == 20 then return nil end -- never take a list cut short for the whole
        end
    end
    -- Started in the feed longer ago than the feed goes back
    local there, asked = {}, 0
    for _, a in ipairs(list) do there[a.id] = true end
    for id, a in pairs(self:list()) do
        if a.location == "feed" and not there[id] and isStarted(a, now) and asked < 5 then
            asked = asked + 1
            local code, data = self:ask("GET", "/api/v3/list/?id=" .. id)
            if code ~= 200 or not data or not data.results then return nil end
            local d = data.results[1]
            if d and d.location ~= "archive" then table.insert(list, self.read(d)) end
        end
    end
    return list
end

function Articles:fetch(now)
    local sent, ok = self:sendMoves(now)
    return { sent = sent, list = ok and self:fetchList(now) or nil }
end

-- Takes in what fetch() found. Returns whether the list is complete.
function Articles:apply(result, now)
    now = now or os.time()
    local moves, old = self:moves(), self:list()
    for id, at in pairs(result.sent or {}) do
        if moves[id] and moves[id].at == at then moves[id] = nil end -- unless changed again meanwhile
    end
    if result.list then
        local new = {}
        for _, a in ipairs(result.list) do
            local was, move = old[a.id], moves[a.id]
            if was then
                if move and move.location or was.moved_here and now - was.moved_here < FRESH then
                    a.location, a.moved, a.moved_here = was.location, was.moved, was.moved_here
                end
                if was.read_here and now - was.read_here < FRESH then
                    a.progress, a.opened, a.seen, a.read_here = was.progress, was.opened, was.seen, was.read_here
                end
                a.seen = a.seen or move ~= nil and move.seen == true
            end
            new[a.id] = a
        end
        -- Just moved here, and not in Readwise's list yet
        for id, a in pairs(old) do
            if not new[id] and a.location ~= "archive" and a.moved_here and now - a.moved_here < FRESH then new[id] = a end
        end
        self.store:saveSetting("list", new)
        self.store:saveSetting("refreshed", now)
    end
    self.store:flush()
    return result.list ~= nil
end

-- Tells whether two moments look the same on the screen
function Articles:signature()
    local parts = {}
    for id, a in pairs(self:list()) do
        table.insert(parts, table.concat({ id, a.location, a.title, a.moved or "", tostring(a.seen), string.format("%.2f", a.progress) }, "|"))
    end
    table.sort(parts)
    return table.concat(parts, "\n")
end

-- Downloads ----------------------------------------------------------------------

function Articles:build(d, options)
    if not str(d.html_content) then return false end
    local ok, done = pcall(self.builder.build, self.core, self.read(d), d.html_content, self:file(d.id), options)
    if not ok then logger.warn("Readwise articles: could not make", d.id, done) end
    return ok and done
end

-- One article, for a tap. Returns whether it is there now.
function Articles:getOne(id, options)
    local code, data = self:ask("GET", "/api/v3/list/?withHtmlContent=true&id=" .. id)
    local d = code == 200 and data and data.results and data.results[1]
    return d and d.id == id and self:build(d, options) or false
end

-- Gets the wanted articles that aren't here, in as few requests as possible
function Articles:download(now)
    util.makePath(self.dir)
    local groups, order, count = {}, {}, 0
    for _, a in ipairs(self:wanted(now)) do
        if not self:has(a.id) then
            local key = a.location .. "&category=" .. a.kind
            if not groups[key] then
                groups[key] = { ids = {}, left = 0 }
                table.insert(order, key)
            end
            groups[key].ids[a.id] = true
            groups[key].left = groups[key].left + 1
        end
    end
    for _, key in ipairs(order) do
        local group = groups[key]
        if group.left <= 3 then
            for id in pairs(group.ids) do if self:getOne(id) then count = count + 1 end end
        else
            local cursor
            for _ = 1, 20 do
                local code, data = self:ask("GET", "/api/v3/list/?withHtmlContent=true&limit=20&location=" .. key
                    .. (cursor and "&pageCursor=" .. cursor or ""))
                if code ~= 200 or not data or not data.results then return count, false end
                for _, d in ipairs(data.results) do
                    if group.ids[d.id] then
                        group.left = group.left - 1
                        if self:build(d) then count = count + 1 end
                    end
                end
                cursor = str(data.nextPageCursor)
                if not cursor or group.left <= 0 then break end
                data = nil -- luacheck: ignore
                collectgarbage()
            end
        end
    end
    return count, true
end

-- Files that can go: no longer in Reader's lists, or never opened and no longer among the newest.
-- `keep(id)` is true for an article that is open or has something Readwise hasn't got yet.
function Articles:leftovers(opened, keep, now)
    local gone, _, wanted = {}, self:wanted(now)
    if lfs.attributes(self.dir, "mode") ~= "directory" then return gone end
    for name in lfs.dir(self.dir) do
        local id = name:match("^([%w]+)%.epub$")
        if id and not wanted[id] and not self:moves()[id] and not keep(id) then
            local a = self:get(id)
            if not a or a.location == "archive" or not opened(id) then table.insert(gone, id) end
        end
    end
    return gone
end

function Articles:forget(id)
    os.remove(self:file(id))
    self.store:readSetting("links", {})[id] = nil
    local a = self:get(id)
    if a and a.location == "archive" then self:list()[id] = nil end
end

return Articles
