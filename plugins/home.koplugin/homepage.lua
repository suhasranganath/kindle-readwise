--[[ The full-screen page. All positions are in the 1236x1648 mockup's pixels and scaled to the real screen. ]]
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderImage = require("ui/renderimage")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local Screen = Device.screen

local W, H, M = 1236, 1648, 84
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local GREY, COVER = Blitbuffer.Color8(60), Blitbuffer.Color8(70)
local COVER_W, COVER_H = 236, 350

local HomePage = InputContainer:extend{
    name = "home_page",
    covers_fullscreen = true,
    plugin_path = nil,
    data = nil,        -- filled by the plugin's collect()
    on_action = nil,   -- function(name, what was tapped)
    view = "home",     -- or "readwise", "library"
}

function HomePage:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.k = math.min(self.dimen.w / W, self.dimen.h / H)
    self.ox = math.floor((self.dimen.w - W * self.k) / 2)
    self.oy = math.floor((self.dimen.h - H * self.k) / 2)
    self.images = {}
    self.zones = {}
    self.ges_events = {
        TapHome = { GestureRange:new{ ges = "tap", range = self.dimen } },
        HoldHome = { GestureRange:new{ ges = "hold", range = self.dimen } },
        SwipeHome = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
end

function HomePage:px(v) return math.floor(v * self.k + 0.5) end
function HomePage:rect(x, y, w, h)
    return Geom:new{ x = self.ox + self:px(x), y = self.oy + self:px(y), w = self:px(w), h = self:px(h) }
end

function HomePage:face(weight, size)
    local real = math.max(1, self:px(size)) * 1000 / Screen:scaleBySize(1000)  -- undo KOReader's own DPI scaling
    return Font:getFace("../" .. self.plugin_path:gsub("^%./", "") .. "/fonts/PlexSans-" .. weight .. ".ttf", real)
        or Font:getFace("cfont", real)
end

-- Draw one line of text, return its width in mockup pixels. align: "l" or "r" (x is then the right edge)
function HomePage:text(bb, x, y, str, size, weight, color, align, max_w)
    local t = TextWidget:new{ text = str, face = self:face(weight or "Regular", size), fgcolor = color or BLACK,
        padding = 0, max_width = max_w and self:px(max_w) or nil }
    local w = t:getSize().w
    local px = self.ox + self:px(x)
    if align == "r" then px = px - w end
    t:paintTo(bb, px, self.oy + self:px(y))
    t:free()
    return w / self.k
end

function HomePage:box(bb, x, y, w, h, border, radius)
    local r = self:rect(x, y, w, h)
    bb:paintBorder(r.x, r.y, r.w, r.h, math.max(1, self:px(border)), BLACK, self:px(radius), 1)
end

function HomePage:fill(bb, x, y, w, h, color, radius)
    local r = self:rect(x, y, w, h)
    if r.w <= 0 or r.h <= 0 then return end
    if radius then bb:paintRoundedRect(r.x, r.y, r.w, r.h, color, self:px(radius))
    else bb:paintRect(r.x, r.y, r.w, r.h, color) end
end

function HomePage:icon(bb, name, x, y)
    if self.images[name] == nil then
        self.images[name] = RenderImage:renderImageFile(self.plugin_path .. "/icons/" .. name .. ".png", false,
            self:px(100), self:px(80)) or false
    end
    local img = self.images[name]
    if img then bb:blitFrom(img, self.ox + self:px(x), self.oy + self:px(y), 0, 0, img:getWidth(), img:getHeight()) end
end

function HomePage:zone(name, x, y, w, h, arg)
    table.insert(self.zones, { name = name, arg = arg, r = self:rect(x, y, w, h) })
end

function HomePage:setData(data)
    if self.data and self.data.cover ~= data.cover and self.images.cover then
        self.images.cover:free()
    end
    if not self.data or self.data.cover ~= data.cover then self.images.cover = nil end
    self.data = data
end

function HomePage:paintCover(bb, x, y, d)
    if d.cover and self.images.cover == nil then
        self.images.cover = RenderImage:renderImageFile(d.cover, false) or false
        local c = self.images.cover
        if c then
            local s = math.min(self:px(COVER_W) / c:getWidth(), self:px(COVER_H) / c:getHeight())
            self.images.cover = RenderImage:scaleBlitBuffer(c, math.floor(c:getWidth() * s), math.floor(c:getHeight() * s), true)
        end
    end
    local c = self.images.cover
    if c then
        local px = self.ox + self:px(x) + math.floor((self:px(COVER_W) - c:getWidth()) / 2)
        local py = self.oy + self:px(y) + math.floor((self:px(COVER_H) - c:getHeight()) / 2)
        bb:blitFrom(c, px, py, 0, 0, c:getWidth(), c:getHeight())
        bb:paintBorder(px, py, c:getWidth(), c:getHeight(), math.max(1, self:px(2)), BLACK)
        return
    end
    self:fill(bb, x, y, COVER_W, COVER_H, COVER)
    local r = self:rect(x + 16, y + 16, COVER_W - 32, COVER_H - 32)
    bb:paintBorder(r.x, r.y, r.w, r.h, math.max(1, self:px(2)), WHITE)
    local t = TextBoxWidget:new{ text = d.title, face = self:face("SemiBold", 32), width = self:px(COVER_W - 64),
        height = self:px(COVER_H - 90), height_overflow_show_ellipsis = true, fgcolor = WHITE, bgcolor = COVER }
    t:paintTo(bb, self.ox + self:px(x + 32), self.oy + self:px(y + 44))
    t:free()
end

-- Tappable rows: { action, title, description, icon if not named like the action }
function HomePage:rows(bb, y, list)
    for _, row in ipairs(list) do
        self:fill(bb, M, y, W - 2 * M, 3, BLACK)
        self:icon(bb, row[4] or row[1], M + 6, y + 46)
        self:text(bb, M + 140, y + 30, row[2], 52, "SemiBold")
        self:text(bb, M + 140, y + 98, row[3], 36, "Regular", GREY)
        self:icon(bb, "chevron", W - M - 88, y + 44)
        self:zone(row[1], M, y, W - 2 * M, 172)
        y = y + 172
    end
    self:fill(bb, M, y, W - 2 * M, 3, BLACK)
    return y
end

function HomePage:paintStatus(bb)
    local d, right = self.data, W - M
    self:text(bb, M, 56, d.date, 36, "Medium")
    self:box(bb, right - 62, 64, 56, 30, 3, 5)
    self:fill(bb, right - 6, 73, 6, 12, BLACK)
    self:fill(bb, right - 56, 70, 44 * d.battery / 100, 18, BLACK)
    local bw = self:text(bb, right - 76, 56, d.battery_text, 36, "Medium", BLACK, "r")
    self:text(bb, right - 76 - bw - 44, 56, d.wifi and "Wi-Fi on" or "Wi-Fi off", 36, "Medium", BLACK, "r")
end

function HomePage:paintReadwise(bb)
    self:text(bb, M - 4, 190, "Readwise", 110, "Light")
    local y = self:rows(bb, 400, {
        { "getbooks", "Get new books", "Download your uploads to this Kindle" },
        { "sync", "Sync highlights", "Send new ones to Readwise" },
    })
    self:text(bb, M, y + 40, "Highlights made on your phone arrive when you open the book.", 34, "Regular", GREY, "l", W - 2 * M)
    self:text(bb, M, 1554, "Back to home", 38, "Medium")
    self:zone("home", 0, 1510, W / 2, 138)
end

function HomePage:setView(view)
    if self.view == "library" and view ~= "library" then self:forgetBookCovers() end
    self.view = view
    self:refresh()
end

function HomePage:paintTo(bb, x, y)
    local d = self.data
    self.zones = {}
    bb:paintRect(0, 0, self.dimen.w, self.dimen.h, WHITE)
    self:paintStatus(bb)
    if self.view == "readwise" then return self:paintReadwise(bb) end
    if self.view == "library" then return self:paintLibrary(bb) end
    local right = W - M
    self:text(bb, M - 8, 120, d.time, 190, "Light")
    self:zone("menu", 0, 0, W, 130)
    -- continue reading
    self:text(bb, M, 400, d.file and "Continue reading" or "Nothing open yet", 38, "SemiBold")
    self:box(bb, M, 468, W - 2 * M, 430, 5, 20)
    local cx, cy, tx = M + 40, 508, M + 320
    local tw = right - 44 - tx
    if d.file then
        self:paintCover(bb, cx, cy, d)
        local title = TextBoxWidget:new{ text = d.title, face = self:face("Bold", 56), width = self:px(tw), line_height = 0.2,
            height = self:px(148), height_adjust = true, height_overflow_show_ellipsis = true }
        title:paintTo(bb, self.ox + self:px(tx), self.oy + self:px(cy + 4))
        local th = title:getSize().h / self.k
        title:free()
        if d.author then self:text(bb, tx, cy + 4 + th + 8, d.author, 38, "Regular", GREY, "l", tw) end
        local by = cy + 262
        self:box(bb, tx, by, tw, 20, 3, 10)
        if d.percent > 0.015 then self:fill(bb, tx, by, math.max(20, tw * d.percent), 20, BLACK, 10) end
        self:text(bb, tx, by + 36, string.format("%d%%", math.floor(d.percent * 100 + 0.5)), 38, "SemiBold")
        if d.page_text then self:text(bb, right - 44, by + 36, d.page_text, 38, "Regular", GREY, "r") end
        self:zone("continue", M, 400, W - 2 * M, 498)
    else
        self:text(bb, M + 40, 600, "Pick a book in your library", 52, "SemiBold")
        self:text(bb, M + 40, 680, "It will show up here next time.", 38, "Regular", GREY)
        self:zone("library", M, 400, W - 2 * M, 498)
    end
    local rows = {
        { "library", "Library", d.library_text },
        { "readwise", "Readwise", "Get new books, sync highlights", "sync" },
    }
    -- Only with the optional kindle-trmnl dashboard
    if d.dashboard then table.insert(rows, { "dashboard", "Dashboard", "Tasks, calendar, weather and more" }) end
    self:rows(bb, 966, rows)
    -- footer
    self:text(bb, M, 1554, "KOReader menu", 38, "Medium")
    self:text(bb, right, 1554, "Exit to Kindle", 38, "Medium", BLACK, "r")
    self:zone("menu", 0, 1510, W / 2 - 60, 138)
    self:zone("exit", W / 2 + 60, 1510, W / 2 - 60, 138)
end

function HomePage:zoneAt(x, y)
    for _, z in ipairs(self.zones) do
        if x >= z.r.x and x < z.r.x + z.r.w and y >= z.r.y and y < z.r.y + z.r.h then return z.name, z.arg end
    end
end

function HomePage:onTapHome(_, ges)
    local name, arg = self:zoneAt(ges.pos.x, ges.pos.y)
    if name then
        logger.info("Home page:", name)
        self.on_action(name, arg)
    end
    return true
end

function HomePage:onHoldHome(_, ges)
    local name, arg = self:zoneAt(ges.pos.x, ges.pos.y)
    if name == "open" then self.on_action("shelf", arg) end
    return true
end

function HomePage:onSwipeHome(_, ges)
    if ges.direction == "south" and ges.pos.y < self.dimen.h / 4 then self.on_action("menu")
    elseif self.view == "library" and ges.direction == "west" then self:turn(1)
    elseif self.view == "library" and ges.direction == "east" then self:turn(-1) end
    return true
end

function HomePage:refresh(only_top)
    local region = only_top and self:rect(0, 0, W, 360) or self.dimen
    UIManager:setDirty(self, function() return "ui", region end)
end

function HomePage:onShow()
    UIManager:setDirty(self, function() return "full", self.dimen end)
end

function HomePage:onCloseWidget()
    for _, img in pairs(self.images) do
        if img then img:free() end
    end
    self.images = {}
end

return HomePage
