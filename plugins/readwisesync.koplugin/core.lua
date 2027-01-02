-- Talks to Readwise and matches places in a book. No screens here, so it can be tested on its own.
-- Deletes a highlight only when it was seen being deleted on the other side.
local http = require("socket.http")
local json = require("json")
local logger = require("logger")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local util = require("util")

local Core = { host = "https://readwise.io" }

local function str(v) if type(v) == "string" and v ~= "" then return v end end
local function num(v) if type(v) == "number" then return v end end

-- Readwise --------------------------------------------------------------------

-- Put there by scripts/install.py or this plugin's menu. Without it, the token of KOReader's own exporter is used.
Core.token_file = require("datastorage"):getSettingsDir() .. "/readwise_token.txt"

function Core.token()
    local f = io.open(Core.token_file, "r")
    if f then
        local token = (f:read("*l") or ""):match("^%s*(%S+)%s*$")
        f:close()
        if token then return token end
    end
    local exporter = G_reader_settings:readSetting("exporter")
    return exporter and exporter.readwise and str(exporter.readwise.token)
end

-- When Readwise refuses the token, its fingerprint is kept here. A file, as some requests run in another process;
-- a fingerprint, so that a new token starts afresh.
Core.rejected_file = require("datastorage"):getSettingsDir() .. "/readwise_token_rejected"

local function fingerprint(token) return require("ffi/sha2").md5(token) end

local function rejectedToken()
    local f = io.open(Core.rejected_file, "r")
    if not f then return end
    local known = f:read("*l")
    f:close()
    return known
end

-- "missing", "rejected" or "ok" (which includes: not tried yet)
function Core.tokenState()
    local token = Core.token()
    if not token then return "missing" end
    return rejectedToken() == fingerprint(token) and "rejected" or "ok"
end

-- Only 401 is about the token. Other errors leave things as they are.
local function noteToken(token, code)
    if code == 401 and token then
        local f = io.open(Core.rejected_file, "w")
        if f then
            f:write(fingerprint(token), "\n")
            f:close()
        end
    elseif code < 300 and rejectedToken() then
        os.remove(Core.rejected_file)
    end
end

-- true, false, or nil if Readwise could not be asked
function Core.checkToken(token)
    local code = Core.request("GET", "/api/v2/auth/", nil, token)
    if code == 401 then return false end
    if code and code < 300 then return true end
end

function Core.saveToken(token)
    local f = io.open(Core.token_file, "w")
    if not f then return false end
    f:write(token, "\n")
    return f:close() and true or false
end

-- Emoji come as two halves, \ud83d\udc4b. KOReader's JSON reader leaves them in halves, which is no valid text.
function Core.joinHalves(text)
    return (text:gsub("\\u([dD][89aAbB]%x%x)\\u([dD][c-fC-F]%x%x)", function(high, low)
        local n = 0x10000 + (tonumber(high, 16) - 0xD800) * 0x400 + tonumber(low, 16) - 0xDC00
        return string.char(0xF0 + math.floor(n / 0x40000), 0x80 + math.floor(n / 0x1000) % 0x40, 0x80 + math.floor(n / 0x40) % 0x40, 0x80 + n % 0x40)
    end))
end

-- try_token: one that isn't saved yet
function Core.request(method, path, body, try_token)
    local token = try_token or Core.token()
    local sink, source = {}, nil
    local headers = { ["Authorization"] = "Token " .. (token or "") }
    if body then
        local data = json.encode(body)
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#data)
        source = ltn12.source.string(data)
    end
    socketutil:set_timeout(8, 25)
    local ok, _, code = pcall(http.request, {
        url = Core.host .. path, method = method, headers = headers, source = source,
        sink = socketutil.table_sink(sink),
    })
    socketutil:reset_timeout()
    if not ok or type(code) ~= "number" then
        logger.warn("Readwise sync:", method, "no connection")
        return nil
    end
    if not try_token then noteToken(token, code) end
    local decoded, data = pcall(json.decode, Core.joinHalves(table.concat(sink)))
    if code >= 300 then logger.warn("Readwise sync:", method, "answered", code) end
    return code, decoded and type(data) == "table" and data or nil
end

function Core.getProgress(id)
    local code, data = Core.request("GET", "/api/v3/list/?id=" .. id)
    local doc = code == 200 and data and data.results and data.results[1]
    if doc and doc.id == id then return num(doc.reading_progress) or 0 end
end

function Core.setProgress(id, fraction)
    return Core.request("PATCH", "/api/v3/update/" .. id .. "/", { reading_progress = fraction }) == 200
end

-- A book's number in Readwise's highlights. It has none until its first highlight. Books are listed there with their
-- id, everything else with the address it came from.
function Core.findReview(id, url)
    local code, data = Core.request("GET", "/api/v2/books/?category=" .. (url and "articles" or "books") .. "&source=reader&page_size=1000")
    if code ~= 200 or not data or not data.results then return nil, false end
    for _, book in ipairs(data.results) do
        local address = str(book.source_url)
        if address and (url and address == url or not url and address:match("[^/]+$") == id) then return num(book.id), true end
    end
    return nil, true
end

-- All highlights of a book, and the ids of those deleted in Readwise. Third value is false if the list is incomplete.
function Core.getHighlights(review_id)
    local found, gone, cursor = {}, {}, nil
    for _ = 1, 5 do
        local code, data = Core.request("GET", "/api/v2/export/?includeDeleted=true&ids=" .. review_id
            .. (cursor and "&pageCursor=" .. cursor or ""))
        if code ~= 200 or not data or not data.results then return found, gone, false end
        for _, book in ipairs(data.results) do
            if book.user_book_id == review_id then
                for _, h in ipairs(book.highlights or {}) do
                    local id = str(h.external_id)
                    if id and h.is_deleted == true then
                        gone[id] = true
                    elseif id and str(h.text) and not id:find("^epub%-toc") then -- those are chapter titles
                        table.insert(found, { id = id, text = h.text, note = str(h.note),
                            offset = h.location_type == "offset" and num(h.location) or nil,
                            created = str(h.highlighted_at) or str(h.created_at) })
                    end
                end
            end
        end
        cursor = num(data.nextPageCursor) or str(data.nextPageCursor)
        if not cursor then return found, gone, true end
    end
    return found, gone, false
end

-- Deletes in Readwise what was deleted here
function Core.sendDeleted(state)
    local count = 0
    for id in pairs(state.gone or {}) do
        local code = Core.request("DELETE", "/api/v3/delete/" .. id .. "/")
        if code ~= 204 and code ~= 200 and code ~= 404 then return count, false end
        state.gone[id] = nil
        count = count + 1
    end
    return count, true
end

-- Sends new highlights, and notes that changed here. Returns how many went, and false if it was cut short.
function Core.push(id, items, state)
    local count = 0
    for _, item in ipairs(items) do
        local known, note = state.sent[item.key], item.note or ""
        if not known or (known.id and known.note ~= note) then
            local body = { parent_id = id, content = item.text }
            if known or note ~= "" then body.notes = note end
            local code, data = Core.request("POST", "/api/v3/save/", body)
            if (code == 200 or code == 201) and data and str(data.id) then
                state.sent[item.key] = { id = data.id, note = note }
                state.ids[data.id] = true
                count = count + 1
            elseif code == 400 then
                state.sent[item.key] = { failed = true }
                logger.warn("Readwise sync: passage not found in Readwise's copy", item.key)
            else
                return count, false
            end
        end
    end
    return count, true
end

-- Books in Readwise ------------------------------------------------------------

-- EPUBs that can be downloaded: the ones uploaded by the user. Books bought from Readwise come without a file.
function Core.listBooks()
    local list, cursor = {}, nil
    for _ = 1, 5 do
        local code, data = Core.request("GET", "/api/v3/list/?category=epub&withRawSourceUrl=true"
            .. (cursor and "&pageCursor=" .. cursor or ""))
        if code ~= 200 or not data or not data.results then return nil end
        for _, d in ipairs(data.results) do
            if str(d.raw_source_url) and d.raw_source_url:find("^https://") then
                table.insert(list, { id = d.id, title = str(d.title) or "Untitled", author = str(d.author), url = d.raw_source_url })
            end
        end
        cursor = str(data.nextPageCursor)
        if not cursor then return list end
    end
    return list
end

local function shortTitle(title)
    return (title:lower():gsub("[:%(].*$", ""):gsub("[^%w\128-\255]+", ""))
end

-- The book's number in Readwise Books, which has its own list and sometimes another subtitle.
-- Nothing unless exactly one uploaded book fits.
function Core.findBook(title)
    local code, data = Core.request("GET", "/books/api/v1/books?limit=1000")
    if code ~= 200 or not data or not data.results then return nil end
    local match
    for _, b in ipairs(data.results) do
        if b.creation_origin == "uploaded_ebook" and b.status ~= "deleted" and str(b.title) and shortTitle(b.title) == shortTitle(title) then
            if match then return nil end
            match = num(b.id)
        end
    end
    return match
end

-- Saves a file only once it has fully arrived and really is an EPUB
function Core.download(url, path)
    local part = path .. ".part"
    local handle = io.open(part, "wb")
    if not handle then return false end
    socketutil:set_timeout(15, 180)
    local ok, _, code, headers = pcall(http.request, { url = url, sink = socketutil.file_sink(handle) })
    socketutil:reset_timeout()
    local f = io.open(part, "rb")
    local start, size = f and f:read(2), f and f:seek("end")
    if f then f:close() end
    local expected = type(headers) == "table" and tonumber(headers["content-length"])
    if ok and code == 200 and start == "PK" and (not expected or expected == size) and os.rename(part, path) then
        return true
    end
    os.remove(part)
    logger.warn("Readwise sync: download failed", type(code) == "number" and code or "no connection")
    return false
end

-- Reading sessions. Readwise records a session again if it is sent again, so one that may have
-- arrived is looked up before it is sent a second time.
local function utc(time) return os.date("!%Y-%m-%dT%H:%M:%SZ", time) end

local function arrived(book_id, session)
    local code, data = Core.request("GET", "/books/api/v1/sessions?limit=100&book_ids=" .. book_id
        .. "&started_after=" .. utc(session.started - 60))
    if code ~= 200 or not data or not data.results then return nil end
    for _, s in ipairs(data.results) do
        if s.book_id == book_id and (str(s.started_at) or ""):sub(1, 19) == utc(session.started):sub(1, 19) then return true end
    end
    return false
end

-- `save` stores the state. Returns how many were recorded, and false if some are still waiting.
function Core.sendSessions(book_id, state, save)
    local queue, count = state.sessions or {}, 0
    while queue[1] do
        local s = queue[1]
        local there = false
        if s.unsure then
            there = arrived(book_id, s)
            if there == nil then return count, false end
        end
        if not there then
            s.unsure = true
            save()
            local code, data = Core.request("POST", "/books/api/v1/sessions", { items = { {
                book_id = book_id, format = "ebook",
                started_at = utc(s.started), ended_at = utc(s.ended), paused_seconds = s.paused,
                percent_at_start = s.from, percent_at_end = s.to,
                device = { type = "E-Reader", vendor = "Amazon", model = "Kindle" },
            } } })
            local result = code == 200 and data and data.results and data.results[1]
            if not result then
                if code and code >= 400 and code < 500 then s.unsure = nil end -- refused, so certainly not recorded
                save()
                return count, false
            end
            if result.status == "error" then
                logger.warn("Readwise sync: session refused", json.encode(result.error))
            else
                count = count + 1
            end
        end
        table.remove(queue, 1)
        save()
    end
    return count, true
end

-- Plain text of Readwise's copy: its positions are counted in this text ----------

function Core.plainText(html)
    local t = html:gsub("<!%-%-.-%-%->", ""):gsub("<style.->.-</style>", ""):gsub("<script.->.-</script>", "")
    t = util.htmlEntitiesToUtf8((t:gsub("<[^>]*>", "")))
    return (t:gsub("\194\160", " "))
end

function Core.textPath(id)
    return require("datastorage"):getSettingsDir() .. "/readwise_text_" .. id .. ".txt"
end

function Core.fetchText(id, path)
    local f = io.open(path, "rb")
    if f then
        local text = f:read("*a")
        f:close()
        if #text > 0 then return text end
    end
    local code, data = Core.request("GET", "/api/v3/list/?withHtmlContent=true&id=" .. id)
    local doc = code == 200 and data and data.results and data.results[1]
    if not doc or doc.id ~= id or not str(doc.html_content) then return end
    local text = Core.plainText(doc.html_content)
    f = io.open(path .. ".new", "wb")
    if f then
        f:write(text)
        f:close()
        os.rename(path .. ".new", path)
    end
    return text
end

function Core.length(text)
    return (select(2, text:gsub("[^\128-\191]", "")))
end

-- Finding places ---------------------------------------------------------------

local function squash(text)
    return (text:gsub("\194\160", ""):gsub("\194\173", ""):gsub("%s+", ""))
end
Core.squash = squash

local function chars(text, first, last)
    local list = util.splitToChars(text)
    if first < 0 then first = math.max(1, #list + first + 1) end
    return table.concat(list, "", first, math.min(last or #list, #list))
end

local function lines(text)
    local list = {}
    for line in text:gsub("\194\160", " "):gmatch("[^\r\n]+") do
        line = line:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        if line ~= "" then table.insert(list, line) end
    end
    return list
end

local function heightFraction(document, xp)
    return document:getPosFromXPointer(xp) / math.max(1, document.info.doc_height)
end

local function search(document, text)
    local found = document:findAllText(text, false, 0, 100, false) or {}
    document:clearSelection()
    return found
end

-- KOReader's search stops at italics and links, so look for short runs of words, starting from one end of a
-- line (after skipping `from` words, if given), until one is found. Returns its hits, how many characters lie between it and
-- that end, and how many words to skip to look further.
local function anchor(document, line, from_end, from)
    local words = {}
    for word in line:gmatch("%S+") do table.insert(words, word) end
    for skip = from or 0, math.min(#words - 1, 40) do
        local run, size, last = {}, 0, nil
        for i = 1 + skip, #words do
            local n = from_end and #words + 1 - i or i
            table.insert(run, from_end and 1 or #run + 1, words[n])
            size, last = size + #words[n] + 1, i
            if size >= 18 then break end
        end
        if size >= 18 or skip == 0 or last == #words and size >= 10 then
            local hits = search(document, table.concat(run, " "))
            if #hits > 0 then
                local rest = {}
                for i = 1, skip do table.insert(rest, words[from_end and #words + 1 - i or i]) end
                return hits, Core.length(table.concat(rest)), skip + 1
            end
        end
    end
    return {}, 0
end

-- Moves a place by a number of characters, not counting spaces
local function walk(document, xp, count, forward)
    if count == 0 then return xp end
    local at = xp
    for _ = 1, count * 2 + 20 do
        at = forward and document:getNextVisibleChar(at) or not forward and document:getPrevVisibleChar(at)
        if not at then return end
        local passed = document:getTextFromXPointers(forward and xp or at, forward and at or xp)
        if passed and Core.length(squash(passed)) >= count then return at end
    end
end

local function nearest(document, hits, near, field)
    if near and #hits > 1 then
        table.sort(hits, function(a, b)
            return math.abs(heightFraction(document, a[field]) - near) < math.abs(heightFraction(document, b[field]) - near)
        end)
    end
    return hits
end

-- Exact place of a passage in the open book, or nothing. With several, the one nearest to `near`.
local function locate(document, text, near)
    local parts = lines(text)
    if #parts == 0 then return end
    local wanted = squash(text)
    local starts, ends, skip_first, skip_last = {}, {}, 0, 0
    -- The first words found may only be in some other sentence, so go on with the next ones if nothing fits
    for _ = 1, 4 do
        local old_starts, old_ends = #starts, #ends
        if skip_first then
            local hits, before, further = anchor(document, parts[1], false, skip_first)
            nearest(document, hits, near, "start")
            for i = 1, math.min(#hits, 20) do starts[#starts + 1] = walk(document, hits[i].start, before, false) end
            skip_first = further
        end
        if skip_last then
            local hits, after, further = anchor(document, parts[#parts], true, skip_last)
            nearest(document, hits, near, "end")
            for i = 1, math.min(#hits, 20) do ends[#ends + 1] = walk(document, hits[i]["end"], after, true) end
            skip_last = further
        end
        for i, pos0 in ipairs(starts) do
            for j = i > old_starts and 1 or old_ends + 1, #ends do
                if document:compareXPointers(pos0, ends[j]) == 1 then
                    local got = document:getTextFromXPointers(pos0, ends[j])
                    if got and squash(got) == wanted then return { pos0 = pos0, pos1 = ends[j], text = got } end
                end
            end
        end
        if not skip_first and not skip_last then return end
    end
end

-- Goes up when highlights that could not be placed before are worth another try
Core.MATCHER = 2

-- Readwise writes formatting as Markdown: *italic*, **bold**, [link](address). The book's own text has none of it.
function Core.withoutMarkdown(text)
    text = text:gsub("\\(%p)", function(c) return "\1" .. c:byte() .. "\2" end)
    text = ("\n" .. text):gsub("\n%s*#+%s+", "\n"):gsub("\n%s*>%s+", "\n"):gsub("\n%s*[%-%*]%s+", "\n"):sub(2)
    text = text:gsub("!%[[^%]]*%]%([^%)]*%)", ""):gsub("%[([^%]]*)%]%([^%)]*%)", "%1")
    text = text:gsub("%*%*(.-)%*%*", "%1"):gsub("%*([^%s%*][^%*]*)%*", "%1")
    text = text:gsub("%f[%w_]_([^_]+)_%f[^%w_]", "%1"):gsub("`([^`]+)`", "%1")
    return (text:gsub("\1(%d+)\2", function(n) return string.char(tonumber(n)) end))
end

-- As written first, since a book can have asterisks of its own
function Core.locate(document, text, near)
    local place = locate(document, text, near)
    if place then return place end
    local plain = Core.withoutMarkdown(text)
    if plain ~= text then return locate(document, plain, near) end
end

-- How far a place in the text may be from the same place in the pages. Pictures take room but have no text, which
-- hardly matters in a book and a lot in an article, where a line is rarely there twice anyway.
local function tolerance(text) return #text < 100000 and 1 or 0.1 end

-- How far into Readwise's text the top of a page is
function Core.fractionAt(document, xp, text)
    local page = document:getPageFromXPointer(xp)
    if page >= document:getPageCount() then return 1 end
    local near = heightFraction(document, xp)
    local top, bottom = document:getPageXPointer(page), document:getPageXPointer(page + 1)
    local shown = top and bottom and document:getTextFromXPointers(top, bottom)
    for _, line in ipairs(shown and lines(shown) or {}) do
        if #line >= 25 then
            local pattern = chars(line, 1, 60):gsub("[^%w%s\128-\255]", "%%%0"):gsub("%s+", "%%s+")
            local best, from = nil, 1
            while true do
                local s, e = text:find(pattern, from)
                if not s then break end
                if not best or math.abs(s / #text - near) < math.abs(best / #text - near) then best = s end
                from = e + 1
            end
            if best and math.abs(best / #text - near) <= tolerance(text) then
                return Core.length(text:sub(1, best - 1)) / Core.length(text)
            end
        end
    end
    return near
end

-- Place in the open book for a fraction of Readwise's text
function Core.xpointerAt(document, fraction, text)
    local target, count, byte = math.floor(fraction * Core.length(text)), 0, 1
    for i = 1, #text do
        local b = text:byte(i)
        if b < 128 or b > 191 then
            if count >= target then byte = i break end
            count = count + 1
        end
    end
    for _, line in ipairs(lines(util.fixUtf8(text:sub(byte, byte + 1500), ""))) do
        if #line >= 20 then
            local hit = nearest(document, (anchor(document, line, false)), fraction, "start")[1]
            if hit and math.abs(heightFraction(document, hit.start) - fraction) <= tolerance(text) then return hit.start end
        end
    end
end

-- Readwise gives UTC; KOReader stores local time
function Core.localTime(iso, shift)
    local y, m, d, h, min, s = (iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    local now = os.time()
    if not y then return os.date("%Y-%m-%d %H:%M:%S", now + (shift or 0)) end
    local utc = os.date("!*t", now)
    utc.isdst = nil
    local t = os.time({ year = y, month = m, day = d, hour = h, min = min, sec = s }) + (now - os.time(utc)) + (shift or 0)
    return os.date("%Y-%m-%d %H:%M:%S", t)
end

return Core
