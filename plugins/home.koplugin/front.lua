--[[ The first page of the home screen, the highlight page, the Settings page, and the tabs at the bottom of every page.
Adds its methods to HomePage. The plugin gives data.now and data.also as { kind = "book" or "article", title, by,
cover, percent, left }, data.next as a list of { title, by, right, action, arg }, and data.highlight. ]]
local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Screen = require("device").screen
local TextBoxWidget = require("ui/widget/textboxwidget")

local W, M = 1236, 84
local BLACK, WHITE, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Blitbuffer.Color8(60)
local LIGHT, PALE, COVER = Blitbuffer.Color8(170), Blitbuffer.Color8(238), Blitbuffer.Color8(70)
local TABS = 1478 -- where the bottom tabs start

return function(HomePage)

function HomePage:serif(size)
    local real = math.max(1, self:px(size)) * 1000 / Screen:scaleBySize(1000)
    return Font:getFace("NotoSerif-Regular.ttf", real) or Font:getFace("cfont", real)
end

-- Several lines of text, cut off with "…" after `lines`. Returns the height in mockup pixels.
function HomePage:lines(bb, x, y, str, face, width, lines, spacing, color, bg)
    local one = TextBoxWidget:new{ text = "A", face = face, width = self:px(width), line_height = spacing }
    local height = one:getLineHeight() * lines
    one:free()
    local t = TextBoxWidget:new{ text = str, face = face, width = self:px(width), line_height = spacing, height = height,
        height_adjust = true, height_overflow_show_ellipsis = true, fgcolor = color or BLACK, bgcolor = bg or WHITE }
    t:paintTo(bb, self.ox + self:px(x), self.oy + self:px(y))
    local h = t:getSize().h / self.k
    t:free()
    return h
end

function HomePage:bar(bb, x, y, w, h, part)
    self:box(bb, x, y, w, h, 2, h / 2)
    if part > 0.01 then self:fill(bb, x, y, math.max(h, w * math.min(1, part)), h, BLACK, h / 2) end
end

function HomePage:button(bb, x, y, w, h, dark)
    if dark then self:fill(bb, x, y, w, h, BLACK, 16) else self:box(bb, x, y, w, h, 4, 16) end
end

-- White text on a black button
function HomePage:textOnBlack(bb, x, y, str, size, weight, align)
    return self:text(bb, x, y, str, size, weight, WHITE, align)
end

function HomePage:paintTabs(bb, on)
    local d = self.data
    local tabs = { { "home", "Home" }, { "library", "Books" } }
    if d.has_articles then table.insert(tabs, { "articles", "Articles" }) end
    if d.dashboard then table.insert(tabs, { "dashboard", "Dashboard" }) end -- only with the optional kindle-trmnl
    table.insert(tabs, { "settings", "Settings" })
    self:fill(bb, 0, TABS, W, 3, BLACK)
    local w = W / #tabs
    for i, tab in ipairs(tabs) do
        local x = w * (i - 1)
        if tab[1] == on then self:fill(bb, x + 34, TABS, w - 68, 10, BLACK) end
        self:icon(bb, tab[1], x + w / 2 - 50, TABS + 22)
        self:text(bb, x + w / 2, TABS + 106, tab[2], 32, tab[1] == on and "SemiBold" or "Regular", BLACK, "c")
        self:zone(tab[1], x, TABS, w, 170)
    end
end

function HomePage:paintPicture(bb, x, y, w, h, item, small)
    local img = item.cover and self:bookCover({ file = item.file, cover = item.cover }, w, h)
    if img then
        local px, py = self.ox + self:px(x), self.oy + self:px(y)
        bb:blitFrom(img, px, py, 0, 0, img:getWidth(), img:getHeight())
        bb:paintBorder(px, py, img:getWidth(), img:getHeight(), math.max(1, self:px(2)), BLACK)
    elseif item.kind == "article" then
        if not small then
            self:fill(bb, x, y, w, h, PALE)
            self:fill(bb, x + 24, y + 34, 60, 6, BLACK)
            self:lines(bb, x + 24, y + 62, item.by or "", self:face("SemiBold", 34), w - 48, 4, 0.15, BLACK, PALE)
        else
            self:icon(bb, "articles", x + w / 2 - 50, y + h / 2 - 40)
        end
        self:box(bb, x, y, w, h, 2, 0)
    else
        self:fill(bb, x, y, w, h, COVER)
        if not small then
            self:lines(bb, x + 22, y + 34, item.title, self:face("SemiBold", 32), w - 44, 6, 0.15, WHITE, COVER)
        end
    end
end

function HomePage:link(bb, y, label)
    local right = W - M
    self:icon(bb, "small_chevron", right - 56, y - 15) -- first, as its white edge would cut off the words
    self:text(bb, right - 32, y, label, 36, "Regular", GREY, "r")
end

function HomePage:paintNow(bb, y, item)
    local cw, ch, right = 264, 396, W - M
    self:text(bb, M, y, "Continue reading", 38, "SemiBold")
    if self.data.today then
        local str = "Read today: " .. self.data.today
        local tw = self:text(bb, right, y, str, 38, "SemiBold", BLACK, "r")
        self:icon(bb, "clock", right - tw - 85, y - 15)
        self:text(bb, right, y, str, 38, "SemiBold", BLACK, "r") -- again, over the icon's white edge
    end
    y = y + 62
    if not item then
        self:text(bb, M, y + 110, "Pick a book in your library", 52, "SemiBold")
        self:text(bb, M, y + 190, "It will show up here next time.", 38, "Regular", GREY)
        self:zone("library", 0, y - 62, W, ch + 62)
        return y + ch
    end
    self:paintPicture(bb, M, y, cw, ch, item)
    local x = M + cw + 44
    local w = right - x
    local th = self:lines(bb, x, y - 8, item.title, self:face("Bold", 56), w, 2, 0.1)
    if item.by then self:text(bb, x, y + th, item.by, 38, "Regular", GREY, "l", w) end
    self:bar(bb, x, y + ch - 178, w, 16, item.percent)
    self:button(bb, x, y + ch - 114, w, 114, true)
    self:textOnBlack(bb, x + 36, y + ch - 87, item.percent > 0 and "Resume" or "Start", 44, "SemiBold")
    self:textOnBlack(bb, right - 36, y + ch - 83, item.left, 40, "Regular", "r")
    self:zone("resume", 0, y - 62, W, ch + 74, item)
    return y + ch
end

function HomePage:paintAlso(bb, y, item)
    local right = W - M
    self:fill(bb, M, y, W - 2 * M, 2, LIGHT)
    self:paintPicture(bb, M, y + 24, 76, 112, item, true)
    local lw = self:text(bb, right, y + 28, item.left, 40, "Medium", BLACK, "r")
    self:text(bb, M + 106, y + 24, item.title, 42, "SemiBold", BLACK, "l", W - 2 * M - 106 - lw - 30)
    if item.by then self:text(bb, M + 106, y + 88, item.by, 34, "Regular", GREY, "l", 600) end
    self:bar(bb, right - 200, y + 104, 200, 12, item.percent)
    self:fill(bb, M, y + 158, W - 2 * M, 2, LIGHT)
    self:zone("resume", 0, y, W, 158, item)
    return y + 158
end

function HomePage:paintNext(bb, y, rows, count)
    local d, right = self.data, W - M
    self:text(bb, M, y, d.next_title, 38, "SemiBold")
    self:link(bb, y + 1, d.next_link)
    self:zone(d.next_all, W / 2, y - 30, W / 2, 86)
    y = y + 60
    for i = 1, math.min(count, #rows) do
        local row = rows[i]
        self:fill(bb, M, y, W - 2 * M, 2, LIGHT)
        local rw = row.right and self:text(bb, right, y + 18, row.right, 44, "Medium", BLACK, "r") or 0
        self:text(bb, M, y + 18, row.title, 44, "SemiBold", BLACK, "l", W - 2 * M - rw - 40)
        if row.by then self:text(bb, M, y + 76, row.by, 34, "Regular", GREY, "l", 800) end
        self:zone(row.action, 0, y, W, 132, row.arg)
        y = y + 132
    end
    self:fill(bb, M, y, W - 2 * M, 2, LIGHT)
    return y
end

-- Until there is a token that works. With nothing read yet it says how, step by step.
function HomePage:paintConnect(bb, y, state, steps)
    local w, rejected = W - 2 * M, state == "rejected"
    local h = steps and 620 or 318
    self:box(bb, M, y, w, h, 4, 16)
    local x, right = M + 40, W - M - 40
    self:text(bb, x, y + 30, rejected and "Readwise needs a new token" or "Connect Readwise", 54, "Bold")
    self:text(bb, x, y + 104, rejected and "The saved one isn't accepted, so nothing syncs." or "For your books, articles and highlights.", 38, "Regular", GREY, "l", w - 80)
    if steps then
        for i, step in ipairs({ "On your phone or computer, open", "Type the token shown there on this Kindle", "Your books and articles show up here" }) do
            local sy = y + 186 + (i - 1) * 88 + (i > 1 and 34 or 0)
            self:fill(bb, x, sy, 52, 52, BLACK, 26)
            self:textOnBlack(bb, x + 26, sy + 3, tostring(i), 34, "SemiBold", "c")
            self:text(bb, x + 80, sy + 1, step, 38, "Regular", BLACK, "l", right - x - 80)
            if i == 1 then self:text(bb, x + 80, sy + 50, "readwise.io/access_token", 40, "SemiBold") end
        end
    end
    self:button(bb, x, y + h - 134, right - x, 104, true)
    self:textOnBlack(bb, W / 2, y + h - 112, rejected and "Change token" or "Add your token", 44, "SemiBold", "c")
    self:zone("token", 0, y, W, h)
    return y + h
end

function HomePage:paintFront(bb)
    local d, y = self.data, 136
    self:zone("menu", 0, 0, W, 124)
    if d.connect then y = self:paintConnect(bb, y + 8, d.connect, not d.now) + 44 end
    if d.now or not d.connect then y = self:paintNow(bb, y, d.now) + 28 end
    if d.also then y = self:paintAlso(bb, y, d.also) end
    local h, room = d.highlight, math.floor((TABS - 16 - y - 90) / 132) -- rows that fit
    local count = h and (d.also and 2 or 3) or d.also and 3 or 4
    if #d.next > 0 and room > 0 then y = self:paintNext(bb, y + 30, d.next, math.min(count, room)) end
    if h and y < TABS - 190 then
        y = y + 28
        local tw = self:text(bb, M, y, "Worth remembering", 38, "SemiBold")
        self:text(bb, W - M, y + 2, h.title, 34, "Regular", GREY, "r", W - 2 * M - tw - 50)
        local room = math.floor((TABS - 12 - y - 54) / 54)
        self:lines(bb, M, y + 54, h.quote, self:serif(38), W - 2 * M, math.max(1, math.min(room, 5)), 0.3)
        self:zone("highlight", 0, y - 14, W, TABS - y + 14)
    end
    self:paintTabs(bb, "home")
end

function HomePage:paintHighlight(bb)
    local h, right = self.data.highlight, W - M
    self:text(bb, M, 150, "Worth remembering", 38, "SemiBold")
    self:text(bb, right, 150, "Close", 38, "Medium", BLACK, "r")
    self:zone("home", W / 2, 110, W / 2, 130)
    local size = #h.text <= 150 and 66 or #h.text <= 320 and 54 or #h.text <= 620 and 44 or 36
    local y = 262 + self:lines(bb, M, 262, h.quote, self:serif(size), W - 2 * M, math.floor(760 / size / 1.3), 0.3)
    self:fill(bb, M, y + 34, 120, 3, BLACK)
    self:paintPicture(bb, M, y + 74, 104, 156, h, true)
    self:text(bb, M + 140, y + 92, h.title, 42, "SemiBold", BLACK, "l", W - 2 * M - 140)
    self:text(bb, M + 140, y + 152, (h.by and h.by .. "  ·  " or "") .. (h.pageno and "Page " .. h.pageno or ""), 36, "Regular", GREY, "l", W - 2 * M - 140)
    local w = (W - 2 * M - 32) / 2
    self:button(bb, M, 1310, w, 114, true)
    self:textOnBlack(bb, M + w / 2, 1337, h.kind == "article" and "Open the article" or h.pageno and "Open at page " .. h.pageno or "Open the book", 42, "SemiBold", "c")
    self:button(bb, M + w + 32, 1310, w, 114)
    self:text(bb, M + w * 1.5 + 32, 1337, "Another one", 42, "SemiBold", BLACK, "c")
    self:zone("openhighlight", M, 1290, w, 150, h)
    self:zone("another", M + w + 32, 1290, w, 150)
    self:paintTabs(bb, "home")
end

function HomePage:paintSettings(bb)
    self:zone("menu", 0, 0, W, 124)
    self:text(bb, M - 4, 130, "Settings", 92, "Light")
    local y, token = 284, self.data.token
    local setup = { { "menu", "KOReader menu", "Settings, files, restart" }, { "exit", "Exit to Kindle", "Back to the Kindle's own home" } }
    if token then
        table.insert(setup, 1, { "token", "Readwise access token", token == "missing" and "Not added yet. Tap to add it"
            or token == "rejected" and "Not accepted by Readwise. Tap to change it" or "Saved on this Kindle. Tap to change it" })
    end
    for _, group in ipairs({
        { { "sync", "Sync now", self.data.synced }, { "getbooks", "Get new books", "From your Readwise uploads" },
            { "highlights", "My highlights", self.data.has_articles and "From all books and articles" or "From all books" },
            { "search", "Search", self.data.has_articles and "Books and articles by title or author" or "Books by title or author" } },
        setup,
    }) do
        for _, row in ipairs(group) do
            self:fill(bb, M, y, W - 2 * M, 2, LIGHT)
            self:text(bb, M, y + 20, row[2], 48, "SemiBold")
            self:text(bb, M, y + 84, row[3], 34, "Regular", GREY)
            self:icon(bb, "chevron", W - M - 88, y + 32)
            self:zone(row[1], 0, y, W, 148)
            y = y + 148
        end
        self:fill(bb, M, y, W - 2 * M, 2, LIGHT)
        y = y + 64
    end
    self:paintTabs(bb, "settings")
end

-- Under a list, above the tabs
function HomePage:paintPager(bb)
    if self.leaves <= 1 then return end
    local right, y = W - M, 1398
    local nw = self:text(bb, right, y, "Next", 38, "Medium", self.leaf < self.leaves and BLACK or LIGHT, "r")
    local cw = self:text(bb, right - nw - 32, y + 3, self.leaf .. "/" .. self.leaves, 34, "Regular", GREY, "r")
    local px = right - nw - 32 - cw - 32
    self:text(bb, px, y, "Previous", 38, "Medium", self.leaf > 1 and BLACK or LIGHT, "r")
    self:zone("turn", px - 190, 1374, 210, 102, -1)
    self:zone("turn", right - nw - 60, 1374, nw + 60 + M, 102, 1)
end

end
