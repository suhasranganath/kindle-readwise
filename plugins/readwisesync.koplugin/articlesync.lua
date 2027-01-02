--[[ The plugin's side of Reader articles: opening, finishing, moving, and keeping the Kindle's copies up to date.
Adds its methods to the plugin. Nothing here waits for Readwise, except a tap on an article that isn't here yet. ]]
local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local json = require("json")
local logger = require("logger")
local util = require("util")
local T = ffiutil.template
local _ = require("gettext")

local PAUSE = 60 -- seconds before the list is asked for again, unless something changed here

local function online() return NetworkMgr:isConnected() and NetworkMgr:isOnline() end

return function(Sync)

function Sync:articles()
    if not Sync.articles_object then
        local dir = (ffiutil.realpath(DataStorage:getDataDir()) or DataStorage:getDataDir()) .. "/readwise_articles"
        local articles = dofile(self.path .. "/articles.lua"):new(
            LuaSettings:open(DataStorage:getSettingsDir() .. "/readwise_articles.lua"), self:core(), dir)
        articles.builder = dofile(self.path .. "/articlefile.lua")
        Sync.articles_object = articles
    end
    return Sync.articles_object
end

local function tell() UIManager:broadcastEvent(Event:new("ArticlesChanged")) end

-- Runs work() in a separate process. look() is called every second, and with true at the end.
local function job(work, look, limit)
    local pid = ffiutil.runInSubProcess(work)
    if not pid then return false end
    local waited = 0
    local function check()
        waited = waited + 1
        local done = ffiutil.isSubProcessDone(pid)
        if not done and waited < limit then
            look(false)
            UIManager:scheduleIn(1, check)
            return
        end
        if not done then
            ffiutil.terminateSubProcess(pid)
            UIManager:scheduleIn(5, function() ffiutil.isSubProcessDone(pid) end)
        end
        look(true)
    end
    UIManager:scheduleIn(1, check)
    return true
end

-- Keeping up to date --------------------------------------------------------------

function Sync:articlesBusy() return Sync.article_job == true end

-- Sends the moves, gets the lists, then the new articles. Returns false if it can't start.
function Sync:refreshArticles(now_please)
    local articles = self:articles()
    if Sync.article_job then
        Sync.article_again = Sync.article_again or now_please
        return true
    end
    if not online() or not self:core().token() then return false end
    local last = articles.store:readSetting("refreshed") or 0
    if not now_please and not articles:waiting() and math.abs(os.time() - last) < PAUSE then return false end
    util.makePath(articles.dir)
    local note, complete = articles.dir .. "/found.json", false
    os.remove(note)
    local function take()
        local f = io.open(note, "r")
        if not f then return end
        local ok, result = pcall(json.decode, f:read("*a"))
        f:close()
        os.remove(note)
        if ok and type(result) == "table" then
            complete = articles:apply(result)
            if not complete then logger.warn("Readwise articles: the list did not arrive") end
        end
    end
    Sync.article_job = job(function()
        local now = os.time()
        local result = articles:fetch(now)
        local f = io.open(note .. ".new", "w")
        f:write(json.encode(result))
        f:close()
        os.rename(note .. ".new", note)
        if result.list then
            articles:apply(result, now) -- only in this process, to know what is wanted
            local count, all = articles:download(now)
            logger.info("Readwise articles: downloaded", count, "complete", all)
        end
    end, function(done)
        local before = articles:signature()
        take()
        if done then
            Sync.article_job = nil
            if complete then self:tidyArticles() end
            if Sync.article_again then
                Sync.article_again = nil
                UIManager:scheduleIn(1, function() self:refreshArticles(true) end)
            end
        end
        if done or articles:signature() ~= before then tell() end
    end, 600) or nil
    return Sync.article_job ~= nil
end

-- Sends what was left from reading without Wi-Fi, and removes copies no longer needed
function Sync:tidyArticles()
    local articles = self:articles()
    local states = self:store():readSetting("books", {})
    local tried = 0
    for key, state in pairs(states) do
        local id = key:match("^article:(%w+)$")
        if id and state.clean == false and id ~= Sync.article_open and tried < 3 and articles:has(id) then
            tried = tried + 1
            self:sendArticle(id)
        end
    end
    for _, id in ipairs(articles:leftovers(function(id) return DocSettings:hasSidecarFile(articles:file(id)) end, function(id)
        local state = states["article:" .. id]
        if id == Sync.article_open or state and state.clean == false then return true end
        for _, sent in pairs(state and state.sent or {}) do
            if sent.failed then return true end -- a highlight that is only here
        end
        return false
    end)) do
        local file = articles:file(id)
        if DocSettings:hasSidecarFile(file) then DocSettings:open(file):purge() end
        articles:forget(id)
        os.remove(self:core().textPath(id))
        states["article:" .. id] = nil
        require("readhistory"):removeItemByPath(file)
        logger.info("Readwise articles: removed", id)
    end
    articles.store:flush()
    self:store():flush()
end

-- Highlights and place of an article that isn't open
function Sync:sendArticle(id)
    local file = self:articles():file(id)
    local link = self:articles():link(file)
    if not link then return 0, true end
    return self:send(file, link, self.highlightsOf(DocSettings:open(file):readSetting("annotations")))
end

-- Opening -------------------------------------------------------------------------

function Sync:showArticle(id, after_open)
    local file = self:articles():file(id)
    if self.ui.document then self.ui:switchDocument(file) else self.ui:openFile(file, nil, nil, nil, after_open) end
end

-- `tab` is where it was tapped, for going on with the next one and for coming back
function Sync:openArticle(id, tab, after_open)
    local articles = self:articles()
    Sync.article_tab = tab
    if articles:has(id) then return self:showArticle(id, after_open) end
    if not self:hasToken() then return end
    NetworkMgr:runWhenOnline(function()
        local wanted = true
        local wait = InfoMessage:new{ text = _("Getting the article…"), dismiss_callback = function() wanted = false end }
        UIManager:show(wait)
        util.makePath(articles.dir)
        local started = job(function() articles:getOne(id, { tap = true, seconds = 12 }) end, function(done)
            if not done or not wanted then return end
            wait.dismiss_callback = nil
            UIManager:close(wait)
            if articles:has(id) then
                self:showArticle(id, after_open)
            else
                UIManager:show(InfoMessage:new{ text = _("This article could not be fetched. Readwise may have no text for it, or Wi-Fi is weak.") })
            end
        end, 60)
        if not started then
            wait.dismiss_callback = nil
            UIManager:close(wait)
        end
    end)
end

-- While one is open -----------------------------------------------------------------

function Sync:articleOpened()
    local id = self.linked.id
    Sync.article_open = id
    local state, a = self:state(self.ui.document.file), self:articles():get(id)
    state.clean = false
    if state.server == nil and a and a.progress < 0.005 then state.server = 0 end -- not started elsewhere, so nothing to ask
    self:articles():touch(id)
    -- KOReader's own question at the end is about files and folders
    if self.ui.status then
        self.ui.status.onEndOfBook = function()
            self:articleEnd()
            return true
        end
    end
end

function Sync:articleEnd()
    if self.end_dialog then return end
    local articles, id = self:articles(), self.linked.id
    local a = articles:get(id)
    local tab = Sync.article_tab or a and a.location or "later"
    local wifi = online()
    local next_one = articles:nextAfter(id, tab, function(x) return wifi or articles:has(x.id) end)
    local buttons = {}
    local function add(text, action)
        table.insert(buttons, { { text = text, callback = function()
            UIManager:close(self.end_dialog)
            UIManager:nextTick(action)
        end } })
    end
    local function leave() self.ui:handleEvent(Event:new("Home")) end
    local function archive()
        self.article_done = true
        articles:move(id, "archive")
    end
    if a and a.location ~= "archive" then
        if next_one then
            add(_("Archive and open next"), function()
                archive()
                self:openArticle(next_one.id, tab)
            end)
        end
        add(_("Archive"), function()
            archive()
            leave()
        end)
        add(T(_("Keep in %1"), articles.names[a.location] or a.location), function()
            self.article_done = true
            leave()
        end)
    else
        add(_("Close"), leave)
    end
    self.end_dialog = ButtonDialog:new{
        title = _("Finished") .. "\n" .. self.linked.title, title_align = "center", buttons = buttons,
        tap_close_callback = function() self.end_dialog = nil end,
    }
    local close = self.end_dialog.onCloseWidget
    self.end_dialog.onCloseWidget = function(...)
        self.end_dialog = nil
        if close then return close(...) end
    end
    UIManager:show(self.end_dialog)
end

-- Called while the article is still open. Returns what to do once it is closed.
function Sync:articleClosing(file, link, list, fraction)
    local state, articles = self:state(file), self:articles()
    if self.article_done then
        state.finished, fraction = true, 1
        self:store():flush()
    end
    articles:touch(link.id, nil, fraction)
    Sync.article_open = nil
    Sync.article_return = Sync.article_tab -- the home page opens there
    return function()
        if online() then self:send(file, link, list) end
        self:refreshArticles(true)
    end
end

-- The tab to come back to, once
function Sync:takeArticleReturn()
    local tab = Sync.article_return
    Sync.article_return = nil
    return tab
end

-- From the list ---------------------------------------------------------------------

function Sync:moveArticle(id, location)
    if not self:articles():move(id, location) then return end
    tell()
    UIManager:scheduleIn(0.5, function() self:refreshArticles(true) end)
    local text = location == "archive" and _("Archived") or _("Saved for later")
    if not online() then text = text .. _(". Readwise gets it when Wi-Fi is on") end
    UIManager:show(Notification:new{ text = text })
end

function Sync:markArticleSeen(id)
    self:articles():markSeen(id)
    tell()
    UIManager:scheduleIn(0.5, function() self:refreshArticles(true) end)
end

end
