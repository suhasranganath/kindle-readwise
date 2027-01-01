--[[ The library page of the home screen: book covers, one tab per Readwise shelf. Adds its methods to HomePage.
Books come from the plugin as { file, title, author, shelf, shelf_name, percent, finished, cover }. ]]
local Blitbuffer = require("ffi/blitbuffer")
local RenderImage = require("ui/renderimage")
local TextBoxWidget = require("ui/widget/textboxwidget")

local W, M = 1236, 84
local BLACK, WHITE, GREY = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Blitbuffer.Color8(60)
local COVER = Blitbuffer.Color8(70)
local TOP = 440

local TABS = {
    { "currently_reading", "Reading" },
    { "want_to_read", "Want to read" },
    { "finished", "Finished" },
    { "all", "All" },
}
-- Six big covers on a page, or twelve smaller ones when a shelf holds more
local BIG = { cols = 3, rows = 2, w = 316, h = 400, step = 530, title = 34, note = 32 }
local SMALL = { cols = 4, rows = 3, w = 237, h = 256, step = 352, title = 28, note = 27 }

return function(HomePage)

function HomePage:shelfBooks(tab)
    local list = {}
    for _, book in ipairs(self.library or {}) do
        if tab == "all" or book.shelf == tab then table.insert(list, book) end
    end
    if tab == "finished" then -- latest first, those without a date last
        for i, book in ipairs(list) do book.place = i end
        table.sort(list, function(a, b)
            local x, y = a.finished or "", b.finished or ""
            if x ~= y then return x > y end
            return a.place < b.place
        end)
    end
    return list
end

function HomePage:openLibrary(books)
    self.library = books
    self.view = "library"
    self.tab = #self:shelfBooks("currently_reading") > 0 and "currently_reading" or "all"
    self.leaf = 1
    self:refresh()
end

function HomePage:setTab(tab)
    self.tab, self.leaf = tab, 1
    self:refresh()
end

function HomePage:turn(by)
    local leaf = math.max(1, math.min(self.leaves or 1, self.leaf + by))
    if leaf ~= self.leaf then
        self.leaf = leaf
        self:refresh()
    end
end

function HomePage:bookCover(book, w, h)
    local key = "book:" .. w .. ":" .. book.file
    if self.images[key] == nil and book.cover then
        local img = RenderImage:renderImageFile(book.cover, false)
        if img then
            local s = math.min(self:px(w) / img:getWidth(), self:px(h) / img:getHeight())
            img = RenderImage:scaleBlitBuffer(img, math.floor(img:getWidth() * s), math.floor(img:getHeight() * s), true)
        end
        self.images[key] = img or false
    end
    return self.images[key]
end

function HomePage:forgetBookCovers()
    for key, img in pairs(self.images) do
        if key:sub(1, 5) == "book:" then
            if img then img:free() end
            self.images[key] = nil
        end
    end
end

function HomePage:paintBook(bb, x, y, book, g)
    local img = self:bookCover(book, g.w, g.h)
    local left, width = x, g.w
    if img then -- standing on the line its title hangs from
        local iw, ih = img:getWidth(), img:getHeight()
        local px, py = self.ox + self:px(x), self.oy + self:px(y + g.h) - ih
        bb:blitFrom(img, px, py, 0, 0, iw, ih)
        bb:paintBorder(px, py, iw, ih, math.max(1, self:px(2)), BLACK)
    else
        width = math.floor(g.h * 0.67)
        self:fill(bb, left, y, width, g.h, COVER)
        local t = TextBoxWidget:new{ text = book.title, face = self:face("SemiBold", g.title), width = self:px(width - 40),
            height = self:px(g.h - 60), height_overflow_show_ellipsis = true, fgcolor = WHITE, bgcolor = COVER }
        t:paintTo(bb, self.ox + self:px(left + 20), self.oy + self:px(y + 24))
        t:free()
    end
    self:text(bb, x, y + g.h + 10, book.title:match("^(.-):%s") or book.title, g.title, "SemiBold", BLACK, "l", g.w + 8)
    local note = book.note
    local ny = y + g.h + 10 + g.title * 1.35
    if self.tab == "all" then
        note = book.shelf_name
    elseif self.tab ~= "finished" and book.percent and book.percent > 0 then
        note = string.format("%d%%", math.max(1, math.floor(book.percent * 100 + 0.5)))
        local nw = self:text(bb, x, ny, note, g.note, "Regular", GREY)
        local bx = x + math.max(nw, 60) + 16
        local by, bw = ny + g.note * 0.62, x + g.w - bx
        self:box(bb, bx, by, bw, 14, 2, 7)
        self:fill(bb, bx, by, math.max(14, bw * book.percent), 14, BLACK, 7)
        note = nil
    end
    if note then self:text(bb, x, ny, note, g.note, "Regular", GREY, "l", g.w) end
    self:zone("open", x - 12, y, g.w + 24, g.step - 8, book)
end

function HomePage:paintLibrary(bb)
    local right = W - M
    self:text(bb, M - 4, 150, "Library", 110, "Light")
    self:text(bb, right, 222, "Hold a book to change its shelf", 34, "Regular", GREY, "r")
    -- tabs
    local x = M
    for _, tab in ipairs(TABS) do
        local on = tab[1] == self.tab
        local label = tab[2] .. "  " .. #self:shelfBooks(tab[1])
        local w = self:text(bb, x, 326, label, 38, on and "Bold" or "Regular", on and BLACK or GREY)
        if on then self:fill(bb, x, 386, w, 8, BLACK) end
        self:zone("tab", x - 24, 296, w + 48, 110, tab[1])
        x = x + w + 56
    end
    self:fill(bb, M, 394, W - 2 * M, 3, BLACK)
    -- books
    local books = self:shelfBooks(self.tab)
    local g = #books > BIG.cols * BIG.rows and SMALL or BIG
    local per = g.cols * g.rows
    self.leaves = math.max(1, math.ceil(#books / per))
    self.leaf = math.max(1, math.min(self.leaf or 1, self.leaves))
    local gap = (W - 2 * M - g.cols * g.w) / (g.cols - 1)
    for i = 1, per do
        local book = books[(self.leaf - 1) * per + i]
        if not book then break end
        local col, row = (i - 1) % g.cols, math.floor((i - 1) / g.cols)
        self:paintBook(bb, M + col * (g.w + gap), TOP + row * g.step, book, g)
    end
    if #books == 0 then
        self:text(bb, M, 620, "No books here yet", 52, "SemiBold")
        self:text(bb, M, 700, "Hold a book in another tab to move it to this shelf.", 36, "Regular", GREY)
    end
    -- footer
    self:text(bb, M, 1554, "Back to home", 38, "Medium")
    self:zone("home", 0, 1510, 440, 138)
    if self.leaves > 1 then
        self:text(bb, right, 1554, "Next", 38, "Medium", self.leaf < self.leaves and BLACK or Blitbuffer.Color8(170), "r")
        self:text(bb, right - 350, 1554, "Previous", 38, "Medium", self.leaf > 1 and BLACK or Blitbuffer.Color8(170))
        self:text(bb, right - 165, 1557, self.leaf .. "/" .. self.leaves, 34, "Regular", GREY)
        self:zone("turn", right - 380, 1510, 210, 138, -1)
        self:zone("turn", right - 150, 1510, 234, 138, 1)
    end
end

end
