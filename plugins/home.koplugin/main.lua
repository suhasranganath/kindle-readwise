--[[ Home page plugin: shows HomePage over KOReader's file browser. Everything runs on the Kindle. ]]
local BookList = require("ui/widget/booklist")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local DocumentRegistry = require("document/documentregistry")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local datetime = require("datetime")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local _ = require("gettext")

local BOOKS = "/mnt/us/documents"
local COVERS = DataStorage:getDataDir() .. "/home_covers"
local HIDDEN = { ["spidercat.azw3"] = true }  -- the jailbreak file is not a book
local BOOK_EXT = {}
for ext in ("epub pdf mobi azw azw3 prc djvu fb2 cbz cbr cbt docx rtf chm"):gmatch("%S+") do BOOK_EXT[ext] = true end

-- KOReader opens Amazon's .azw files but refuses the same kind of book when it is named .azw3.
-- Its book engine reads both, so tell it that .azw3 is fine too.
if not DocumentRegistry:hasProvider("book.azw3") then
    DocumentRegistry:addProvider("azw3", "application/vnd.amazon.mobi8-ebook", require("document/credocument"), 90)
end

local Home = WidgetContainer:extend{
    name = "home",
    is_doc_only = false,
}

local function isBook(path)
    local ext = path:match("%.([%w]+)$")
    return ext and BOOK_EXT[ext:lower()] and not path:find("/koreader/", 1, true)
        and DocumentRegistry:hasProvider(path)
end

-- "Author - Title (year, publisher) - site" -> "Title", for books whose title is only their file name
local function cleanTitle(raw)
    local name = raw:gsub("%s*%b()", ""):gsub("%s*%b[]", "")
    name = name:gsub("%s+%-%s+libgen.*$", ""):gsub("%s+%-%s+[Zz]%-?[Ll]ibrary.*$", "")
    name = name:match("^.-%s+%-%s+(.+)$") or name
    name = name:gsub("_", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
    return name ~= "" and name or raw
end

local function coverPath(file)
    return COVERS .. "/" .. require("ffi/sha2").md5(file) .. ".png"
end

local function saveCover(bb, file)
    lfs.mkdir(COVERS)
    local s = math.min(1, 472 / bb:getWidth(), 700 / bb:getHeight())
    local small = RenderImage:scaleBlitBuffer(bb, math.floor(bb:getWidth() * s), math.floor(bb:getHeight() * s), false)
    local path = coverPath(file)
    local ok = small:writeToFile(path .. ".tmp", "png")
    if small ~= bb then small:free() end
    if ok then os.rename(path .. ".tmp", path) end
    return ok
end

function Home:look()
    Home.look_module = Home.look_module or dofile(self.path .. "/kindlelook.lua")
    return Home.look_module
end

function Home:init()
    self:look():firstRun()
    -- Asleep: the cover of the current book, not a "Sleeping" box. Set once, so KOReader's own menu can change it.
    if not G_reader_settings:isTrue("home_sleep_cover_set") then
        G_reader_settings:saveSetting("screensaver_type", "cover")
        G_reader_settings:makeFalse("screensaver_show_message")
        G_reader_settings:makeTrue("home_sleep_cover_set")
    end
    if not G_reader_settings:isTrue("home_sleep_cover_filled") then  -- edge to edge, no black bars at the sides
        G_reader_settings:makeTrue("screensaver_stretch_images")
        G_reader_settings:makeTrue("home_sleep_cover_filled")
    end
    -- Done here, before the book reads its settings. KOReader's DocSettingsLoad event is no use for this:
    -- its docsettingtweak plugin stops that event from reaching other plugins.
    if self.ui.document and self.ui.doc_settings then
        self:look():prepareBook(self.ui.doc_settings, self.ui.document)
    end
    Dispatcher:registerAction("show_home_page", { category = "none", event = "ShowHomePage", title = _("Home page"), general = true })
    self.ui.menu:registerToMainMenu(self)
    self.tick = function() self:onMinute() end
    if self.ui.document then return end
    -- The house icon in the library comes back here instead of the start folder
    self.ui.onHome = function() self:show(); return true end
    if G_reader_settings:nilOrTrue("home_page_at_start") then
        UIManager:nextTick(function()
            if not self.closed then self:show() end
        end)
    end
end

function Home:addToMainMenu(menu_items)
    menu_items.home_page = {
        text = _("Home page"),
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Go to the home page"), callback = function() self:onShowHomePage() end },
            {
                text = _("Kindle look for books"),
                checked_func = function() return self:look():isOn() end,
                callback = function(touchmenu)
                    local look = self:look()
                    if look:isOn() then look:turnOff() else look:turnOn() end
                    if self.ui.document then
                        if touchmenu then touchmenu:closeMenu() end
                        UIManager:nextTick(function() self.ui:reloadDocument() end)
                    else
                        UIManager:show(InfoMessage:new{ text = _("Books will use this the next time you open them.") })
                    end
                end,
            },
            {
                text = _("Open the file browser"),
                enabled_func = function() return not self.ui.document end,
                callback = function() self:hide() end,
            },
            {
                text = _("Show when KOReader opens and after closing a book"),
                checked_func = function() return G_reader_settings:nilOrTrue("home_page_at_start") end,
                callback = function() G_reader_settings:flipNilOrTrue("home_page_at_start") end,
            },
        },
    }
end

-- Reading data ---------------------------------------------------------------

function Home:shelves()
    return self.ui.readwisesync and self.ui.readwisesync:shelves()
end

-- The book read last, when that was, and the ones before it. A book put on the Finished shelf makes way for the
-- next, until it is opened again.
function Home:lastBook()
    local shelves, last, last_at, found, found_at, others = self:shelves(), nil, nil, nil, nil, {}
    for _, item in ipairs(require("readhistory").hist) do
        if isBook(item.file) and lfs.attributes(item.file, "mode") == "file" then
            local book = shelves and shelves:get(item.file)
            local done = book and (book.shelf == "finished" or book.shelf == "did_not_finish")
                and item.time and (book.changed or "") > shelves.utc(item.time)
            if found and not done then
                table.insert(others, item.file)
            elseif not done then
                found, found_at = item.file, item.time or 0
            elseif not last then
                last, last_at = item.file, item.time or 0
            end
        end
    end
    if found then return found, found_at, others end
    return last, last_at, others
end

-- Amazon's copy-protected files (its dictionaries, for one) can't be opened by KOReader. The flag is in the header.
local protected = {}
local function isProtected(path)
    if not path:lower():match("%.azw3?$") and not path:lower():match("%.mobi$") and not path:lower():match("%.prc$") then
        return false
    end
    if protected[path] == nil then
        local result = false
        local f = io.open(path, "rb")
        if f then
            local h = f:read(82)
            if h and #h == 82 and h:sub(61, 68) == "BOOKMOBI" then
                local b1, b2, b3, b4 = h:byte(79, 82)
                f:seek("set", ((b1 * 256 + b2) * 256 + b3) * 256 + b4 + 12)
                local e = f:read(2)
                result = e ~= nil and #e == 2 and e ~= "\0\0"
            end
            f:close()
        end
        protected[path] = result
    end
    return protected[path]
end

-- Every book KOReader can open, as a list of { file, attr }
local function findBooks(dir, depth, list)
    list = list or {}
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return list end
    for name in iter, obj do
        if name:sub(1, 1) ~= "." and not name:match("%.sdr$") and not HIDDEN[name] then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "directory" and depth < 6 then
                findBooks(path, depth + 1, list)
            elseif attr and attr.mode == "file" and isBook(path) and not isProtected(path) then
                table.insert(list, { file = path, attr = attr })
            end
        end
    end
    return list
end

function Home:collectStatus(d)
    local powerd = Device:getPowerDevice()
    d.battery = math.max(0, math.min(100, tonumber(powerd:getCapacity()) or 0))
    d.battery_text = d.battery .. "%" .. (powerd:isCharging() and " +" or "")
    d.wifi = NetworkMgr:isWifiOn() and true or false
    d.time = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    d.date = os.date("%a ") .. tonumber(os.date("%d")) .. os.date(" %B")
    return d
end

function Home:reading()
    Home.reading_module = Home.reading_module or dofile(self.path .. "/reading.lua")
    return Home.reading_module
end

local function percentText(percent) return string.format("%d%%", math.floor(percent * 100 + 0.5)) end

-- Title, author and cover of a book, for the page
function Home:bookItem(file)
    local ok, props = pcall(function() return self.ui.bookinfo:getDocProps(file, nil, true) end)
    props = ok and props or {}
    local raw = file:match("([^/]+)%.%w+$") or file
    local title = props.title or raw
    if raw:sub(1, #title) == title then title = cleanTitle(title) end
    local cover = coverPath(file)
    return { kind = "book", file = file, title = title, by = props.authors and props.authors:gsub("\n", ", ") or nil,
        cover = lfs.attributes(cover, "mode") == "file" and cover or nil }
end

function Home:startedBook(file)
    local item, reading = self:bookItem(file), self:reading()
    item.percent = math.max(0, math.min(1, BookList.getBookInfo(file).percent_finished or 0))
    local minutes = reading.minutesLeft(file, item.percent)
    item.left = minutes and reading.duration(minutes, true) .. " left" or percentText(item.percent) .. " read"
    return item
end

function Home:startedArticle(a)
    local minutes = a.minutes and math.max(1, math.floor(a.minutes * (1 - a.progress) + 0.5))
    return { kind = "article", id = a.id, title = a.title, by = a.from or a.site, percent = a.progress,
        left = minutes and self:reading().duration(minutes, true) .. " left" or percentText(a.progress) .. " read" }
end

-- What was read last goes on top, be it a book or an article; the best of the rest below it
function Home:collectReading(d, articles)
    local book, read_at, others = self:lastBook()
    local started = articles and articles:tab("continue") or {}
    local first, second = book and self:startedBook(book), started[1] and self:startedArticle(started[1])
    if first and second and (started[1].opened or "") > articles.utc(read_at) then first, second = second, first end
    if not first then first, second = second, nil end
    if not second and started[2] and first.kind == "article" then second = self:startedArticle(started[2]) end
    for _, file in ipairs(not second and others or {}) do
        local percent = BookList.getBookInfo(file).percent_finished or 0
        if percent > 0 and percent < 0.98 then
            second = self:startedBook(file)
            break
        end
    end
    d.now, d.also = first, second
end

-- Unread articles: the shortlist, then the newest of Later. Very short ones are mostly posts saved in passing.
function Home:collectNext(d, articles)
    d.next = {}
    if articles and (not d.connect or next(articles:list())) then
        d.next_title, d.next_link, d.next_all = "Read next", "All articles", "articles"
        for _, tab in ipairs({ "shortlist", "later", "new" }) do
            for _, a in ipairs(articles:tab(tab)) do
                if #d.next < 4 and a.progress < 0.02 and (a.minutes or 2) >= 2 then
                    table.insert(d.next, { title = a.title, by = a.from or a.site, right = a.minutes and a.minutes .. " min",
                        action = "article", arg = a })
                end
            end
        end
        if #d.next == 0 and not d.connect then
            local known = articles.store:readSetting("refreshed")
            table.insert(d.next, { action = "articles", title = known and "No unread articles" or "Get your articles",
                by = known and "Save one in Readwise Reader and it shows up here" or "From Readwise Reader" })
        end
        return
    end
    d.next_title, d.next_link, d.next_all = "More of your books", "All books", "library"
    for _, book in ipairs(self:libraryBooks()) do
        if #d.next < 4 and book.file ~= (d.now and d.now.file) and book.file ~= (d.also and d.also.file) and book.shelf ~= "finished" then
            table.insert(d.next, { title = book.title, right = percentText(book.percent or 0), by = book.shelf_name, action = "open", arg = book })
        end
    end
end

function Home:collectHighlight(d, articles, another)
    local h = self:reading().highlight(function()
        local files = {}
        for _, found in ipairs(findBooks(BOOKS, 0)) do table.insert(files, found.file) end
        for id in pairs(articles and articles:list() or {}) do
            if articles:has(id) then table.insert(files, articles:file(id)) end
        end
        return files
    end, another)
    if not h then return end
    local a = articles and articles:get(articles.idOf(h.file))
    local item = a and { kind = "article", id = a.id, title = a.title, by = a.from or a.site } or self:bookItem(h.file)
    for k, v in pairs(h) do item[k] = v end
    item.quote = self:reading().quote(h.text)
    if a then item.pageno = nil end
    d.highlight = item
end

function Home:collectSynced(articles)
    local sync = self.ui.readwisesync
    if not sync then return "Send highlights to Readwise" end
    local at = math.max(sync:store():readSetting("synced_at") or 0, articles and articles.store:readSetting("refreshed") or 0)
    if at == 0 then return "Highlights, articles and shelves" end
    if os.date("%Y%m%d", at) == os.date("%Y%m%d") then
        return "Last synced " .. datetime.secondsToHour(at, G_reader_settings:isTrue("twelve_hour_clock"))
    end
    return "Last synced " .. tonumber(os.date("%d", at)) .. os.date(" %B", at)
end

function Home:collect()
    local d = self:collectStatus({})
    local sync = self.ui.readwisesync
    local articles = sync and sync.articles and sync:articles()
    d.dashboard, d.has_articles = self.ui.trmnl ~= nil, articles and true or false
    local minutes = math.floor(self:reading().secondsToday() / 60)
    d.today = minutes > 0 and self:reading().duration(minutes) or nil
    d.token = sync and sync.tokenState and sync:tokenState()
    d.connect = (d.token == "missing" or d.token == "rejected") and d.token or nil
    self:collectReading(d, articles)
    self:collectNext(d, articles)
    self:collectHighlight(d, articles)
    d.synced = self:collectSynced(articles)
    return d
end

-- Showing and updating -------------------------------------------------------

function Home:show()
    if self.page then
        self:refreshAll()
        return
    end
    local HomePage = dofile(self.path .. "/homepage.lua")
    dofile(self.path .. "/front.lua")(HomePage)
    dofile(self.path .. "/library.lua")(HomePage)
    dofile(self.path .. "/articles.lua")(HomePage)
    self.page = HomePage:new{
        plugin_path = self.path,
        data = self:collect(),
        on_action = function(name, arg) self:act(name, arg) end,
    }
    local sync = self.ui.readwisesync
    local back = sync and sync.takeArticleReturn and sync:takeArticleReturn()
    if back then self.page:openArticles(self:articlesData(), back) end -- from an article to the list it came from
    UIManager:show(self.page)
    self:scheduleTick()
    self:fetchCoverLater()
end

function Home:hide()
    UIManager:unschedule(self.tick)
    if self.page then
        local page = self.page
        self.page = nil
        UIManager:close(page)
    end
end

function Home:isOnTop()
    return self.page and UIManager:getTopmostVisibleWidget() == self.page
end

function Home:refreshAll()
    if not self.page then return end
    self.page:setData(self:collect())
    if self.page.view == "library" then self.page.library = self:libraryBooks() end
    if self.page.view == "articles" then self.page:setArticles(self:articlesData()) end
    self.page:refresh()
    self:scheduleTick()
end

function Home:scheduleTick()
    UIManager:unschedule(self.tick)
    if self.page then UIManager:scheduleIn(61 - tonumber(os.date("%S")), self.tick) end
end

function Home:onMinute()
    if self:isOnTop() then
        self:collectStatus(self.page.data)
        self.page:refresh(true)
    end
    self:scheduleTick()
end

-- A cover not saved yet (a book last read before this plugin) is read once from the file.
function Home:fetchCoverLater()
    local d = self.page and self.page.data
    local tried, file = G_reader_settings:readSetting("home_page_no_cover") or {}, nil
    for _, item in ipairs({ d and d.now or false, d and d.also or false, d and d.highlight or false }) do
        if item and item.kind == "book" and not item.cover and not tried[item.file] then file = file or item.file end
    end
    if not file then return end
    UIManager:scheduleIn(1.5, function()
        if self.closed or not self:isOnTop() then return end
        tried[file] = true  -- saved first: a file that crashes the reader must not do it at every start
        G_reader_settings:saveSetting("home_page_no_cover", tried)
        G_reader_settings:flush()
        local ok, bb = pcall(function() return self.ui.bookinfo:getCoverImage(nil, file) end)
        if ok and bb then
            local saved = saveCover(bb, file)
            bb:free()
            if saved then
                tried[file] = nil
                G_reader_settings:saveSetting("home_page_no_cover", tried)
                self:refreshAll()
            end
        end
        self:fetchCoverLater()
    end)
end

-- While a book is open its cover is at hand, so keep a small copy for the home page.
function Home:onReaderReady()
    local file = self.ui.document and self.ui.document.file
    if not file or not isBook(file) or lfs.attributes(coverPath(file), "mode") == "file" then return end
    UIManager:scheduleIn(3, function()
        if self.closed or not self.ui.document then return end
        local ok, bb = pcall(function() return self.ui.bookinfo:getCoverImage(self.ui.document) end)
        if ok and bb then
            saveCover(bb, file)
            bb:free()
        end
    end)
end

-- The library ----------------------------------------------------------------

-- Every book with its shelf: read lately first, then the others by title
function Home:libraryBooks()
    local last_read, shelves = {}, self:shelves()
    for i, item in ipairs(require("readhistory").hist) do last_read[item.file] = last_read[item.file] or i end
    local books, by_entry = {}, {}
    for _, found in ipairs(findBooks(BOOKS, 0)) do
        local file = found.file
        local link = shelves and shelves:links()[file]
        local name = cleanTitle(file:match("([^/]+)%.%w+$") or file)
        local book = { file = file, title = link and link.title or name, read = last_read[file] or math.huge }
        book.sort = book.title:lower():gsub("^the%s+", "")
        -- Two files of one book share its shelf and progress in Readwise: show the one being read
        local twin = link and link.book_id and by_entry[link.book_id]
        if twin then
            if book.read < twin.read then
                for key, value in pairs(book) do twin[key] = value end
            end
        else
            table.insert(books, book)
            if link and link.book_id then by_entry[link.book_id] = book end
        end
    end
    for _, book in ipairs(books) do
        local known = shelves and shelves:get(book.file)
        book.shelf = known and known.shelf or "unsorted"
        book.shelf_name = shelves and shelves.names[book.shelf] or nil
        book.finished = known and known.finished
        if book.finished then
            local year, month = book.finished:match("^(%d+)-(%d+)")
            book.note = year and os.date("%b %Y", os.time{ year = tonumber(year), month = tonumber(month), day = 15 })
        end
        book.percent = BookList.getBookInfo(book.file).percent_finished or known and known.progress
        local cover = coverPath(book.file)
        book.cover = lfs.attributes(cover, "mode") == "file" and cover or nil
    end
    table.sort(books, function(x, y)
        if x.read ~= y.read then return x.read < y.read end
        if x.sort ~= y.sort then return x.sort < y.sort end
        return x.file < y.file
    end)
    return books
end

function Home:showLibrary()
    local books = self:libraryBooks()
    if #books == 0 then
        UIManager:show(InfoMessage:new{ text = _("No books that KOReader can open were found.") })
        return
    end
    self.page:openLibrary(books)
    self:fetchCovers(books)
    -- What is on file shows at once; Readwise is asked after that
    UIManager:scheduleIn(0.5, function()
        if self.closed or not self:isOnTop() or not self.ui.readwisesync then return end
        local _, changed = self.ui.readwisesync:refreshShelves()
        if not changed then return end
        local page = self.page
        local had = #page:shelfBooks("currently_reading")
        self:refreshAll()
        -- The very first time there were no shelves to open on
        if page.view == "library" and page.tab == "all" and had == 0 and #page:shelfBooks("currently_reading") > 0 then
            page:setTab("currently_reading")
        end
    end)
end

-- Reads missing covers from the books in a separate process, so the page stays quick
function Home:fetchCovers(books)
    if self.cover_job then return end
    Home.cover_tried = Home.cover_tried or {}
    local files = {}
    for _, book in ipairs(books) do
        if not book.cover and not Home.cover_tried[book.file] then
            table.insert(files, book.file)
            Home.cover_tried[book.file] = true
        end
    end
    if #files == 0 then return end
    local ffiutil = require("ffi/util")
    self.cover_job = ffiutil.runInSubProcess(function()
        for _, file in ipairs(files) do
            local ok, bb = pcall(function() return self.ui.bookinfo:getCoverImage(nil, file) end)
            if ok and bb then
                saveCover(bb, file)
                bb:free()
            end
        end
    end)
    if not self.cover_job then return end
    local job, waited = self.cover_job, 0
    local function look()
        waited = waited + 3
        local done = ffiutil.isSubProcessDone(job)
        if not done and waited < 120 then
            UIManager:scheduleIn(3, look) -- also after the page closed, so the process is cleared away
        else
            if not done then
                ffiutil.terminateSubProcess(job)
                UIManager:scheduleIn(5, function() ffiutil.isSubProcessDone(job) end)
            end
            self.cover_job = nil
        end
        if (done or waited % 9 == 0) and not self.closed and self:isOnTop() and self.page.view == "library" then
            self:refreshAll()
        end
    end
    UIManager:scheduleIn(3, look)
end

function Home:chooseShelf(book)
    local sync = self.ui.readwisesync
    if not sync then return end
    local shelves, dialog = sync:shelves(), nil
    local buttons = {}
    for _, shelf in ipairs(shelves.list) do
        local here = book.shelf == shelf[1]
        table.insert(buttons, { {
            text = here and shelf[2] .. "  ✓" or shelf[2],
            enabled = not here,
            callback = function()
                UIManager:close(dialog)
                sync:moveToShelf(book.file, shelf[1])
            end,
        } })
    end
    table.insert(buttons, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = book.title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

-- Articles from Readwise Reader ------------------------------------------------

local function dayOf(saved, sync)
    if not saved then return end
    local day = sync:core().localTime(saved):sub(1, 10)
    if day == os.date("%Y-%m-%d") then return "Today" end
    if day == os.date("%Y-%m-%d", os.time() - 24 * 3600) then return "Yesterday" end
    local y, m, d = day:match("^(%d+)-(%d+)-(%d+)$")
    return y and os.date("%A", os.time{ year = y, month = m, day = d, hour = 12 })
end

function Home:articlesData()
    local sync = self.ui.readwisesync
    local articles, tabs = sync:articles(), {}
    for _, tab in ipairs({ { "new", "Inbox" }, { "continue", "Continue" }, { "shortlist", "Shortlist" }, { "later", "Later" }, { "feed", "Feed" } }) do
        local items = articles:tab(tab[1])
        if tab[1] == "feed" then for _, a in ipairs(items) do a.day = dayOf(a.saved, sync) end end
        if tab[1] ~= "new" or #items > 0 then table.insert(tabs, { tab[1], tab[2], items }) end -- many don't use the inbox
    end
    return { tabs = tabs, busy = sync:articlesBusy(), known = articles.store:readSetting("refreshed") ~= nil }
end

function Home:showArticles()
    local sync = self.ui.readwisesync
    self.page:openArticles(self:articlesData(), Home.article_tab)
    -- What is on file shows at once; Readwise is asked after that
    UIManager:scheduleIn(0.3, function()
        if not self.closed and sync:refreshArticles() then self:onArticlesChanged() end
    end)
end

function Home:getArticles()
    local sync = self.ui.readwisesync
    if not sync:hasToken(function() self:onArticlesChanged() end) then return end
    NetworkMgr:runWhenOnline(function()
        sync:refreshArticles(true)
        self:onArticlesChanged()
    end)
end

function Home:holdArticle(a)
    local sync, dialog = self.ui.readwisesync, nil
    local buttons = {}
    local function add(text, action)
        table.insert(buttons, { { text = text, callback = function()
            UIManager:close(dialog)
            if action then action() end
        end } })
    end
    if a.location ~= "later" then
        add(a.location == "feed" and _("Save for later") or _("Move to Later"), function() sync:moveArticle(a.id, "later") end)
    end
    add(_("Archive"), function() sync:moveArticle(a.id, "archive") end)
    if a.location == "feed" and not a.seen then add(_("Mark as seen"), function() sync:markArticleSeen(a.id) end) end
    add(_("Cancel"))
    dialog = ButtonDialog:new{ title = a.title, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

local function looks(d)
    local parts = { d.connect or "", d.now and d.now.title .. d.now.left or "", d.also and d.also.title .. d.also.left or "" }
    for _, row in ipairs(d.next) do table.insert(parts, row.title) end
    return table.concat(parts, "|")
end

-- Sent by the sync plugin when the list looks different or a check ended
function Home:onArticlesChanged()
    local page = self.page
    if not page then return end
    local before = looks(page.data)
    page:setData(self:collect())
    if page.view == "articles" then
        page:setArticles(self:articlesData())
    elseif page.view ~= "settings" and (page.view ~= "home" or looks(page.data) == before) then
        return -- no need for the screen to flicker
    end
    if self:isOnTop() then page:refresh() end
end

-- Highlights and search ---------------------------------------------------------

-- Opens the book at the highlight. Just looking must not lose the place: unless the reader goes on from there,
-- the book is left where it was. (Readwise keeps its own idea of the place, which a glimpse doesn't change.)
function Home:openHighlight(h)
    local function show(reader)
        local settings, event = reader.doc_settings, reader.rolling and "GotoXPointer" or "GotoPage"
        local back = settings:readSetting(reader.rolling and "last_xpointer" or "last_page")
        reader.link:addCurrentLocationToStack()
        reader.bookmark:gotoBookmark(h.page, h.pos)
        if not back then return end
        local at, close = reader:getCurrentPage(), reader.onClose
        reader.onClose = function(this, ...)
            this.onClose = nil
            if this.document and math.abs(this:getCurrentPage() - at) <= 2 then
                this:handleEvent(require("ui/event"):new(event, back))
            end
            return close(this, ...)
        end
    end
    if h.kind == "article" then
        self.ui.readwisesync:openArticle(h.id, nil, show)
    else
        self.ui:openFile(h.file, nil, nil, nil, show)
    end
end

function Home:anotherHighlight()
    local sync = self.ui.readwisesync
    self:collectHighlight(self.page.data, sync and sync.articles and sync:articles(), true)
    self.page:refresh()
end

function Home:showHighlights()
    local files = {}
    for _, found in ipairs(findBooks(BOOKS, 0)) do files[found.file] = true end
    local sync = self.ui.readwisesync
    local articles = sync and sync.articles and sync:articles()
    for id in pairs(articles and articles:list() or {}) do
        if articles:has(id) then files[articles:file(id)] = true end
    end
    require("ui/widget/bookmarkbrowser"):show(files, self.ui)
end

-- Books and articles whose title or author has all the words
function Home:find(words)
    local found, wanted = {}, {}
    for word in util.stringLower(words):gmatch("%S+") do table.insert(wanted, word) end
    local function matches(...)
        local text = util.stringLower(table.concat({ ... }, " "))
        for _, word in ipairs(wanted) do if not text:find(word, 1, true) then return false end end
        return #wanted > 0
    end
    for _, book in ipairs(self:libraryBooks()) do
        local ok, props = pcall(function() return self.ui.bookinfo:getDocProps(book.file, nil, true) end)
        if matches(book.title, ok and props and props.authors or "", book.file:match("[^/]+$")) then
            table.insert(found, { text = book.title, mandatory = "Book", action = "open", arg = book })
        end
    end
    local sync = self.ui.readwisesync
    local articles = sync and sync.articles and sync:articles()
    for _, tab in ipairs(articles and { "new", "shortlist", "later", "feed" } or {}) do
        for _, a in ipairs(articles:tab(tab)) do
            if matches(a.title, a.author or "", a.site or "") then
                table.insert(found, { text = a.title, mandatory = a.minutes and a.minutes .. " min" or "Article", action = "article", arg = a })
            end
        end
    end
    return found
end

function Home:search()
    local dialog
    dialog = InputDialog:new{
        title = _("Search books and articles"), input_hint = _("Title or author"),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local words = dialog:getInputText()
                if not words:match("%S") then return end
                UIManager:close(dialog)
                local found, menu = self:find(words), nil
                if #found == 0 then
                    UIManager:show(InfoMessage:new{ text = _("Nothing found on this Kindle.") })
                    return
                end
                menu = Menu:new{
                    title = #found == 1 and "1 result" or #found .. " results", item_table = found, is_borderless = true, is_popout = false,
                    title_bar_fm_style = true, covers_fullscreen = true,
                    onMenuSelect = function(_, item)
                        UIManager:close(menu)
                        self:act(item.action, item.arg)
                    end,
                }
                menu.close_callback = function() UIManager:close(menu) end
                UIManager:show(menu)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Buttons --------------------------------------------------------------------

function Home:act(name, arg)
    if name == self.page.view then return end -- the tab that is open
    if name == "resume" then
        if arg.kind == "article" then self.ui.readwisesync:openArticle(arg.id) else self.ui:openFile(arg.file) end
    elseif name == "library" then
        self:showLibrary()
    elseif name == "open" then
        self.ui:openFile(arg.file)
    elseif name == "shelf" then
        self:chooseShelf(arg)
    elseif name == "tab" then
        if self.page.view == "articles" then Home.article_tab = arg end
        self.page:setTab(arg)
    elseif name == "articles" then
        self:showArticles()
    elseif name == "getarticles" then
        self:getArticles()
    elseif name == "article" then
        self.ui.readwisesync:openArticle(arg.id, self.page.view == "articles" and self.page.tab or nil)
    elseif name == "holdarticle" then
        self:holdArticle(arg)
    elseif name == "turn" then
        self.page:turn(arg)
    elseif name == "dashboard" then
        if self.ui.trmnl then
            self.ui.trmnl:startAutoRefresh()
        else
            UIManager:show(InfoMessage:new{ text = _("The dashboard plugin is not installed.") })
        end
    elseif name == "home" or name == "settings" or name == "highlight" then
        self.page:setView(name)
    elseif name == "openhighlight" then
        self:openHighlight(arg)
    elseif name == "another" then
        self:anotherHighlight()
    elseif name == "highlights" then
        self:showHighlights()
    elseif name == "search" then
        self:search()
    elseif name == "token" then
        self.ui.readwisesync:enterToken()
    elseif name == "getbooks" then
        if self.ui.readwisesync then
            self.ui.readwisesync:getNewBooks(function() self:refreshAll() end)
        else
            UIManager:show(InfoMessage:new{ text = _("The Readwise book sync plugin is not installed.") })
        end
    elseif name == "sync" then
        if self.ui.readwisesync then
            self.ui.readwisesync:syncClosedBooks()
        elseif self.ui.exporter and self.ui.exporter:isReady() then
            self.ui.exporter:onExportAllNotes()
        else
            UIManager:show(InfoMessage:new{ text = _("Set up Readwise first: tools menu > Export highlights > Choose formats and services.") })
        end
    elseif name == "menu" then
        self.ui.menu:onShowMenu()
    elseif name == "exit" then
        UIManager:show(ConfirmBox:new{
            text = _("Leave KOReader and go back to the Kindle's own screen?"),
            ok_text = _("Exit"),
            ok_callback = function() self.ui.menu:exitOrRestart() end,
        })
    end
end

-- Events ---------------------------------------------------------------------

function Home:onShowHomePage()
    if self.ui.document then
        self.ui:handleEvent(require("ui/event"):new("Home"))  -- close the book; the page opens with the library
    else
        self:show()
    end
    return true
end

function Home:onRefreshHomePage()
    self:refreshAll()
end

function Home:onSuspend()
    UIManager:unschedule(self.tick)
end

function Home:onResume()
    if self.page then UIManager:scheduleIn(1, function() self:refreshAll() end) end
end

function Home:onCloseWidget()
    self.closed = true
    self:hide()
end

return Home
