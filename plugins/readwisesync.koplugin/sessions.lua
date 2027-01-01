-- Turns page turns into reading sessions. Knows nothing about Readwise or the screen.
local Sessions = {
    PAGE_MAX = 120, -- more than this on one page is time away from the book (KOReader's statistics do the same)
    PAGE_MIN = 5, -- less than this is flicking past, not reading
    GAP = 15 * 60, -- a longer break starts a new session
    SHORTEST = 60, -- less reading than this is just a look
    SETTLED = 180, -- after a jump, this much reading makes it the reader's place; until then it's a glimpse
}
Sessions.__index = Sessions

-- `parts` are stretches of the book read page after page; a jump starts another one.
function Sessions:new(parts)
    return setmetatable({ parts = parts or {} }, self)
end

function Sessions:settle(now)
    local part, since = self.parts[#self.parts], self.since
    self.since = nil
    if not part or not since then return end
    local spent = math.max(0, math.min(now - since, self.PAGE_MAX))
    part.read = part.read + spent
    part.ended = math.max(part.ended, since + spent)
    if spent >= self.PAGE_MIN and part.page > part.last then part.last, part.to = part.page, part.at end
end

local function follows(part, page, now)
    return part and math.abs(page - part.page) <= 1 and now - part.ended <= Sessions.GAP
end

function Sessions:page(page, xp, now)
    if not xp then return end
    self:settle(now)
    local count = #self.parts
    if count > 1 and not follows(self.parts[count], page, now) and self.parts[count].read < self.SHORTEST
            and follows(self.parts[count - 1], page, now) then
        table.remove(self.parts) -- back from looking something up
        count = count - 1
    end
    local part = self.parts[count]
    if follows(part, page, now) then
        part.page, part.at = page, xp
    else
        -- a quick look that leads to yet another place is not worth keeping
        if part and part.read < self.SHORTEST then table.remove(self.parts) end
        table.insert(self.parts, { page = page, last = page, from = xp, to = xp, at = xp, started = now, ended = now, read = 0 })
    end
    self.since = now
end

-- Where the reader really is, given where they were before: `place` unless they read on from there or settled
-- somewhere else. `page_of` gives the page number of a position.
function Sessions:follow(place, page_of)
    for _, part in ipairs(self.parts) do
        if not part.real then
            local near = place and math.abs(page_of(part.from) - page_of(place)) <= 2
            part.real = part.read >= self.SETTLED or near and part.read >= 20 or not place and part.read >= self.SHORTEST
        end
        if part.real then place = part.at end
    end
    return place
end

-- True if the reader has been away too long for the current session to go on
function Sessions:isOver(now)
    local part = self.parts[#self.parts]
    return part ~= nil and self.since == nil and now - part.ended > self.GAP
end

-- Ends everything and returns the sessions worth keeping
function Sessions:finish(now)
    self:settle(now)
    local done = {}
    for _, part in ipairs(self.parts) do
        if part.read >= self.SHORTEST then table.insert(done, part) end
    end
    self.parts = {}
    return done
end

return Sessions
