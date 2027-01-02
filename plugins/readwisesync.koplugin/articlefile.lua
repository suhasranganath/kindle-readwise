--[[ Makes an EPUB of an article: a heading, Readwise's text, its pictures, and a cover for the sleep screen.
Readwise's plain text is saved beside it, because places and highlights are counted in that. ]]
local http = require("socket.http")
local logger = require("logger")
local socket_url = require("socket.url")
local socketutil = require("socketutil")
local util = require("util")

local File = {
    PICTURES = 40, -- at most this many
    SECONDS = 45, -- and no more than this long for all of them
    BYTES = 4 * 1024 * 1024, -- each
}

local CSS = [[
body { margin: 0; }
p { margin: 0 0 0.8em 0; text-indent: 0; }
img { max-width: 100%; }
figure { margin: 0.8em 0; text-align: center; }
figcaption { font-size: 0.8em; text-align: center; }
blockquote { margin: 0.8em 1.2em; }
pre, code { font-family: monospace; font-size: 0.85em; }
.rw-site { text-transform: uppercase; font-size: 0.75em; margin: 0; text-align: left; }
.rw-title { font-size: 1.5em; line-height: 1.2; margin: 0.2em 0 0.3em 0; text-align: left; page-break-before: avoid; }
.rw-by { font-size: 0.8em; margin: 0 0 1.4em 0; padding-bottom: 1em; border-bottom: 1px solid #999999; text-align: left; }
]]

local function escape(text) return (util.htmlEscape(text or "")) end

-- Told by the first bytes, as many addresses say nothing or the wrong thing
function File.pictureType(data)
    if data:sub(1, 8) == "\137PNG\r\n\26\n" then return "png", "image/png" end
    if data:sub(1, 3) == "\255\216\255" then return "jpg", "image/jpeg" end
    if data:sub(1, 4) == "GIF8" then return "gif", "image/gif" end
    if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then return "webp", "image/webp" end
    if data:sub(1, 400):find("<svg", 1, true) then return "svg", "image/svg+xml" end
end

function File.getPicture(url)
    local parts, size, stop = {}, 0, os.time() + 12
    local function sink(chunk)
        if chunk then
            size = size + #chunk
            if size > File.BYTES or os.time() > stop then return nil, "too much" end
            table.insert(parts, chunk)
        end
        return 1
    end
    socketutil:set_timeout(5, 12)
    local ok, result, code = pcall(http.request, { url = url, sink = sink })
    socketutil:reset_timeout()
    if ok and result and code == 200 then return table.concat(parts) end
end

local function attribute(tag, name)
    return tag:match("[%s\"']" .. name .. '%s*=%s*"([^"]*)"') or tag:match("[%s\"']" .. name .. "%s*=%s*'([^']*)'")
end

-- Counting pictures of newsletters, one dot in size
local function isDot(tag)
    local w, h = tonumber(attribute(tag, "width")), tonumber(attribute(tag, "height"))
    return w and w <= 3 or h and h <= 3 or false
end

-- Swaps the addresses of the pictures for copies. Those that can't be had leave no trace.
function File.takePictures(html, base, options)
    options = options or {}
    local pictures, known = {}, {}
    local stop = os.time() + (options.seconds or File.SECONDS)
    html = html:gsub("<[iI][mM][gG]%f[%s/>][^>]*>", function(tag)
        local src = attribute(tag, "src")
        if not src or isDot(tag) or src:find("^data:") then return "" end
        src = util.htmlEntitiesToUtf8(src):gsub("%s", "%%20")
        if src:sub(1, 2) == "//" then src = "https:" .. src
        elseif not src:find("^%a[%w+.-]*:") and base then src = socket_url.absolute(base, src) end
        if not src:find("^https?://") then return "" end
        if known[src] == nil then
            known[src] = false
            if #pictures < File.PICTURES and os.time() < stop then
                local data = File.getPicture(src)
                local ext, mime = File.pictureType(data or "")
                if ext then
                    local n = #pictures + 1
                    pictures[n] = { name = "images/" .. n .. "." .. ext, mime = mime, data = data }
                    known[src] = pictures[n].name
                end
            end
        end
        return known[src] and '<img src="' .. known[src] .. '" alt=""/>' or ""
    end)
    return html, pictures
end

-- A plain title page, so that the sleep screen shows what is being read
function File.cover(a)
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Screen = require("device").screen
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local w, h = Screen:getWidth(), Screen:getHeight()
    if w > h then w, h = h, w end
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    local margin, y = math.floor(w * 0.1), math.floor(h * 0.2)
    bb:paintRect(margin, y, math.floor(w * 0.12), math.max(2, math.floor(h * 0.006)), Blitbuffer.COLOR_BLACK)
    y = y + math.floor(h * 0.04)
    for _, line in ipairs({ { a.title, "NotoSerif-Bold.ttf", 34, 0.45 }, { a.author or a.from, "NotoSerif-Regular.ttf", 20, 0.1 } }) do
        if line[1] then
            local t = TextBoxWidget:new{ text = line[1], face = Font:getFace(line[2], line[3]) or Font:getFace("cfont", line[3]),
                width = w - 2 * margin, height = math.floor(h * line[4]), height_adjust = true, height_overflow_show_ellipsis = true }
            t:paintTo(bb, margin, y)
            y = y + t:getSize().h + math.floor(h * 0.02)
            t:free()
        end
    end
    local path = os.tmpname()
    bb:writeToFile(path, "png")
    bb:free()
    local f = io.open(path, "rb")
    local data = f and f:read("*a")
    if f then f:close() end
    os.remove(path)
    return data ~= "" and data or nil
end

function File.byline(a)
    local parts = {}
    if a.author and a.author ~= a.from then table.insert(parts, a.author) end
    if a.minutes then table.insert(parts, a.minutes .. " min") end
    local y, m, d = (a.published or a.saved or ""):match("^(%d+)-(%d+)-(%d+)")
    if y then table.insert(parts, tonumber(d) .. os.date(" %B %Y", os.time{ year = y, month = m, day = 15 })) end
    return table.concat(parts, " · ")
end

-- Sizes, colours and line heights meant for a mail program or a website make a mess here. What was hidden stays hidden.
local LOOKS = { "style", "class", "width", "height", "align", "valign", "bgcolor", "color", "face", "size", "border", "cellpadding", "cellspacing" }
local LAYOUT = { table = true, tbody = true, thead = true, tfoot = true, tr = true, td = true, th = true, center = true }
function File.plainLook(html, is_mail)
    return (html:gsub("<(/?)([%a][%w]*)([^>]*)>", function(slash, name, rest)
        local low = name:lower()
        if low == "font" then return "" end
        if low == "img" then return end -- its size tells whether it is worth fetching
        if slash == "" then
            local hidden = (attribute(" " .. rest, "style") or ""):lower():gsub("%s", ""):find("display:none", 1, true)
            for _, key in ipairs(LOOKS) do
                rest = rest:gsub("(%s)" .. key .. '%s*=%s*"[^"]*"', "%1"):gsub("(%s)" .. key .. "%s*=%s*'[^']*'", "%1")
                    :gsub("(%s)" .. key .. "%s*=%s*[^%s\"'>]+", "%1")
            end
            if hidden then rest = ' style="display:none"' .. rest end
        end
        -- Newsletters use tables to place things side by side on a wide screen
        if is_mail and LAYOUT[low] then name = "div" end
        return "<" .. slash .. name .. rest .. ">"
    end))
end

-- The page itself, without the pictures fetched yet
function File.page(a, html)
    html = html:gsub("<!%-%-.-%-%->", ""):gsub("<head.->.-</head>", "")
    for _, name in ipairs({ "script", "style", "iframe", "video", "audio", "object" }) do
        html = html:gsub("<" .. name .. "%f[%s>][^>]*>.-</" .. name .. ">", "")
    end
    html = html:gsub("</?html[^>]*>", ""):gsub("</?body[^>]*>", ""):gsub("<!DOCTYPE[^>]*>", "")
        :gsub("<source%f[%s/>][^>]*>", ""):gsub("<embed%f[%s/>][^>]*>", "")
    html = File.plainLook(html, a.kind == "email")
    -- Many articles start with their own title, which is above it already
    local function bare(text) return (util.htmlEntitiesToUtf8(text:gsub("<[^>]*>", "")):lower():gsub("[%s%p]+", "")) end
    local before, heading, rest = html:match("^(.-)<h1[^>]*>(.-)</h1>(.*)$")
    if heading and bare(before) == "" and bare(heading) == bare(escape(a.title)) then html = before .. rest end
    local head = (a.from and '<p class="rw-site">' .. escape(a.from) .. "</p>" or "")
        .. '<h1 class="rw-title">' .. escape(a.title) .. "</h1>"
        .. '<p class="rw-by">' .. escape(File.byline(a)) .. "</p>"
    return head .. html
end

local function save(path, data)
    local f = io.open(path .. ".new", "wb")
    if not f then return false end
    f:write(data)
    f:close()
    return os.rename(path .. ".new", path)
end

function File.build(core, a, html, path, options)
    options = options or {}
    local text = core.plainText(html)
    if not text:find("%S") then return false end
    local body, pictures = File.takePictures(File.page(a, html), a.url, options)
    local page = require("libs/libkoreader-cre").getBalancedHTML('<html xmlns="http://www.w3.org/1999/xhtml"><head><title>' .. escape(a.title)
        .. '</title><link rel="stylesheet" type="text/css" href="style.css"/></head><body>' .. body .. "</body></html>", 0x0)
    local ok, cover = pcall(File.cover, a)
    if not ok then
        logger.warn("Readwise articles: no cover", cover)
        cover = nil
    end
    if cover then table.insert(pictures, { name = "images/cover.png", mime = "image/png", data = cover, id = "cover" }) end

    local items = {}
    for i, p in ipairs(pictures) do
        table.insert(items, string.format('<item id="%s" href="%s" media-type="%s"/>', p.id or "img" .. i, p.name, p.mime))
    end
    local epub = require("ffi/archiver").Writer:new{}
    -- Two processes may be making the same one: a tap while the downloads are going on
    local part = path .. (options.tap and ".tap" or ".part")
    if not epub:open(part, "epub") then return false end
    local now, failed = os.time(), false
    local function add(name, data)
        if not epub:addFileFromMemory(name, data, now) then failed = true end
    end
    epub:setZipCompression("store")
    add("mimetype", "application/epub+zip")
    epub:setZipCompression("deflate")
    add("META-INF/container.xml", [[<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>]])
    add("OEBPS/content.opf", '<?xml version="1.0" encoding="utf-8"?>\n'
        .. '<package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" unique-identifier="id" version="2.0">'
        .. '<metadata><dc:identifier id="id">readwise-' .. a.id .. "</dc:identifier><dc:title>" .. escape(a.title) .. "</dc:title>"
        .. "<dc:creator>" .. escape(a.author or a.from or "") .. "</dc:creator>"
        .. (cover and '<meta name="cover" content="cover"/>' or "") .. "</metadata><manifest>"
        .. '<item id="page" href="page.html" media-type="application/xhtml+xml"/><item id="css" href="style.css" media-type="text/css"/>'
        .. table.concat(items) .. '</manifest><spine><itemref idref="page"/></spine></package>')
    add("OEBPS/style.css", CSS)
    add("OEBPS/page.html", page)
    epub:setZipCompression("store")
    for _, p in ipairs(pictures) do add("OEBPS/" .. p.name, p.data) end
    epub:close()
    if failed or not save(core.textPath(a.id), text) or not os.rename(part, path) then
        os.remove(part)
        return false
    end
    collectgarbage()
    return true
end

return File
