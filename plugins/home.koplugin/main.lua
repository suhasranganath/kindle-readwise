--[[ Home page plugin: shows HomePage over KOReader's file browser. Everything runs on the Kindle. ]]
local BookList = require("ui/widget/booklist")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local DocumentRegistry = require("document/documentregistry")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local datetime = require("datetime")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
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

-- The book read last. One put on the Finished shelf makes way for the next, until it is opened again.
function Home:lastBook()
    local shelves, last = self:shelves(), nil
    for _, item in ipairs(require("readhistory").hist) do
        if isBook(item.file) and lfs.attributes(item.file, "mode") == "file" then
            local book = shelves and shelves:get(item.file)
            local done = book and (book.shelf == "finished" or book.shelf == "did_not_finish")
                and item.time and (book.changed or "") > shelves.utc(item.time)
            if not done then return item.file end
            last = last or item.file
        end
    end
    return last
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

function Home:collect()
    local d = self:collectStatus({})
    d.dashboard = self.ui.trmnl ~= nil
    d.library_text = self:libraryText(self:libraryBooks())
    local file = self:lastBook()
    if not file then return d end
    d.file = file
    local ok, props = pcall(function() return self.ui.bookinfo:getDocProps(file, nil, true) end)
    props = ok and props or {}
    local raw = file:match("([^/]+)%.%w+$") or file
    d.title = props.title or raw
    if raw:sub(1, #d.title) == d.title then d.title = cleanTitle(d.title) end
    d.author = props.authors and props.authors:gsub("\n", ", ") or nil
    local info = BookList.getBookInfo(file)
    d.percent = math.max(0, math.min(1, info.percent_finished or 0))
    if info.pages and info.pages > 0 then
        d.page_text = string.format("Page %d of %d", math.max(1, math.floor(d.percent * info.pages + 0.5)), info.pages)
    end
    local cover = coverPath(file)
    d.cover = lfs.attributes(cover, "mode") == "file" and cover or nil
    return d
end

-- Showing and updating -------------------------------------------------------

function Home:show()
    if self.page then
        self:refreshAll()
        return
    end
    local HomePage = dofile(self.path .. "/homepage.lua")
    dofile(self.path .. "/library.lua")(HomePage)
    self.page = HomePage:new{
        plugin_path = self.path,
        data = self:collect(),
        on_action = function(name, arg) self:act(name, arg) end,
    }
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
    if not d or not d.file or d.cover then return end
    local tried = G_reader_settings:readSetting("home_page_no_cover") or {}
    if tried[d.file] then return end
    UIManager:scheduleIn(1.5, function()
        if self.closed or not self:isOnTop() or self.page.data.file ~= d.file then return end
        tried[d.file] = true  -- saved first: a file that crashes the reader must not do it at every start
        G_reader_settings:saveSetting("home_page_no_cover", tried)
        G_reader_settings:flush()
        local ok, bb = pcall(function() return self.ui.bookinfo:getCoverImage(nil, d.file) end)
        if ok and bb then
            local saved = saveCover(bb, d.file)
            bb:free()
            if saved then
                tried[d.file] = nil
                G_reader_settings:saveSetting("home_page_no_cover", tried)
                self:refreshAll()
            end
        end
    end)
end

-- While a book is open its cover is at hand, so keep a small copy for the home page.
function Home:onReaderReady()
    local file = self.ui.document and self.ui.document.file
    if not file or lfs.attributes(coverPath(file), "mode") == "file" then return end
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

function Home:libraryText(books)
    local n = { currently_reading = 0, want_to_read = 0, finished = 0 }
    for _, book in ipairs(books) do
        if n[book.shelf] then n[book.shelf] = n[book.shelf] + 1 end
    end
    if n.currently_reading + n.want_to_read + n.finished == 0 then
        return #books == 1 and "1 book" or #books .. " books"
    end
    return string.format("%d reading, %d to read, %d finished", n.currently_reading, n.want_to_read, n.finished)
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

-- Buttons --------------------------------------------------------------------

function Home:act(name, arg)
    if name == "continue" then
        self.ui:openFile(self.page.data.file)
    elseif name == "library" then
        self:showLibrary()
    elseif name == "open" then
        self.ui:openFile(arg.file)
    elseif name == "shelf" then
        self:chooseShelf(arg)
    elseif name == "tab" then
        self.page:setTab(arg)
    elseif name == "turn" then
        self.page:turn(arg)
    elseif name == "dashboard" then
        if self.ui.trmnl then
            self.ui.trmnl:startAutoRefresh()
        else
            UIManager:show(InfoMessage:new{ text = _("The dashboard plugin is not installed.") })
        end
    elseif name == "readwise" or name == "home" then
        self.page:setView(name)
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
