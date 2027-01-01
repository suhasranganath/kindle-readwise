--[[ "Kindle look": makes KOReader's book pages resemble Amazon's reading app.
Turning it on remembers the previous defaults (and each opened book's own values); turning it off puts them back. ]]
local CssTweaks = require("ui/data/css_tweaks")
local util = require("util")

local Look = {
    values = {
        cre_font = "Bookerly",
        copt_font_size = 20,
        copt_line_spacing = 105,
        copt_word_spacing = { 100, 90 },
        copt_h_page_margins = { 35, 35 },
        copt_t_page_margin = 30,
        copt_b_page_margin = 20,
    },
    TWEAK = "font_family_all_inherit",  -- use the reader's font even if the book asks for another
}
local BACKUP, DONE, PREV = "home_look_backup", "home_look_started", "home_look_previous"
local BOOK_KEYS = { "font_face", "copt_font_size", "copt_line_spacing", "copt_word_spacing", "copt_h_page_margins", "copt_t_page_margin", "copt_b_page_margin" }

local function copy(v) return type(v) == "table" and util.tableDeepCopy(v) or v end

function Look:isOn() return G_reader_settings:has(BACKUP) end

function Look:turnOn()
    if self:isOn() then return end
    local backup = { values = {}, version = 2 }
    for key, value in pairs(self.values) do
        backup.values[key] = copy(G_reader_settings:readSetting(key))
        G_reader_settings:saveSetting(key, copy(value))
    end
    local tweaks = G_reader_settings:readSetting("style_tweaks") or copy(CssTweaks.DEFAULT_GLOBAL_STYLE_TWEAKS) or {}
    backup.tweak = tweaks[self.TWEAK] or false
    tweaks[self.TWEAK] = true
    G_reader_settings:saveSetting("style_tweaks", tweaks)
    G_reader_settings:saveSetting(BACKUP, backup)
    G_reader_settings:makeTrue(DONE)
    G_reader_settings:flush()
end

function Look:turnOff()
    local backup = G_reader_settings:readSetting(BACKUP)
    if not backup then return end
    for key in pairs(self.values) do
        if backup.values[key] == nil then
            G_reader_settings:delSetting(key)
        else
            G_reader_settings:saveSetting(key, copy(backup.values[key]))
        end
    end
    local tweaks = G_reader_settings:readSetting("style_tweaks")
    if tweaks then tweaks[self.TWEAK] = backup.tweak or nil end
    G_reader_settings:delSetting(BACKUP)
    G_reader_settings:flush()
end

-- On by itself the first time only, so turning it off sticks
function Look:firstRun()
    if not G_reader_settings:isTrue(DONE) then self:turnOn() end
    -- Version 1 of the look used text size 22
    local backup = G_reader_settings:readSetting(BACKUP)
    if backup and not backup.version then
        if G_reader_settings:readSetting("copt_font_size") == 22 then
            G_reader_settings:saveSetting("copt_font_size", self.values.copt_font_size)
        end
        backup.version = 2
        G_reader_settings:saveSetting(BACKUP, backup)
        G_reader_settings:flush()
    end
end

-- A book opened before keeps its own font and margins, which would hide the new defaults.
-- Called just before a book reads its settings.
function Look:prepareBook(doc_settings, document)
    if not document or document.provider ~= "crengine" then return end
    local previous = doc_settings:readSetting(PREV)
    if self:isOn() and not previous then
        previous = {}
        for _, key in ipairs(BOOK_KEYS) do
            previous[key] = copy(doc_settings:readSetting(key))
            doc_settings:delSetting(key)
        end
        doc_settings:saveSetting(PREV, previous)
        -- The book may have picked up its defaults before the look was turned on
        if document.configurable then
            for key, value in pairs(self.values) do
                local name = key:match("^copt_(.+)$")
                if name then document.configurable[name] = copy(value) end
            end
        end
    elseif previous and not self:isOn() then
        for _, key in ipairs(BOOK_KEYS) do
            if previous[key] == nil then doc_settings:delSetting(key) else doc_settings:saveSetting(key, previous[key]) end
        end
        doc_settings:delSetting(PREV)
    end
end

return Look
