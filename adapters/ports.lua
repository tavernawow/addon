local _, ns = ...

-- Game-side implementations of the simple engine ports:
-- clock, timer, random, log, codec, storage.
local Ports = {}
ns.Ports = Ports

local DAY = 86400

-- Character names as the game reports them in addon messages and the roster.
function ns.NormalizeName(name)
    if type(name) ~= "string" then
        return name
    end
    if Ambiguate then
        return Ambiguate(name, "none")
    end
    return name
end

local function untilDailyReset()
    if C_DateAndTime and C_DateAndTime.GetSecondsUntilDailyReset then
        return C_DateAndTime.GetSecondsUntilDailyReset()
    end
    if GetQuestResetTime then
        return GetQuestResetTime()
    end
    return 0
end

Ports.clock = {
    now = function()
        return GetServerTime()
    end,
    -- Game-day number: constant between two daily resets of the server.
    day = function()
        return math.floor((GetServerTime() + untilDailyReset()) / DAY)
    end,
}

Ports.timer = {}

function Ports.timer.after(seconds, fn)
    local cancelled = false
    C_Timer.After(math.max(seconds, 0), function()
        if not cancelled then
            fn()
        end
    end)
    return function()
        cancelled = true
    end
end

function Ports.timer.every(seconds, fn)
    local cancelled = false
    local function step()
        if cancelled then
            return
        end
        fn()
        C_Timer.After(seconds, step)
    end
    C_Timer.After(seconds, step)
    return function()
        cancelled = true
    end
end

Ports.random = {
    uniform = function(a, b)
        return a + math.random() * (b - a)
    end,
}

Ports.log = {
    debug = function(...) ns:Debug(...) end,
    info = function(...) ns:Debug(...) end,
    warn = function(...) ns:Debug("|cffff8800warn|r", ...) end,
}

Ports.codec = ns.Codec

-- Replicated state is cached per guild in the account-wide SavedVariables.
-- The game writes them to disk only on logout and /reload.
Ports.guildKey = nil

local function bucket()
    local db = ns.db
    db.guilds = db.guilds or {}
    local key = Ports.guildKey or "?"
    db.guilds[key] = db.guilds[key] or {}
    return db.guilds[key]
end

Ports.storage = {
    load = function(scope)
        return bucket()[scope]
    end,
    save = function(scope, value)
        bucket()[scope] = value
    end,
}
