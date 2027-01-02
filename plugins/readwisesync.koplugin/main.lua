local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local NEAR = 0.005 -- half a percent: closer than this counts as the same page

local Sync = WidgetContainer:extend{
    name = "readwisesync",
    is_doc_only = false,
}

-- Articles from Readwise Reader have their own file
dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "articlesync.lua")(Sync)

function Sync:core()
    Sync.core_module = Sync.core_module or dofile(self.path .. "/core.lua")
    return Sync.core_module
end

function Sync:store()
    if not Sync.settings then
        Sync.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/readwise_sync.lua")
        -- Links can be added from outside with this file. Editing readwise_sync.lua itself while KOReader runs
        -- doesn't work, as KOReader writes its own copy over it.
        local new = DataStorage:getSettingsDir() .. "/readwise_links_new.lua"
        local ok, links = pcall(dofile, new)
        if ok and type(links) == "table" then
            local known = Sync.settings:readSetting("links", {})
            for file, link in pairs(links) do
                known[file] = known[file] or {}
                for key, value in pairs(link) do known[file][key] = value end
            end
            Sync.settings:flush()
            os.remove(new)
        end
    end
    return Sync.settings
end

function Sync:sessionsModule()
    Sync.sessions_module = Sync.sessions_module or dofile(self.path .. "/sessions.lua")
    return Sync.sessions_module
end

function Sync:shelves()
    if not Sync.shelves_object then
        Sync.shelves_object = dofile(self.path .. "/shelves.lua"):new(self:store(), self:core())
    end
    return Sync.shelves_object
end

-- links: file -> { id, title, book_id, review_id }. book_id is the book in Readwise Books, for reading sessions;
-- review_id is the one in Readwise's highlights, for deletions. Only books listed there are ever touched.
function Sync:link(file)
    return file and (self:store():readSetting("links", {})[file] or self:articles():link(file))
end

function Sync:state(file)
    local books = self:store():readSetting("books", {})
    local article = self:articles().idOf(file)
    if article then file = "article:" .. article end
    books[file] = books[file] or { sent = {}, ids = {} }
    return books[file]
end

function Sync:text(link)
    if not self.book_text then
        self.book_text = self:core().fetchText(link.id, self:core().textPath(link.id))
    end
    return self.book_text
end

function Sync:init()
    self.ui.menu:registerToMainMenu(self)
    self.trySync = function() self:whenOnline() end
end

local function online()
    return NetworkMgr:isConnected() and NetworkMgr:isOnline()
end

-- "missing", "rejected" or "ok"
function Sync:tokenState() return self:core().tokenState() end

-- Without a usable token this asks for one, and goes on with after() once it works
function Sync:hasToken(after)
    local state = self:tokenState()
    if state == "ok" then return true end
    self:enterToken(after, state == "rejected" and _("Readwise doesn't accept the saved token. Enter a new one.") or nil)
    return false
end

function Sync:enterToken(after, note, typed)
    local dialog
    dialog = InputDialog:new{
        title = _("Readwise access token"),
        description = (note and note .. "\n\n" or "")
            .. _("Open this page on your phone or computer:\nreadwise.io/access_token\nThen type the token here. It stays on this Kindle."),
        input = typed or "",
        input_hint = self:core().token() and _("A token is saved. Type a new one to replace it.") or _("Your token"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local token = dialog:getInputText():match("^%s*(%S+)%s*$")
                if not token then return end
                UIManager:close(dialog)
                self:useToken(token, after)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- A token Readwise refuses is not saved, so a typing mistake can't replace one that works
function Sync:useToken(token, after)
    local core, works = self:core(), nil
    if online() then
        local wait = InfoMessage:new{ text = _("Checking with Readwise…") }
        UIManager:show(wait)
        UIManager:forceRePaint()
        works = core.checkToken(token)
        UIManager:close(wait)
    end
    if works == false then
        return self:enterToken(after, _("Readwise doesn't accept this token. Check it for typing mistakes."), token)
    end
    if not core.saveToken(token) then
        UIManager:show(InfoMessage:new{ text = _("The token could not be saved.") })
        return
    end
    if works then
        os.remove(core.rejected_file)
        self:refreshArticles(true)
    end
    UIManager:broadcastEvent(Event:new("ArticlesChanged")) -- the home page looks at the token again
    if works and after then return after() end
    UIManager:show(InfoMessage:new{ text = works and _("Connected to Readwise.")
        or _("Saved. It could not be checked yet, as Readwise can't be reached. Turn on Wi-Fi and sync.") })
end

function Sync.highlightsOf(annotations)
    local list = {}
    for _, a in ipairs(annotations or {}) do
        if a.drawer and a.pos0 and a.text and a.text ~= "" then
            table.insert(list, { key = a.datetime, text = a.text, note = a.note })
        end
    end
    return list
end

local items = Sync.highlightsOf

-- Opening, waking, closing -----------------------------------------------------

function Sync:onReaderReady()
    self.linked = self.ui.rolling and self:link(self.ui.document.file)
    if not self.linked then return end
    local exporter = self.ui.exporter
    if exporter then
        -- The old export would put a second copy of the same highlights in Readwise
        exporter.onExportCurrentNotes = function()
            UIManager:show(Notification:new{ text = _("This syncs with Readwise directly.") })
        end
    end
    if self.linked.article then self:articleOpened() end
    self:lookAround()
    self:startSession()
    self:startTrying()
end

-- Deletions -------------------------------------------------------------------

-- Remembers which highlights are there now, so that one deleted while the book is open is noticed. Only those are
-- ever deleted in Readwise: a book whose KOReader data was lost must not empty the other side.
function Sync:lookAround()
    self.present = {}
    for _, item in ipairs(items(self.ui.annotation.annotations)) do self.present[item.key] = true end
end

function Sync:noticeDeleted()
    local state, before = self:state(self.ui.document.file), self.present or {}
    self:lookAround()
    for key in pairs(before) do
        local sent = state.sent[key]
        if not self.present[key] and sent then
            if sent.id then
                state.gone = state.gone or {}
                state.gone[sent.id] = true
            end
            state.sent[key] = nil
        end
    end
end

function Sync:removeDeleted(state, gone)
    local count = 0
    for key, sent in pairs(state.sent) do
        if sent.id and gone[sent.id] then
            for index, a in ipairs(self.ui.annotation.annotations) do
                if a.drawer and a.datetime == key then
                    -- A copy stays in the settings file, in case it wasn't meant
                    state.removed = state.removed or {}
                    table.insert(state.removed, { text = a.text, note = a.note, pos0 = a.pos0, pos1 = a.pos1, datetime = key })
                    if #state.removed > 50 then table.remove(state.removed, 1) end
                    self.ui.highlight:deleteHighlight(index)
                    count = count + 1
                    break
                end
            end
            state.sent[key] = nil
        end
    end
    self:lookAround()
    return count
end

function Sync:startTrying()
    self:stopTrying()
    self.wanted = true
    for _, delay in ipairs({ 2, 10, 30, 60 }) do UIManager:scheduleIn(delay, self.trySync) end
end

function Sync:stopTrying()
    self.wanted = false
    UIManager:unschedule(self.trySync)
end

function Sync:whenOnline()
    if self.wanted and self.linked and online() then
        self:stopTrying()
        self:syncOpenBook(false)
    end
end

function Sync:onResume()
    if not self.linked then return end
    if self.reading and self.reading:isOver(os.time()) then self:endSession() end
    self:startSession()
    self:startTrying()
end

function Sync:onNetworkConnected()
    if self:articles():waiting() then UIManager:scheduleIn(5, function() self:refreshArticles() end) end
    if self:shelves():waiting() then UIManager:scheduleIn(4, function() self:refreshShelves() end) end
    if self.wanted then UIManager:scheduleIn(1, self.trySync) end
end

function Sync:onSuspend()
    if not self.linked then return end
    self:stopTrying()
    self:noticeDeleted()
    if self.reading then
        -- Waking up soon goes on with the same session. Kept on file in case KOReader doesn't wake up.
        self.reading:settle(os.time())
        self:rememberProgress()
        self:state(self.ui.document.file).reading = self.reading.parts
    end
    self:store():flush()
end

-- Reading sessions -------------------------------------------------------------

function Sync:startSession()
    local state, document, now = self:state(self.ui.document.file), self.ui.document, os.time()
    if not self.reading then
        self.reading = self:sessionsModule():new(state.reading)
        if self.reading:isOver(now) then self:endSession() end
    end
    self.reading = self.reading or self:sessionsModule():new()
    if self.linked.article then self.reading.SHORTEST, self.reading.SETTLED = 10, 45 end -- soon read, so soon settled
    state.reading = nil
    local page = document:getCurrentPage()
    self.reading:page(page, document:getPageXPointer(page), now)
end

-- Puts the finished sessions in the queue. The book has to be open still, to work out the positions.
function Sync:endSession()
    if not self.reading then return end
    local core, document, text = self:core(), self.ui.document, self:text(self.linked)
    local state = self:state(document.file)
    self.reading:settle(os.time())
    self:rememberProgress()
    self.read_seconds = 0
    state.sessions = state.sessions or {}
    local wanted = self.linked.book_id and self:store():nilOrTrue("send_sessions")
    for _, part in ipairs(self.reading:finish(os.time())) do
        self.read_seconds = self.read_seconds + part.read
        -- Time spent on a glimpse counts, its pages don't
        local from = text and core.fractionAt(document, part.real and part.from or state.place or part.from, text)
        local to = text and core.fractionAt(document, part.real and part.to or state.place or part.from, text)
        if from and wanted then
            table.insert(state.sessions, {
                started = part.started, ended = part.ended,
                paused = math.max(0, part.ended - part.started - part.read),
                from = from, to = math.max(from, to),
            })
        end
    end
    state.reading = nil
    self.reading = nil
end

function Sync:sendSessions(state, link)
    if not link.book_id or not state.sessions or #state.sessions == 0 then return true end
    if not self:store():nilOrTrue("send_sessions") then return true end
    local count, ok = self:core().sendSessions(link.book_id, state, function() self:store():flush() end)
    logger.info("Readwise sync: reading sessions sent", count, "complete", ok)
    return ok
end

function Sync:onPageUpdate(page)
    if not self.linked or not self.reading or type(page) ~= "number" or page == self.last_page then return end
    self.last_page = page
    self.reading:page(page, self.ui.document:getPageXPointer(page), os.time())
end

-- Works out the reader's place, forward or back. Glimpses elsewhere leave it alone.
function Sync:rememberProgress()
    if not self.reading then return end
    local state, document = self:state(self.ui.document.file), self.ui.document
    local place = self.reading:follow(state.place, function(xp) return document:getPageFromXPointer(xp) end)
    if not place or place == state.place then return end
    local text = self:text(self.linked)
    if text then
        state.place = place
        state.pending = self:core().fractionAt(document, place, text)
    end
end

function Sync:onCloseDocument()
    if not self.linked then return end
    self:stopTrying()
    local ok, err = pcall(self.noticeDeleted, self)
    if not ok then logger.warn("Readwise sync: deletions not noticed", err) end
    ok, err = pcall(self.endSession, self)
    if not ok then logger.warn("Readwise sync: session not saved", err) end
    self:store():flush()
    local file, link, list = self.ui.document.file, self.linked, items(self.ui.annotation.annotations)
    local summary = self.ui.doc_settings and self.ui.doc_settings:readSetting("summary")
    local complete = type(summary) == "table" and summary.status == "complete"
    local percent = self.ui.document:getCurrentPage() / math.max(1, self.ui.document:getPageCount())
    local seconds = self.read_seconds or 0
    local after = link.article and self:articleClosing(file, link, list, self:state(file).pending)
    self.linked, self.book_text, self.read_seconds = nil, nil, nil
    -- Sent once the book is closed. If this doesn't get to run, it all goes next time.
    UIManager:scheduleIn(1, after or function()
        if online() then self:send(file, link, list) end
        self:suggestShelf(file, link, percent, complete, seconds)
    end)
end

-- Shelves ----------------------------------------------------------------------

-- Returns ok, changed
function Sync:refreshShelves()
    if not online() or not self:core().token() then return false, false end
    local ok, done, changed = pcall(function() return self:shelves():refresh() end)
    if not ok then
        logger.warn("Readwise sync: shelves", done)
        return false, false
    end
    logger.info("Readwise sync: shelves", "ok", done, "changed", changed)
    return done, changed
end

-- Moves a book and tells Readwise, now or when Wi-Fi is back
function Sync:moveToShelf(file, shelf)
    local shelves = self:shelves()
    if not shelves:move(file, shelf) then
        UIManager:show(InfoMessage:new{ text = _("This book has no entry in Readwise Books, so it can't be put on a shelf.") })
        return false
    end
    UIManager:broadcastEvent(Event:new("RefreshHomePage"))
    UIManager:scheduleIn(0.3, function()
        self:refreshShelves()
        UIManager:broadcastEvent(Event:new("RefreshHomePage"))
        local book = shelves:get(file)
        local text = T(_("Moved to %1"), shelves.names[shelf])
        if shelves:waiting() then
            text = text .. _(". Readwise gets it when Wi-Fi is on")
        elseif book and book.shelf ~= shelf then
            text = T(_("Readwise kept it on %1"), shelves.names[book.shelf] or book.shelf)
        end
        UIManager:show(Notification:new{ text = text })
    end)
    return true
end

function Sync:suggestShelf(file, link, percent, complete, seconds)
    local shelf = self:shelves():suggest(file, percent, complete, seconds)
    if not shelf then return end
    UIManager:show(ConfirmBox:new{
        text = T(shelf == "finished" and _("Finished \"%1\"?\n\nMove it to your Finished shelf in Readwise?")
            or _("You started \"%1\".\n\nMove it to Currently reading in Readwise?"), link.title or ""),
        ok_text = _("Move it"),
        cancel_text = _("Not now"),
        ok_callback = function() self:moveToShelf(file, shelf) end,
    })
end

-- The sync itself --------------------------------------------------------------

-- Whoever read last decides. If Readwise's place changed since we last saw it, the reader is asked first.
local function changed(state, server)
    return state.server == nil or math.abs(server - state.server) > NEAR
end

function Sync:sendProgress(state, link, server)
    if not state.pending or not server or changed(state, server) then return end
    if math.abs(state.pending - server) > 0.001 then
        if not self:core().setProgress(link.id, state.pending) then return end
        state.server = state.pending
    end
    state.pending = nil
end

function Sync:send(file, link, list)
    local state = self:state(file)
    -- Deletions first: a passage marked again after deleting it must stay
    local _, deleted = self:core().sendDeleted(state)
    local sent, ok = self:core().push(link.id, list, state)
    if ok and state.finished then
        ok = self:core().setProgress(link.id, 1)
        if ok then state.finished, state.pending, state.server = nil, nil, 1 end
    end
    if ok and state.pending then
        local server = self:core().getProgress(link.id)
        self:sendProgress(state, link, server)
        ok = server ~= nil and (state.pending == nil or changed(state, server))
    end
    ok = self:sendSessions(state, link) and deleted and ok
    if link.article and ok then state.clean = true end
    if ok then self:store():saveSetting("synced_at", os.time()) end
    self:store():flush()
    logger.info("Readwise sync: sent", sent, "complete", ok)
    return sent, ok
end

-- KOReader tells highlights apart by their time, so two can't share one
function Sync:freeTime(iso)
    local used = {}
    for _, a in ipairs(self.ui.annotation.annotations) do used[a.datetime] = true end
    local shift, datetime = 0, nil
    repeat
        datetime = self:core().localTime(iso, shift)
        shift = shift + 1
    until not used[datetime]
    return datetime
end

function Sync:addHighlight(h, place)
    local view = self.ui.view.highlight
    local item = {
        page = place.pos0, pos0 = place.pos0, pos1 = place.pos1,
        text = require("util").cleanupSelectedText(place.text),
        note = h.note,
        datetime = self:freeTime(h.created),
        drawer = view.saved_drawer, color = view.saved_color,
        chapter = self.ui.toc:getTocTitleByPage(place.pos0),
    }
    local index = self.ui.annotation:addItem(item)
    self.ui:handleEvent(Event:new("AnnotationsModified", { item, nb_highlights_added = 1, index_modified = index }))
    return item
end

function Sync:receive(state, text, list)
    local core, document = self:core(), self.ui.document
    local added, missed = 0, 0
    local placed = {}
    for _, sent in pairs(state.sent) do
        if sent.id then placed[sent.id] = true end
    end
    for _, h in ipairs(list) do
        -- Those that could not be placed get another try when the matching has improved
        local again = state.matcher ~= core.MATCHER and not placed[h.id] and not (state.gone and state.gone[h.id])
        if not state.ids[h.id] or again then
            local plain = core.squash(core.withoutMarkdown(h.text))
            local mine
            for _, a in ipairs(self.ui.annotation.annotations) do
                if a.drawer and a.text and (core.squash(a.text) == core.squash(h.text) or core.squash(a.text) == plain) and not state.sent[a.datetime] then
                    mine = a
                    break
                end
            end
            if not mine then
                local place = core.locate(document, h.text, h.offset and h.offset / core.length(text))
                if place then
                    mine = self:addHighlight(h, place)
                    added = added + 1
                else
                    missed = missed + 1
                    logger.warn("Readwise sync: could not place highlight", h.id)
                end
            end
            state.ids[h.id] = true
            if mine then state.sent[mine.datetime] = { id = h.id, note = h.note or "" } end
        end
    end
    return added, missed
end

-- Looks up the book's numbers in Readwise that aren't known yet. False if Readwise didn't answer.
function Sync:completeLink(link)
    local ok = true
    if not link.review_id then link.review_id, ok = self:core().findReview(link.id, link.article and (link.url or "")) end
    if not link.article and not link.book_id and link.title then link.book_id = self:core().findBook(link.title) end
    return ok
end

function Sync:syncOpenBook(told)
    local core, link, document = self:core(), self.linked, self.ui.document
    local state = self:state(document.file)
    if not core.token() then
        if told then UIManager:show(InfoMessage:new{ text = _("There is no Readwise token in KOReader.") }) end
        return
    end
    local server = core.getProgress(link.id)
    local text = server and self:text(link)
    if not text then
        if told then UIManager:show(InfoMessage:new{ text = _("Readwise could not be reached. Try again in a moment.") }) end
        return
    end
    self:noticeDeleted()
    local gone, all_gone = core.sendDeleted(state)
    local complete, list, removed_there = self:completeLink(link), {}, {}
    if link.review_id then list, removed_there, complete = core.getHighlights(link.review_id) end
    local removed = self:removeDeleted(state, removed_there)
    local added, missed = self:receive(state, text, list)
    if complete then state.matcher = core.MATCHER end
    local sent, all_sent = core.push(link.id, items(self.ui.annotation.annotations), state)
    complete = complete and all_gone
    self:lookAround()
    self:rememberProgress()
    self:sendProgress(state, link, server)
    self:sendSessions(state, link)
    self:store():flush()
    logger.info("Readwise sync: added", added, "missed", missed, "sent", sent, "deleted here", removed, "deleted there", gone, "complete", complete and all_sent)
    if added + removed > 0 then UIManager:setDirty(self.ui.dialog, "ui") end
    if told or added + sent + missed + removed + gone > 0 then
        local message = T(_("Readwise: %1 new here, %2 sent"), added, sent)
        if removed + gone > 0 then message = message .. T(_(", %1 deleted"), removed + gone) end
        if missed > 0 then message = message .. T(_(", %1 could not be placed"), missed) end
        if not (complete and all_sent) then message = message .. _(". Not finished, the rest goes next time") end
        UIManager:show(Notification:new{ text = message })
    end
    self:offerPage(state, server, text)
end

function Sync:offerPage(state, server, text)
    local core, document = self:core(), self.ui.document
    local news = changed(state, server)
    if news then state.server = server end
    self:store():flush()
    local here = core.fractionAt(document, document:getXPointer(), text)
    if not news or math.abs(server - here) <= NEAR then return end
    UIManager:show(ConfirmBox:new{
        text = T(_("Readwise is at %1%, this Kindle is at %2%.\n\nGo to the place in Readwise?"),
            math.floor(server * 100 + 0.5), math.floor(here * 100 + 0.5)),
        ok_text = _("Go there"),
        cancel_text = _("Stay here"),
        ok_callback = function()
            local xp = core.xpointerAt(document, server, text)
            self.ui.link:addCurrentLocationToStack()
            if xp then
                self.ui:handleEvent(Event:new("GotoXPointer", xp, xp))
            else
                self.ui:handleEvent(Event:new("GotoPercent", server * 100))
            end
            state.place, state.pending = document:getXPointer(), nil
            self:store():flush()
        end,
    })
end

-- New books --------------------------------------------------------------------

Sync.books_dir = "/mnt/us/documents/Books"

function Sync:download(book)
    local util = require("util")
    local BOOKS = self.books_dir
    util.makePath(BOOKS)
    local name = util.getSafeFilename(book.title .. (book.author and " - " .. book.author or ""), BOOKS, 120):gsub("^%.+", "")
    local path, n = BOOKS .. "/" .. name .. ".epub", 1
    while lfs.attributes(path) do
        n = n + 1
        path = BOOKS .. "/" .. name .. " " .. n .. ".epub"
    end
    if not self:core().download(book.url, path) then return false end
    local link = { id = book.id, title = book.title }
    self:completeLink(link)
    self:store():readSetting("links", {})[path] = link
    self:store():readSetting("books", {})[path] = nil -- anything known about an earlier copy
    self:store():flush()
    logger.info("Readwise sync: downloaded", book.title, "sessions", link.book_id ~= nil)
    return true
end

function Sync:missingBooks()
    local list = self:core().listBooks()
    if not list then return end
    local here = {}
    for file, link in pairs(self:store():readSetting("links", {})) do
        if lfs.attributes(file, "mode") == "file" then here[link.id] = true end
    end
    local missing = {}
    for _, book in ipairs(list) do
        if not here[book.id] then table.insert(missing, book) end
    end
    return missing
end

function Sync:getNewBooks(on_change)
    if not self:hasToken(function() self:getNewBooks(on_change) end) then return end
    NetworkMgr:runWhenOnline(function()
        local wait = InfoMessage:new{ text = _("Looking for new books in Readwise…") }
        UIManager:show(wait)
        UIManager:forceRePaint()
        local missing = self:missingBooks()
        UIManager:close(wait)
        if not missing and not self:hasToken(function() self:getNewBooks(on_change) end) then
            return on_change and on_change()
        end
        if not missing or #missing == 0 then
            UIManager:show(InfoMessage:new{ text = missing and _("All your uploaded Readwise books are on this Kindle.")
                or _("Readwise could not be reached. Try again in a moment.") })
            return
        end
        self:chooseBooks(missing, on_change)
    end)
end

function Sync:chooseBooks(missing, on_change)
    local menu
    local function get(books)
        local done, failed = 0, 0
        for i, book in ipairs(books) do
            local wait = InfoMessage:new{ text = T(_("Downloading %1 of %2:\n\n%3"), i, #books, book.title) }
            UIManager:show(wait)
            UIManager:forceRePaint()
            if self:download(book) then done = done + 1 else failed = failed + 1 end
            UIManager:close(wait)
        end
        UIManager:close(menu)
        if on_change then on_change() end
        local text = done == 1 and #books == 1 and T(_("\"%1\" is in your library."), books[1].title)
            or T(_("%1 books are in your library."), done)
        if failed > 0 then text = T(_("%1 downloaded, %2 failed. Try again in a moment."), done, failed) end
        UIManager:show(InfoMessage:new{ text = text })
    end
    local entries = {}
    for _, book in ipairs(missing) do
        table.insert(entries, { text = book.title, mandatory = book.author, callback = function() get({ book }) end })
    end
    if #missing > 1 then
        table.insert(entries, 1, { text = T(_("Get all %1 books"), #missing), bold = true, callback = function() get(missing) end })
    end
    menu = Menu:new{
        title = _("New books in Readwise"),
        subtitle = _("Tap a book to download it"),
        item_table = entries,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        items_mandatory_font_size = 15,
    }
    menu.close_callback = function() UIManager:close(menu) end
    UIManager:show(menu)
end

-- For the home page button: sends what is waiting in linked books. Highlights from the phone need the book open.
function Sync:syncClosedBooks()
    if not self:hasToken() then return end
    NetworkMgr:runWhenOnline(function()
        local books, total, all = 0, 0, true
        for file, link in pairs(self:store():readSetting("links", {})) do
            if DocSettings:hasSidecarFile(file) then
                local sent, ok = self:send(file, link, items(DocSettings:open(file):readSetting("annotations")))
                books, total, all = books + 1, total + sent, all and ok
            end
        end
        for key, state in pairs(self:store():readSetting("books", {})) do
            local id = key:match("^article:(%w+)$")
            if id and state.clean == false and self:articles():has(id) then
                local sent, ok = self:sendArticle(id)
                books, total, all = books + 1, total + sent, all and ok
            end
        end
        self:refreshArticles(true)
        local text
        if not all then
            text = _("Readwise did not take everything. Try again in a moment.")
        else
            text = T(_("Sent %1 new highlights from %2 books and articles.\n\nHighlights from your phone arrive when you open the book."), total, books)
        end
        UIManager:show(InfoMessage:new{ text = text })
    end)
end

function Sync:addToMainMenu(menu_items)
    menu_items.readwisesync = {
        text = _("Readwise book sync"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Sync this book now"),
                enabled_func = function() return self.linked ~= nil and self.linked ~= false end,
                callback = function()
                    NetworkMgr:runWhenOnline(function()
                        self:stopTrying()
                        self:syncOpenBook(true)
                    end)
                end,
            },
            {
                text = _("Send reading sessions"),
                checked_func = function() return self:store():nilOrTrue("send_sessions") end,
                callback = function()
                    self:store():flipNilOrTrue("send_sessions")
                    self:store():flush()
                    self.reading = nil
                    if self.linked then self:startSession() end
                end,
            },
            {
                text = _("Get new books"),
                enabled_func = function() return not self.ui.document end,
                callback = function() self:getNewBooks() end,
            },
            {
                text = _("Send waiting highlights"),
                enabled_func = function() return not self.ui.document end,
                callback = function() self:syncClosedBooks() end,
            },
            {
                text = _("Readwise token"),
                keep_menu_open = true,
                callback = function() self:enterToken() end,
            },
        },
    }
end

return Sync
