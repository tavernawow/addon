-- Network simulator for engine tests: virtual time, a shared guild roster,
-- lossy delayed delivery, logins, logouts and crashes. Run from the repo root.

local Sim = {}
Sim.__index = Sim

Sim.BURST = 10 -- messages a client may send at once
Sim.RATE = 1   -- messages per second after that

local ENGINE = {
    "engine/util.lua", "engine/store.lua", "engine/sync.lua", "engine/kernel.lua",
    "engine/codec.lua", "engine/link.lua",
}

-- Loads the engine the way the game does: every file gets (addonName, ns).
function Sim.loadEngine()
    local ns = {}
    for _, path in ipairs(ENGINE) do
        assert(loadfile(path))("Taverna", ns)
    end
    return ns
end

local function copy(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = copy(x)
    end
    return out
end
Sim.copy = copy

-- Test codec: a table <-> Lua-literal string. Deterministic, so sizes are stable.
local function serialize(v)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        for _, k in ipairs(keys) do
            local key = type(k) == "number" and ("[" .. k .. "]") or ("[" .. string.format("%q", k) .. "]")
            parts[#parts + 1] = key .. "=" .. serialize(v[k])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    elseif t == "string" then
        return string.format("%q", v)
    end
    return tostring(v)
end

Sim.codec = {
    encode = serialize,
    decode = function(bytes)
        if type(bytes) ~= "string" then
            return nil
        end
        local fn = loadstring("return " .. bytes)
        if not fn then
            return nil
        end
        setfenv(fn, {})
        local ok, value = pcall(fn)
        return ok and value or nil
    end,
}

-- opts: seed, loss (0..1), latency = { min, max }, start (server time)
function Sim.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Sim)
    self.ns = Sim.loadEngine()
    self.time = opts.start or 1796700000
    self.loss = opts.loss or 0
    self.latency = opts.latency or { 0.05, 0.4 }
    self.seed = opts.seed or 1
    self.queue = {}
    self.seq = 0
    self.members = {} -- [name] = { rank = n, online = bool }
    self.nodes = {}
    self.stats = { sent = 0, bytes = 0, dropped = 0 }
    self.logs = {}
    self.direct = opts.direct -- nil: the engine default
    return self
end

function Sim:random()
    self.seed = (self.seed * 1103515245 + 12345) % 2147483648
    return self.seed / 2147483648
end

function Sim:schedule(delay, fn)
    self.seq = self.seq + 1
    local event = { at = self.time + math.max(delay, 0), seq = self.seq, fn = fn }
    self.queue[#self.queue + 1] = event
    return function()
        event.fn = nil
    end
end

-- Advance virtual time, running everything due on the way.
function Sim:run(seconds)
    local stop = self.time + seconds
    while true do
        local best
        for i, event in ipairs(self.queue) do
            if event.at <= stop and (not best or event.at < self.queue[best].at
                or (event.at == self.queue[best].at and event.seq < self.queue[best].seq)) then
                best = i
            end
        end
        if not best then
            break
        end
        local event = table.remove(self.queue, best)
        self.time = event.at
        if event.fn then
            event.fn()
        end
    end
    self.time = stop
end

function Sim:rosterChanged()
    for _, node in pairs(self.nodes) do
        if node.online then
            for _, fn in ipairs(node.rosterListeners) do
                fn()
            end
        end
    end
end

-- Load a module file (e.g. "modules/online/domain.lua") into a node's kernel.
function Sim:loadModule(kernel, path)
    local ns = setmetatable({ kernel = kernel }, { __index = self.ns })
    assert(loadfile(path))("Taverna", ns)
    return ns
end

-- Deliver bytes to one node after a random latency, unless lost.
function Sim:deliver(to, sender, bytes, channel)
    self.stats.sent = self.stats.sent + 1
    self.stats.bytes = self.stats.bytes + #bytes
    if self:random() < self.loss then
        self.stats.dropped = self.stats.dropped + 1
        return
    end
    local session = to.session
    local delay = self.latency[1] + self:random() * (self.latency[2] - self.latency[1])
    self:schedule(delay, function()
        if to.online and to.session == session and to.receive then
            to.receive(sender, bytes, channel)
        end
    end)
end

-- A raw endpoint: lets a test send arbitrary bytes as a guild member.
function Sim:broadcastAs(sender, bytes)
    for _, node in pairs(self.nodes) do
        if node.online then
            self:deliver(node, sender, bytes, "GUILD")
        end
    end
end

function Sim:whisperAs(sender, target, bytes)
    local node = self.nodes[target]
    if node and node.online then
        self:deliver(node, sender, bytes, "WHISPER")
    end
end

function Sim:addMember(name, rank)
    self.members[name] = { rank = rank or 5, online = false }
end

-- setup(kernel, node) registers modules before the kernel starts.
function Sim:node(name, rank, setup)
    local sim = self
    self:addMember(name, rank)
    local node = { name = name, online = false, session = 0, disk = {}, setup = setup }
    self.nodes[name] = node

    function node:login()
        assert(not self.online, name .. " is already online")
        self.online = true
        self.session = self.session + 1
        self.rosterListeners = {}
        self.receive = nil
        sim.members[name].online = true
        local session = self.session
        local function alive()
            return self.online and self.session == session
        end

        local ports = { version = self.version or "0.1.0", codec = Sim.codec, direct = sim.direct }
        -- Outgoing throttle as measured in the game: 10 messages at once, then
        -- one per second. Like ChatThrottleLib, excess messages wait in
        -- priority queues instead of being dropped.
        local tokens, refilledAt, draining = Sim.BURST, sim.time, false
        local queues = { ALERT = {}, NORMAL = {}, BULK = {} }
        local function drain()
            draining = false
            if not alive() then
                return
            end
            tokens = math.min(Sim.BURST, tokens + (sim.time - refilledAt) * Sim.RATE)
            refilledAt = sim.time
            while tokens >= 1 do
                local job
                for _, prio in ipairs({ "ALERT", "NORMAL", "BULK" }) do
                    job = table.remove(queues[prio], 1)
                    if job then
                        break
                    end
                end
                if not job then
                    return
                end
                tokens = tokens - 1
                job()
            end
            draining = true
            sim:schedule((1 - tokens) / Sim.RATE, drain)
        end
        local function enqueue(prio, job)
            local queue = queues[prio] or queues.NORMAL
            queue[#queue + 1] = job
            sim.stats.maxQueue = math.max(sim.stats.maxQueue or 0, #queues.ALERT + #queues.NORMAL + #queues.BULK)
            if not draining then
                drain()
            end
        end

        ports.transport = {
            broadcast = function(bytes, prio)
                enqueue(prio, function() sim:broadcastAs(name, bytes) end)
            end,
            whisper = function(target, bytes, prio)
                enqueue(prio, function() sim:whisperAs(name, target, bytes) end)
            end,
            onMessage = function(fn)
                self.receive = fn
            end,
        }
        ports.storage = {
            load = function(scope)
                return copy(self.disk[scope])
            end,
            save = function(scope, value)
                self.disk[scope] = copy(value)
            end,
        }
        ports.clock = {
            now = function() return math.floor(sim.time) end,
            day = function() return math.floor(sim.time / 86400) end,
        }
        ports.timer = {}
        function ports.timer.after(sec, fn)
            return sim:schedule(sec, function()
                if alive() then
                    fn()
                end
            end)
        end
        function ports.timer.every(sec, fn)
            local cancelled = false
            local function step()
                if cancelled or not alive() then
                    return
                end
                fn()
                sim:schedule(sec, step)
            end
            sim:schedule(sec, step)
            return function()
                cancelled = true
            end
        end
        ports.roster = {
            self = function() return name end,
            isMember = function(n) return sim.members[n] ~= nil end,
            isOnline = function(n) return sim.members[n] ~= nil and sim.members[n].online end,
            rank = function(n) return sim.members[n] and sim.members[n].rank end,
            members = function()
                local list = {}
                for n in pairs(sim.members) do
                    list[#list + 1] = n
                end
                table.sort(list)
                return list
            end,
            onChange = function(fn)
                self.rosterListeners[#self.rosterListeners + 1] = fn
            end,
            info = function(n)
                local m = sim.members[n]
                return m and { level = m.level, class = m.class, zone = m.zone, rankName = m.rankName }
            end,
        }
        ports.random = {
            uniform = function(a, b) return a + sim:random() * (b - a) end,
        }
        local function logger(level)
            return function(...)
                local parts = { level, name }
                for i = 1, select("#", ...) do
                    parts[#parts + 1] = tostring((select(i, ...)))
                end
                sim.logs[#sim.logs + 1] = table.concat(parts, " ")
            end
        end
        ports.log = { debug = logger("debug"), info = logger("info"), warn = logger("warn") }

        self.kernel = sim.ns.Kernel.new(ports)
        self.mods = {}
        if self.setup then
            self.setup(self.kernel, self)
        end
        self.kernel:start()
        sim:rosterChanged()
        return self
    end

    -- crash = true: the game died, SavedVariables were not written.
    function node:logout(crash)
        assert(self.online, name .. " is not online")
        if crash then
            self.kernel.sync:stop()
        else
            self.kernel:stop()
        end
        self.online = false
        sim.members[name].online = false
        sim:rosterChanged()
    end

    function node:state()
        return self.kernel.sync.state
    end

    return node
end

return Sim
