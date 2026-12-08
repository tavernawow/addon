local _, ns = ...

-- Framing and pacing between the protocol and the raw addon channel.
--
-- Outgoing: messages longer than one chat message are split into chunks, and
-- everything goes through priority queues paced to the game's throttle
-- (measured in Forever: 10 messages at once, then one per second).
-- Incoming: chunks are reassembled per sender.
--
-- Pure Lua: the game-specific send function is injected.
local Link = {}
Link.__index = Link
ns.Link = Link

Link.MAX_TEXT = 255   -- the game silently truncates longer messages
Link.CHUNK = 240      -- payload bytes per message, leaving room for the header
Link.BURST = 8        -- kept below the measured 10 as a safety margin
Link.RATE = 1         -- messages per second once the burst is spent
Link.THROTTLE_PAUSE = 2
Link.RETRY_PAUSE = 5  -- e.g. the game has addon messaging locked down
Link.MAX_TRIES = 12
Link.MAX_QUEUE = 300
Link.PARTIAL_TTL = 30
Link.MAX_PARTS = 40

local PRIORITIES = { "ALERT", "NORMAL", "BULK" }

-- deps:
--   sendRaw(text, channel, target) -> "ok" | "throttle" | "retry" | "fail"
--   now() -> seconds (fractional), timer.after(sec, fn), log
function Link.new(deps)
    local self = setmetatable({}, Link)
    self.sendRaw = deps.sendRaw
    self.now = deps.now
    self.timer = deps.timer
    self.log = deps.log
    self.queues = { ALERT = {}, NORMAL = {}, BULK = {} }
    self.tokens = Link.BURST
    self.refilledAt = deps.now()
    self.scheduled = false
    self.nextId = 0
    self.partials = {}
    self.listener = nil
    self.stats = { sent = 0, dropped = 0, throttled = 0 }
    return self
end

function Link:onMessage(fn)
    self.listener = fn
end

function Link:queued()
    return #self.queues.ALERT + #self.queues.NORMAL + #self.queues.BULK
end

local ID_CHARS = "0123456789abcdefghijklmnopqrstuvwxyz"

function Link:frames(bytes)
    if #bytes <= Link.CHUNK then
        return { "S" .. bytes }
    end
    self.nextId = (self.nextId + 1) % (36 * 36)
    local hi, lo = math.floor(self.nextId / 36) + 1, self.nextId % 36 + 1
    local id = ID_CHARS:sub(hi, hi) .. ID_CHARS:sub(lo, lo)
    local frames = {}
    for from = 1, #bytes, Link.CHUNK do
        local last = from + Link.CHUNK > #bytes
        local tag = from == 1 and "F" or (last and "L" or "M")
        frames[#frames + 1] = tag .. id .. bytes:sub(from, from + Link.CHUNK - 1)
    end
    return frames
end

function Link:enqueue(bytes, prio, channel, target)
    local queue = self.queues[prio] or self.queues.NORMAL
    for _, text in ipairs(self:frames(bytes)) do
        queue[#queue + 1] = { text = text, channel = channel, target = target, tries = 0 }
    end
    -- Under sustained overload the least important traffic is shed first.
    while self:queued() > Link.MAX_QUEUE do
        local victim = #self.queues.BULK > 0 and self.queues.BULK
            or (#self.queues.NORMAL > 0 and self.queues.NORMAL or self.queues.ALERT)
        table.remove(victim, 1)
        self.stats.dropped = self.stats.dropped + 1
    end
    self:pump()
end

function Link:broadcast(bytes, prio)
    self:enqueue(bytes, prio, "GUILD", nil)
end

function Link:whisper(name, bytes, prio)
    self:enqueue(bytes, prio, "WHISPER", name)
end

function Link:schedule(delay)
    if self.scheduled then
        return
    end
    self.scheduled = true
    self.timer.after(delay, function()
        self.scheduled = false
        self:pump()
    end)
end

function Link:pump()
    if self.scheduled then
        return
    end
    local now = self.now()
    self.tokens = math.min(Link.BURST, self.tokens + (now - self.refilledAt) * Link.RATE)
    self.refilledAt = now

    while self.tokens >= 1 do
        local queue
        for _, prio in ipairs(PRIORITIES) do
            if #self.queues[prio] > 0 then
                queue = self.queues[prio]
                break
            end
        end
        if not queue then
            return
        end
        local job = queue[1]
        local result = self.sendRaw(job.text, job.channel, job.target)
        if result == "ok" then
            table.remove(queue, 1)
            self.tokens = self.tokens - 1
            self.stats.sent = self.stats.sent + 1
        elseif result == "throttle" or result == "retry" then
            job.tries = job.tries + 1
            if job.tries > Link.MAX_TRIES then
                table.remove(queue, 1)
                self.stats.dropped = self.stats.dropped + 1
            end
            if result == "throttle" then
                self.tokens = 0 -- the game's bucket is emptier than ours
                self.stats.throttled = self.stats.throttled + 1
                self:schedule(Link.THROTTLE_PAUSE)
            else
                self:schedule(Link.RETRY_PAUSE)
            end
            return
        else
            table.remove(queue, 1)
            self.stats.dropped = self.stats.dropped + 1
            self.log.debug("send failed:", tostring(job.channel), tostring(job.target))
        end
    end
    if self:queued() > 0 then
        self:schedule((1 - self.tokens) / Link.RATE)
    end
end

-- Feed one raw addon message; complete messages go to the listener.
function Link:receive(sender, text, channel)
    if type(text) ~= "string" or text == "" or not self.listener then
        return
    end
    local tag = text:sub(1, 1)
    if tag == "S" then
        self.listener(sender, text:sub(2), channel)
        return
    end
    if tag ~= "F" and tag ~= "M" and tag ~= "L" then
        return
    end
    local now = self.now()
    for key, partial in pairs(self.partials) do
        if now - partial.at > Link.PARTIAL_TTL then
            self.partials[key] = nil
        end
    end
    local key = sender .. "\0" .. channel .. "\0" .. text:sub(2, 3)
    local body = text:sub(4)
    if tag == "F" then
        self.partials[key] = { parts = { body }, at = now }
        return
    end
    local partial = self.partials[key]
    if not partial then
        return -- the first chunk was lost; the protocol tolerates the gap
    end
    partial.parts[#partial.parts + 1] = body
    partial.at = now
    if tag == "L" then
        self.partials[key] = nil
        self.listener(sender, table.concat(partial.parts), channel)
    elseif #partial.parts > Link.MAX_PARTS then
        self.partials[key] = nil
    end
end
