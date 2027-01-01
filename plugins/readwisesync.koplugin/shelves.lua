-- The shelf of each linked book, as in Readwise Books. Kept on file, so the library shows it without Wi-Fi.
-- A move made here waits in `shelf_moves` until Readwise has taken it. If the book was moved in Readwise later
-- than here, Readwise's shelf stays.
local logger = require("logger")

local Shelves = {}
Shelves.__index = Shelves

-- Shelves a book can be moved to, in the order of Readwise's own list
Shelves.list = {
    { "currently_reading", "Currently reading" },
    { "want_to_read", "Want to read" },
    { "finished", "Finished" },
    { "paused", "Paused" },
    { "did_not_finish", "Did not finish" },
}
Shelves.names = { interested = "Interested", unsorted = "No shelf", deleted = "Removed in Readwise" }
for _, shelf in ipairs(Shelves.list) do Shelves.names[shelf[1]] = shelf[2] end

local PATH = "/books/api/v1/books"
local DAY = 86400

local function str(v) if type(v) == "string" and v ~= "" then return v end end
local function num(v) if type(v) == "number" then return v end end

-- Times are compared as text: both sides write UTC as 2027-01-01T09:06:08
function Shelves.utc(time) return os.date("!%Y-%m-%dT%H:%M:%S", time) end
local function stamp(v) return str(v) and v:sub(1, 19) end

function Shelves:new(store, core)
    return setmetatable({ store = store, core = core }, self)
end

function Shelves:known() return self.store:readSetting("shelves", {}) end
function Shelves:moves() return self.store:readSetting("shelf_moves", {}) end
function Shelves:links() return self.store:readSetting("links", {}) end

-- { shelf, changed, started, finished, progress } for a file, or nil if nothing is known yet
function Shelves:get(file)
    local link = file and self:links()[file]
    return link and link.book_id and self:known()[tostring(link.book_id)]
end

local function read(book)
    return {
        shelf = str(book.status) or "unsorted", changed = stamp(book.status_changed_at),
        started = stamp(book.started_reading_at), finished = stamp(book.finished_reading_at),
        progress = num(book.progress),
    }
end

-- Moves a book, for now only here. refresh() takes it to Readwise. False if the book isn't linked.
function Shelves:move(file, shelf, now)
    local link = self:links()[file]
    if not link or not link.book_id then return false end
    local key = tostring(link.book_id)
    local book = self:known()[key] or { shelf = "unsorted" }
    if book.shelf == shelf then return true end
    now = now or os.time()
    local move = { shelf = shelf, at = self.utc(now) }
    if shelf == "finished" and book.shelf == "currently_reading" then
        -- Put back after a slip: the date it was finished stays as it was
        local slip = book.finished and book.left and now - book.left < DAY
        if not slip then move.finished = move.at end
    elseif shelf == "currently_reading" and not book.started then
        move.started = move.at
    end
    local earlier = self:moves()[key]
    if earlier then
        move.started = move.started or earlier.started
        if shelf == "finished" then move.finished = move.finished or earlier.finished end
    end
    if book.shelf == "finished" then book.left = now end
    book.shelf, book.changed = shelf, move.at
    book.started, book.finished = move.started or book.started, move.finished or book.finished
    self:known()[key] = book
    self:moves()[key] = move
    self.store:flush()
    return true
end

function Shelves:waiting() return next(self:moves()) ~= nil end

local function shortTitle(title)
    return (title:lower():gsub("[:%(].*$", ""):gsub("[^%w\128-\255]+", ""))
end

-- The one live book with this title. Uploaded copies go first; audiobooks are another reading.
function Shelves.match(books, title)
    local best, rank, tied
    for _, b in ipairs(books) do
        if num(b.id) and str(b.title) and b.status ~= "deleted" and b.creation_origin ~= "audible"
            and shortTitle(b.title) == shortTitle(title) then
            local r = b.creation_origin == "uploaded_ebook" and 2 or 1
            if not rank or r > rank then best, rank, tied = b, r, false
            elseif r == rank then tied = true end
        end
    end
    return not tied and best or nil
end

-- Sends the waiting moves and brings in every shelf. Returns ok, and whether anything looks different now.
function Shelves:refresh(now)
    now = now or os.time()
    local ids, lost = {}, false
    local links, known = self:links(), self:known()
    for _, link in pairs(links) do
        if link.book_id then table.insert(ids, link.book_id) else lost = true end
    end
    local books = {}
    if #ids > 0 then
        table.sort(ids)
        local code, data = self.core.request("GET", PATH .. "?limit=1000&ids=" .. table.concat(ids, ","))
        if code ~= 200 or not data or not data.results then return false, false end
        for _, b in ipairs(data.results) do books[b.id] = b end
    end
    for _, link in pairs(links) do
        local b = link.book_id and books[link.book_id]
        if link.book_id and (not b or b.status == "deleted") then lost = true end
    end
    -- A book without a match, or whose entry was removed there, may have another entry. That takes the whole list,
    -- so it is looked up once a day, or at once when a new book came.
    local count = #ids
    if lost and (now - (self.store:readSetting("shelves_matched") or 0) > DAY
        or self.store:readSetting("shelves_count") ~= count) then
        local code, data = self.core.request("GET", PATH .. "?limit=1000")
        if code == 200 and data and data.results then
            for _, link in pairs(links) do
                local b = link.book_id and books[link.book_id]
                if link.title and (not b or b.status == "deleted") then
                    local other = self.match(data.results, link.title)
                    if other then
                        logger.info("Readwise sync: another entry for", link.title, link.book_id, "->", other.id)
                        link.book_id = other.id
                        books[other.id] = other
                    end
                end
            end
            self.store:saveSetting("shelves_matched", now)
            count = 0
            for _, link in pairs(links) do if link.book_id then count = count + 1 end end
            self.store:saveSetting("shelves_count", count)
        end
    end
    local moves, items = self:moves(), {}
    for key, move in pairs(moves) do
        local b = books[tonumber(key)]
        local there = b and stamp(b.status_changed_at)
        if not b or b.status == move.shelf or (there and there > move.at) then
            moves[key] = nil -- gone, done already, or decided in Readwise since
        else
            table.insert(items, {
                id = b.id, status = move.shelf,
                finished_reading_at = move.finished and move.finished .. "Z",
                started_reading_at = move.started and not str(b.started_reading_at) and move.started .. "Z" or nil,
            })
        end
    end
    local ok = true
    if #items > 0 then
        local code, data = self.core.request("PATCH", PATH, { items = items })
        if code == 200 and data and data.results then
            for _, result in ipairs(data.results) do
                local key = num(result.id) and string.format("%d", result.id)
                if key and result.status ~= "updated" then
                    logger.warn("Readwise sync: shelf refused for", key)
                    moves[key] = nil
                end
            end
            for key, move in pairs(moves) do
                local b = books[tonumber(key)]
                b.status, b.status_changed_at = move.shelf, move.at
                b.started_reading_at = str(b.started_reading_at) or move.started
                b.finished_reading_at = move.finished or b.finished_reading_at
                moves[key] = nil
            end
        else
            ok = false -- they wait here
        end
    end
    local changed = false
    for _, link in pairs(links) do
        local b, key = link.book_id and books[link.book_id], tostring(link.book_id)
        if b and not moves[key] then
            local new, old = read(b), known[key] or {}
            new.left = old.left
            for _, field in ipairs({ "shelf", "finished", "progress" }) do
                if new[field] ~= old[field] then changed = true end
            end
            known[key] = new
        end
    end
    if ok then self.store:saveSetting("shelves_at", now) end
    self.store:flush()
    return ok, changed
end

-- What to ask after closing a book: "finished", "currently_reading" or nothing. Each is asked once per shelf.
function Shelves:suggest(file, percent, complete, seconds)
    local book = self:get(file)
    if not book then return end
    local want
    if (complete or percent >= 0.98) and book.shelf ~= "finished" then
        want = "finished"
    elseif seconds >= 180 and book.shelf ~= "currently_reading" and book.shelf ~= "finished" and book.shelf ~= "deleted" then
        want = "currently_reading"
    end
    local key = want and book.shelf .. ">" .. want
    if not want or book.asked == key then return end
    book.asked = key
    self.store:flush()
    return want
end

return Shelves
