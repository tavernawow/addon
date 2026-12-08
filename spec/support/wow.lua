-- A stand-in for the game client: loads the whole addon in the order given
-- by taverna.toc into a sandbox with a stubbed WoW API. Several clients share
-- one simulated world (time, guild roster, addon channel with the measured
-- throttle: 10 messages at once, then one per second, code 3 when exceeded).
local Sim = require("spec.support.sim")

local Wow = {}

local STD = {
    "assert", "error", "ipairs", "next", "pairs", "pcall", "select", "tonumber", "tostring", "type", "unpack",
    "setmetatable", "getmetatable", "rawget", "rawset", "string", "table", "math", "xpcall",
}

local function tocFiles(path)
    local files = {}
    for line in io.lines(path) do
        line = line:gsub("\r", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            files[#files + 1] = (line:gsub("\\", "/"))
        end
    end
    return files
end

-- Files on disk are lower-case while the toc capitalises them (the game's
-- file systems are case-insensitive), so resolve each path the same way.
local function resolve(path)
    local handle = io.open(path, "r")
    if handle then
        handle:close()
        return path
    end
    return path:lower()
end

function Wow.world(opts)
    local world = { sim = Sim.new(opts), roster = {}, clients = {}, guild = "Tavern Guild" }

    function world:member(name, rank, online, extra)
        local entry = {
            name = name, rank = rank or 5, online = online or false,
            guid = "Player-1-" .. string.format("%08X", #self.roster + 1),
            level = 30, class = "Воин", classFile = "WARRIOR", zone = "Штормград", rankName = "Путник",
        }
        for k, v in pairs(extra or {}) do
            entry[k] = v
        end
        self.roster[#self.roster + 1] = entry
        return entry
    end

    function world:client(name, rank)
        local client = Wow.client(self, self:member(name, rank, false))
        self.clients[name] = client
        return client
    end

    function world:run(seconds)
        self.sim:run(seconds)
    end

    return world
end

function Wow.client(world, entry)
    local sim = world.sim
    local client = { name = entry.name, entry = entry, online = false, session = 0, saved = {}, printed = {} }

    local function widget()
        local w = { scripts = {}, events = {}, shown = true }
        local methods = {}
        function methods:SetScript(name, fn) self.scripts[name] = fn end
        function methods:GetScript(name) return self.scripts[name] end
        function methods:RegisterEvent(event) self.events[event] = true end
        function methods:UnregisterEvent(event) self.events[event] = nil end
        function methods:Show() self.shown = true end
        function methods:Hide() self.shown = false end
        function methods:IsShown() return self.shown end
        function methods:SetText(text) self.text = text end
        function methods:GetText() return self.text end
        return setmetatable(w, { __index = function(_, key)
            if methods[key] then
                return methods[key]
            end
            if type(key) ~= "string" then
                return nil
            end
            if key:match("^Create") then
                return function()
                    local child = widget()
                    client.texts[#client.texts + 1] = child
                    return child
                end
            end
            if key:match("^Get") then
                return function() return 0 end
            end
            if key:match("^[A-Z]") then
                return function() end
            end
            return nil
        end })
    end

    function client:login()
        assert(not self.online)
        self.online = true
        self.session = self.session + 1
        entry.online = true
        local session = self.session
        local function alive()
            return self.online and self.session == session
        end

        local env = {}
        for _, name in ipairs(STD) do
            env[name] = _G[name]
        end
        env._G = env
        self.env = env
        self.frames = {}
        self.texts = {}
        self.prefixes = {}
        self.sendCodes = {}
        local tokens, refilledAt = 10, sim.time

        env.print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do
                parts[#parts + 1] = tostring((select(i, ...)))
            end
            self.printed[#self.printed + 1] = table.concat(parts, " ")
        end
        env.date, env.time = os.date, function() return math.floor(sim.time) end
        env.tinsert, env.tremove, env.format = table.insert, table.remove, string.format
        env.strlower = string.lower
        env.strtrim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
        env.strjoin = function(sep, ...) return table.concat({ ... }, sep) end
        env.tostringall = function(...)
            local out = {}
            for i = 1, select("#", ...) do
                out[i] = tostring((select(i, ...)))
            end
            return unpack(out)
        end
        env.strsplit = function(sep, text, pieces)
            local out, from = {}, 1
            while true do
                local at = text:find(sep, from, true)
                if not at or (pieces and #out + 1 >= pieces) then
                    out[#out + 1] = text:sub(from)
                    break
                end
                out[#out + 1] = text:sub(from, at - 1)
                from = at + 1
            end
            return unpack(out)
        end

        env.GetLocale = function() return "ruRU" end
        env.GetTime = function() return sim.time end
        env.GetServerTime = function() return math.floor(sim.time) end
        env.Ambiguate = function(name) return name end
        env.UnitGUID = function() return entry.guid end
        env.UnitName = function(unit)
            if unit == "target" then
                return self.target
            end
            return entry.name:match("^(%S+)"), entry.name:match("%s(.+)$")
        end
        env.GetUnitName = function() return entry.name end
        env.IsInGuild = function() return true end
        env.GetGuildInfo = function() return world.guild, entry.rankName, entry.rank end
        env.GetNumGuildMembers = function()
            local online = 0
            for _, m in ipairs(world.roster) do
                online = online + (m.online and 1 or 0)
            end
            return #world.roster, online
        end
        env.GetGuildRosterInfo = function(i)
            local m = world.roster[i]
            if not m then
                return nil
            end
            return m.name, m.rankName, m.rank, m.level, m.class, m.zone, "", "", m.online, 0, m.classFile,
                -1, 0, false, false, 3, m.guid
        end
        env.C_AddOns = { GetAddOnMetadata = function() return self.version or "0.4.0" end }
        env.C_DateAndTime = { GetSecondsUntilDailyReset = function() return 86400 - math.floor(sim.time) % 86400 end }
        env.C_Timer = {
            After = function(sec, fn)
                sim:schedule(sec, function()
                    if alive() then
                        fn()
                    end
                end)
            end,
        }
        env.C_GuildInfo = {
            GuildRoster = function()
                sim:schedule(0.2, function()
                    if alive() then
                        self:fire("GUILD_ROSTER_UPDATE")
                    end
                end)
            end,
        }
        env.C_ChatInfo = {
            RegisterAddonMessagePrefix = function(prefix)
                self.prefixes[prefix] = true
                return true, 0
            end,
            SendAddonMessage = function(prefix, text, channel, target)
                -- Tests may make the game refuse or swallow particular messages:
                -- sendFilter(channel, target, text) returns a result code, or nil.
                if self.sendFilter then
                    local code = self.sendFilter(channel, target, text)
                    if code then
                        self.sendCodes[#self.sendCodes + 1] = code
                        return code
                    end
                end
                tokens = math.min(10, tokens + (sim.time - refilledAt))
                refilledAt = sim.time
                if tokens < 1 then
                    self.sendCodes[#self.sendCodes + 1] = 3
                    return 3
                end
                tokens = tokens - 1
                text = text:sub(1, 255) -- the game truncates silently
                -- The game delivers one sender's messages in the order they were sent.
                self.lastArrival = self.lastArrival or {}
                local function deliver(to)
                    local toSession = to.session
                    local at = math.max(sim.time + 0.1 + sim:random() * 0.3, (self.lastArrival[to] or 0) + 0.001)
                    self.lastArrival[to] = at
                    sim:schedule(at - sim.time, function()
                        if to.online and to.session == toSession and to.prefixes[prefix] then
                            to:fire("CHAT_MSG_ADDON", prefix, text, channel, entry.name, target or "")
                        end
                    end)
                end
                if channel == "GUILD" then
                    for _, other in pairs(world.clients) do
                        if other.online then
                            deliver(other)
                        end
                    end
                elseif channel == "WHISPER" then
                    local other = world.clients[target]
                    if not (other and other.online) then
                        self.sendCodes[#self.sendCodes + 1] = 12
                        return 12
                    end
                    deliver(other)
                else
                    return 4
                end
                self.sendCodes[#self.sendCodes + 1] = 0
                return 0
            end,
        }
        self.partyInvites = {}
        env.C_PartyInfo = { InviteUnit = function(name) self.partyInvites[#self.partyInvites + 1] = name end }
        self.sounds = {}
        env.PlaySound = function(kit) self.sounds[#self.sounds + 1] = kit end
        env.SOUNDKIT = { READY_CHECK = 8960 }
        env.UnitExists = function(unit) return unit == "target" and self.target ~= nil end
        env.UnitIsPlayer = function() return false end
        env.GetRealZoneText = function() return self.zone or "Нагорье Арати" end
        env.InCombatLockdown = function() return self.inCombat or false end
        env.IsInInstance = function() return self.instance ~= nil, self.instance or "none" end
        env.CreateFrame = function(_, _, parent)
            local frame = widget()
            frame.parent = parent
            self.frames[#self.frames + 1] = frame
            return frame
        end
        env.UIParent, env.Minimap, env.GameTooltip = widget(), widget(), widget()
        if self.noMinimap then
            env.Minimap = nil
        end
        env.UISpecialFrames, env.SlashCmdList = {}, {}
        env.RAID_CLASS_COLORS = { WARRIOR = { r = 0.78, g = 0.61, b = 0.43 } }
        env.TavernaDB = Sim.copy(self.saved.TavernaDB)
        env.TavernaCharDB = Sim.copy(self.saved.TavernaCharDB)

        self.ns = {}
        for _, path in ipairs(tocFiles("taverna.toc")) do
            local chunk = assert(loadfile(resolve(path)))
            setfenv(chunk, env)
            chunk("Taverna", self.ns)
        end
        if self.beforeLogin then
            self.beforeLogin(self.ns, self)
        end
        self:fire("ADDON_LOADED", "Taverna")
        self:fire("PLAYER_LOGIN")
        return self
    end

    function client:fire(event, ...)
        local frames = {}
        for i, frame in ipairs(self.frames) do
            frames[i] = frame
        end
        for _, frame in ipairs(frames) do
            if frame.events[event] and frame.scripts.OnEvent then
                frame.scripts.OnEvent(frame, event, ...)
            end
        end
    end

    function client:logout()
        assert(self.online)
        self:fire("PLAYER_LOGOUT")
        self.saved = { TavernaDB = Sim.copy(self.env.TavernaDB), TavernaCharDB = Sim.copy(self.env.TavernaCharDB) }
        self.online = false
        entry.online = false
    end

    function client:slash(text)
        self.env.SlashCmdList["TAVERNA"](text)
    end

    return client
end

return Wow
