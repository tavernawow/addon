local _, ns = ...
local Util = ns.Util

-- Module registry and lifecycle. Builds the `ctx` every module receives;
-- modules never see the transport or each other.
local Kernel = {}
Kernel.__index = Kernel
ns.Kernel = Kernel

local PORTS = { "transport", "storage", "clock", "timer", "roster", "codec", "random", "log" }

-- ports: transport, storage, clock, timer, roster, codec, random, log; version
function Kernel.new(ports)
    for _, name in ipairs(PORTS) do
        assert(type(ports[name]) == "table", "missing port: " .. name)
    end
    local self = setmetatable({}, Kernel)
    self.ports = ports
    self.modules = {}
    self.byName = {}
    self.started = false
    self.resolver = nil
    self.localEvents = {}
    return self
end

function Kernel:module(name)
    assert(not self.started, "modules must be registered before start")
    assert(type(name) == "string" and name:match("^[%l%d_]+$"), "bad module name")
    assert(not self.byName[name], "module already registered: " .. name)
    local module = { name = name }
    self.modules[#self.modules + 1] = module
    self.byName[name] = module
    return module
end

function Kernel:get(name)
    return self.byName[name]
end

-- Why a write is not allowed right now, or nil when it is.
function Kernel:blocked(policy)
    if policy.requires == "peers" then
        if #self.sync:peers() == 0 then
            return "alone"
        end
    elseif policy.requires == "synced" then
        if self.sync.state ~= "synced" then
            return self.sync.state == "alone" and "alone" or "not_synced"
        end
    end
    return nil
end

function Kernel:collection(module, shortName, policy)
    local kernel, store = self, self.store
    local name = module.name .. "." .. shortName
    local stored = store:define(name, policy)
    local col = { name = name }

    function col:put(key, data, opts)
        local reason = kernel:blocked(stored)
        if reason then
            return nil, reason
        end
        return store:write(name, key, data, opts)
    end

    -- Deleting an own record is always allowed, whatever the network state.
    function col:delete(key)
        return store:remove(name, key)
    end

    function col:get(author, key)
        local rec = store:get(name, author, key)
        if rec and not rec.deleted and rec.expiresAt > kernel.ports.clock.now() then
            return rec
        end
        return nil
    end

    function col:query(filter)
        local list = store:list(name, filter)
        if filter and filter.where then
            local out = {}
            for _, rec in ipairs(list) do
                if filter.where(rec) then
                    out[#out + 1] = rec
                end
            end
            return out
        end
        return list
    end

    function col:subscribe(fn)
        return store:subscribe(name, fn)
    end

    function col:newKey()
        return store:newKey()
    end

    function col:blocked()
        return kernel:blocked(stored)
    end

    return col
end

function Kernel:context(module)
    local kernel, ports, sync = self, self.ports, self.sync
    local ctx = {
        roster = ports.roster,
        clock = ports.clock,
        timer = ports.timer,
        random = ports.random,
        log = ports.log,
    }

    ctx.store = {}
    function ctx.store:collection(shortName, policy)
        assert(not kernel.started, "collections must be declared in init")
        return kernel:collection(module, shortName, policy)
    end

    ctx.bus = {}
    function ctx.bus:publish(topic, body)
        sync:publish(module.name .. "." .. topic, body)
    end
    function ctx.bus:send(name, topic, body)
        sync:sendTo(name, module.name .. "." .. topic, body)
    end
    function ctx.bus:subscribe(topic, fn)
        return sync:subscribeTopic(module.name .. "." .. topic, fn)
    end

    -- In-process events between modules; nothing here touches the network.
    ctx.events = {}
    function ctx.events:emit(event, ...)
        local emitter = kernel.localEvents[event]
        if emitter then
            emitter.emit(...)
        end
    end
    function ctx.events:on(event, fn)
        if not kernel.localEvents[event] then
            kernel.localEvents[event] = Util.emitter(function(err) ports.log.warn("event listener:", event, err) end)
        end
        return kernel.localEvents[event].subscribe(fn)
    end

    ctx.net = {}
    function ctx.net:state()
        return sync.state
    end
    function ctx.net:peers()
        return sync:peers()
    end
    function ctx.net:isAway(name)
        return sync:isAway(name)
    end
    function ctx.net:subscribe(fn)
        return sync:subscribe(fn)
    end

    ctx.identity = {}
    function ctx.identity:playerOf(character)
        if kernel.resolver then
            local ok, player = pcall(kernel.resolver, character)
            if ok and type(player) == "string" then
                return player
            end
        end
        return character
    end
    function ctx.identity:setResolver(fn)
        kernel.resolver = fn
    end

    self.settings[module.name] = self.settings[module.name] or {}
    ctx.settings = self.settings[module.name]
    return ctx
end

function Kernel:start()
    assert(not self.started, "kernel already started")
    local ports = self.ports
    self.settings = ports.storage.load("settings") or {}
    self.store = ns.Store.new({ clock = ports.clock, roster = ports.roster, codec = ports.codec, log = ports.log })
    self.sync = ns.Sync.new({
        store = self.store,
        transport = ports.transport,
        codec = ports.codec,
        clock = ports.clock,
        timer = ports.timer,
        roster = ports.roster,
        random = ports.random,
        log = ports.log,
        version = ports.version,
        direct = ports.direct,
    })
    for _, module in ipairs(self.modules) do
        module.ctx = self:context(module)
        if module.init then
            module:init(module.ctx)
        end
    end
    self.started = true
    self.store:restore(ports.storage.load("store"))
    self.sync:start()
    for _, module in ipairs(self.modules) do
        if module.enable then
            module:enable()
        end
    end
end

-- Hand the current state to the Storage port (the adapter calls this on logout).
function Kernel:flush()
    self.ports.storage.save("store", self.store:dump())
    self.ports.storage.save("settings", self.settings)
end

function Kernel:stop()
    for _, module in ipairs(self.modules) do
        if module.disable then
            module:disable()
        end
    end
    self:flush()
    self.sync:stop()
end
