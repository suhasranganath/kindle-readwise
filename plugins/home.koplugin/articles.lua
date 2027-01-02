--[[ The articles page of the home screen: what is in Readwise Reader, as a list with tabs. Adds its methods to HomePage.
The plugin gives { tabs = { { key, label, items } }, busy, offline, known }, where an item has
id, title, from, minutes, day, progress and seen. ]]
local Blitbuffer = require("ffi/blitbuffer")
local TextBoxWidget = require("ui/widget/textboxwidget")

local W, M = 1236, 84
local BLACK, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.Color8(60)
local LIGHT = Blitbuffer.Color8(170)
local TOP, STEP, ROWS = 346, 172, 6

return function(HomePage)

function HomePage:articleTab()
    for _, tab in ipairs(self.articles.tabs) do
        if tab[1] == self.tab then return tab end
    end
end

function HomePage:openArticles(articles, tab)
    self:forgetBookCovers()
    self.articles, self.view, self.leaf, self.tab = articles, "articles", 1, tab
    if not self:articleTab() then self.tab = nil end
    for _, t in ipairs(articles.tabs) do
        if not self.tab and #t[3] > 0 then self.tab = t[1] end
    end
    self.tab = self.tab or "later"
    self:refresh()
end

function HomePage:setArticles(articles)
    self.articles = articles
    if not self:articleTab() then self.tab, self.leaf = "later", 1 end
end

function HomePage:paintArticle(bb, y, a)
    local x, right = M, W - M
    if self.tab == "feed" and not a.seen then
        self:fill(bb, x, y + 22, 18, 18, BLACK, 9)
        x = x + 34
    end
    local title = TextBoxWidget:new{ text = a.title, face = self:face("SemiBold", 42), width = self:px(right - x), line_height = 0.1,
        height = self:px(106), height_adjust = true, height_overflow_show_ellipsis = true }
    title:paintTo(bb, self.ox + self:px(x), self.oy + self:px(y))
    local ty = y + title:getSize().h / self.k + 2
    title:free()
    local parts = {}
    for _, part in ipairs({ a.from or a.site or false, a.minutes and a.minutes .. " min" or false, self.tab == "feed" and a.day or false }) do
        if part then table.insert(parts, part) end
    end
    self:text(bb, x, ty, table.concat(parts, "  ·  "), 32, "Regular", GREY, "l", 760)
    if a.progress >= 0.02 then
        self:box(bb, right - 200, ty + 16, 200, 14, 2, 7)
        self:fill(bb, right - 200, ty + 16, math.max(14, 200 * math.min(1, a.progress)), 14, BLACK, 7)
    end
    self:zone("article", 0, y - 8, W, STEP, a)
end

function HomePage:paintArticles(bb)
    local right, list = W - M, self.articles
    self:text(bb, M - 4, 130, "Articles", 92, "Light")
    local hint = list.busy and "Checking Readwise…" or self.tab == "feed" and "Last 7 days, newest first" or "Hold an article to move it"
    self:text(bb, right, 186, hint, 34, "Regular", GREY, "r")
    -- tabs
    local x, gap = M, #list.tabs > 4 and 34 or 56
    for _, tab in ipairs(list.tabs) do
        local on = tab[1] == self.tab
        local w = self:text(bb, x, 262, tab[2] .. "  " .. #tab[3], #list.tabs > 4 and 35 or 38, on and "Bold" or "Regular", on and BLACK or GREY)
        if on then self:fill(bb, x, 322, w, 8, BLACK) end
        self:zone("tab", x - gap / 2, 236, w + gap, 104, tab[1])
        x = x + w + gap
    end
    self:fill(bb, M, 330, W - 2 * M, 3, BLACK)
    -- articles
    local tab = self:articleTab()
    local items = tab and tab[3] or {}
    self.leaves = math.max(1, math.ceil(#items / ROWS))
    self.leaf = math.max(1, math.min(self.leaf or 1, self.leaves))
    for i = 1, ROWS do
        local a = items[(self.leaf - 1) * ROWS + i]
        if not a then break end
        local y = TOP + (i - 1) * STEP
        self:paintArticle(bb, y, a)
        self:fill(bb, M, y + STEP - 8, W - 2 * M, 2, LIGHT)
    end
    if #items == 0 then
        local head, text = "Nothing here", "Save an article in Readwise Reader and it shows up here."
        if self.tab == "continue" then text = "Articles you have started show up here."
        elseif self.tab == "shortlist" then text = "Shortlist an article in the Readwise Reader app." end
        if not list.known then
            head = list.busy and "Getting your articles…" or "Get your articles"
            text = list.busy and "The first time takes a few minutes." or "Tap here to fetch them from Readwise Reader."
            if not list.busy then self:zone("getarticles", 0, 560, W, 260) end
        end
        self:text(bb, M, 620, head, 52, "SemiBold")
        self:text(bb, M, 700, text, 36, "Regular", GREY)
    end
    self:paintPager(bb)
    self:paintTabs(bb, "articles")
end

end
