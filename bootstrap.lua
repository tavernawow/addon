local _, ns = ...

-- Wires the engine to the game: builds the kernel on the game-side ports and
-- starts it once the guild roster is known. Feature modules register with
-- ns.kernel at file load; the kernel itself starts later.
ns.kernel = ns.Kernel.new({
    transport = ns.Transport.port,
    storage = ns.Ports.storage,
    clock = ns.Ports.clock,
    timer = ns.Ports.timer,
    roster = ns.Roster.port,
    codec = ns.Ports.codec,
    random = ns.Ports.random,
    log = ns.Ports.log,
    version = ns.version,
})

local Network = ns:NewModule("Network")
Network.started = false
Network.listeners = {}

local ROSTER_POLL = 15 -- the game only refreshes online status on request

-- "noguild" | "loading" | "alone" | "syncing" | "synced", number of peers
function Network:Status()
    if not self.started then
        return (IsInGuild and IsInGuild()) and "loading" or "noguild", 0
    end
    return ns.kernel.sync.state, #ns.kernel.sync:peers()
end

function Network:OnChange(fn)
    self.listeners[#self.listeners + 1] = fn
end

function Network:Notify(change)
    for _, fn in ipairs(self.listeners) do
        fn(change)
    end
end

function Network:TryStart()
    if self.started or not (IsInGuild and IsInGuild()) then
        return
    end
    local guild = GetGuildInfo("player")
    if not guild or not ns.Roster.selfName then
        return
    end
    ns.Ports.guildKey = guild
    -- Addressed messages go over the guild channel unless whispers are
    -- switched on (/taverna whisper).
    ns.kernel.ports.direct = ns.db.whisper and "whisper" or "guild"
    ns.kernel:start()
    self.started = true
    ns.kernel.sync:subscribe(function(change)
        if change.kind == "newer_version" then
            ns:Print(ns.L["NEWER_VERSION"]:format(tostring(change.version)))
        elseif change.kind == "outdated" then
            ns:Print(ns.L["OUTDATED"])
        end
        self:Notify(change)
    end)
    self:Notify({ kind = "started" })
end

function Network:OnEnable()
    ns.Transport.enable()
    ns:RegisterEvent("GUILD_ROSTER_UPDATE", function()
        ns.Roster.refresh()
        self:TryStart()
    end)
    ns:RegisterEvent("PLAYER_LOGOUT", function()
        if self.started then
            ns.kernel:flush()
        end
    end)
    ns.Roster.request()
    ns.Ports.timer.every(ROSTER_POLL, ns.Roster.request)
    -- The roster may already be in memory (e.g. after /reload).
    ns.Roster.refresh()
    self:TryStart()
end

---------------------------------------------------------------------------
-- Diagnostics
---------------------------------------------------------------------------

local function counts(map)
    local parts = {}
    for key, n in pairs(map) do
        parts[#parts + 1] = tostring(key) .. "=" .. n
    end
    table.sort(parts)
    return #parts > 0 and table.concat(parts, " ") or "-"
end

-- Everything needed to tell from a chat screenshot why two clients disagree.
function ns.commands.diag()
    local state, peers = Network:Status()
    ns:Print("v" .. ns.version, "state:", state, "peers:", peers, "direct:", ns.db.whisper and "whisper" or "guild")
    if not Network.started then
        return
    end
    local sync, store = ns.kernel.sync, ns.kernel.store
    ns:Print("me:", tostring(ns.Roster.selfName), "| with addon:", table.concat(sync:peers(), ", "))
    for _, name in ipairs(store:collections()) do
        local total, own = 0, 0
        for _, rec in ipairs(store:list(name, { deleted = true })) do
            total = total + 1
            if rec.author == ns.Roster.selfName then
                own = own + 1
            end
        end
        local policy = store:policy(name)
        local hash = policy.replication == "durable" and store:colHash(name) or "-"
        ns:Print(" ", name, policy.replication, "records:", total, "own:", own, "hash:", hash)
    end
    ns:Print("sent:", counts(sync.counts.tx))
    ns:Print("received:", counts(sync.counts.rx))
    local link = ns.Transport.link
    ns:Print("link: sent", link.stats.sent, "queued", link:queued(), "throttled", link.stats.throttled,
        "dropped", link.stats.dropped, "| game codes:", counts(ns.Transport.codes))
    local failure = ns.Transport.lastFailure
    if failure then
        ns:Print("last failure: code", failure.code, failure.channel, tostring(failure.target),
            (GetServerTime() - failure.at) .. " s ago")
    end
end

function ns.commands.whisper()
    ns.db.whisper = not ns.db.whisper
    if Network.started then
        ns.kernel.sync.direct = ns.db.whisper and "whisper" or "guild"
    end
    ns:Print(ns.db.whisper and ns.L["WHISPER_ON"] or ns.L["WHISPER_OFF"])
end
