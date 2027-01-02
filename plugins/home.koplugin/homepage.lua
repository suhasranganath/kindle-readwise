--[[ The full-screen page. All positions are in the 1236x1648 mockup's pixels and scaled to the real screen. ]]
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderImage = require("ui/renderimage")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local Screen = Device.screen

local W, H, M = 1236, 1648, 84
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local GREY = Blitbuffer.Color8(60)

local HomePage = InputContainer:extend{
    name = "home_page",
    covers_fullscreen = true,
    plugin_path = nil,
    data = nil,        -- filled by the plugin's collect()
    on_action = nil,   -- function(name, what was tapped)
    view = "home",     -- or "library", "articles", "highlight", "settings"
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

-- Draw one line of text, return its width in mockup pixels. align: "l", "r" (x is then the right edge) or "c" (the middle)
function HomePage:text(bb, x, y, str, size, weight, color, align, max_w)
    local t = TextWidget:new{ text = str, face = self:face(weight or "Regular", size), fgcolor = color or BLACK,
        padding = 0, max_width = max_w and self:px(max_w) or nil }
    local w = t:getSize().w
    local px = self.ox + self:px(x)
    if align == "r" then px = px - w elseif align == "c" then px = px - math.floor(w / 2) end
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

function HomePage:paintStatus(bb)
    local d, right = self.data, W - M
    local tw = self:text(bb, M, 50, d.time, 42, "SemiBold")
    self:text(bb, M + tw + 26, 56, d.date, 36, "Regular", GREY)
    self:box(bb, right - 62, 64, 56, 30, 3, 5)
    self:fill(bb, right - 6, 73, 6, 12, BLACK)
    self:fill(bb, right - 56, 70, 44 * d.battery / 100, 18, BLACK)
    local bw = self:text(bb, right - 76, 56, d.battery_text, 36, "Medium", BLACK, "r")
    self:text(bb, right - 76 - bw - 44, 56, d.wifi and "Wi-Fi on" or "Wi-Fi off", 36, "Regular", GREY, "r")
end

function HomePage:setView(view)
    if self.view ~= view then self:forgetBookCovers() end
    self.view = view
    self:refresh()
end

function HomePage:setData(data) self.data = data end

function HomePage:paintTo(bb)
    self.zones = {}
    bb:paintRect(0, 0, self.dimen.w, self.dimen.h, WHITE)
    self:paintStatus(bb)
    if self.view == "highlight" and not self.data.highlight then self.view = "home" end
    if self.view == "settings" then return self:paintSettings(bb) end
    if self.view == "library" then return self:paintLibrary(bb) end
    if self.view == "articles" then return self:paintArticles(bb) end
    if self.view == "highlight" then return self:paintHighlight(bb) end
    self:paintFront(bb)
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
    if name == "open" then self.on_action("shelf", arg)
    elseif name == "article" then self.on_action("holdarticle", arg) end
    return true
end

function HomePage:onSwipeHome(_, ges)
    if ges.direction == "south" and ges.pos.y < self.dimen.h / 4 then self.on_action("menu")
    elseif self.view ~= "library" and self.view ~= "articles" then return true
    elseif ges.direction == "west" then self:turn(1)
    elseif ges.direction == "east" then self:turn(-1) end
    return true
end

function HomePage:refresh(only_top)
    local region = only_top and self:rect(0, 0, W, 124) or self.dimen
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
