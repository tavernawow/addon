local _, ns = ...

-- Roster port on top of the guild roster API.
-- In Forever a character name is "First Last" and UnitName("player") returns
-- only the first part, so the player's own name is found by GUID.
local Roster = { members = {}, order = {}, selfName = nil, listeners = {}, loaded = false, seenAt = {} }
ns.Roster = Roster

-- The game refreshes online status only on request, so the cached roster can
-- lag by many seconds. A fresh addon message is better evidence: its sender
-- counts as online for this long whatever the cache says.
Roster.SEEN_GRACE = 30

local function isOnline(name)
    local m = Roster.members[name]
    if not m then
        return false
    end
    if m.online then
        return true
    end
    local seen = Roster.seenAt[name]
    return seen ~= nil and GetTime() - seen < Roster.SEEN_GRACE
end

function Roster.request()
    if C_GuildInfo and C_GuildInfo.GuildRoster then
        C_GuildInfo.GuildRoster()
    elseif GuildRoster then
        GuildRoster()
    end
end

local function signature(members)
    local parts = {}
    for name, m in pairs(members) do
        parts[#parts + 1] = name .. (isOnline(name) and "+" or "-") .. tostring(m.rank)
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

-- Re-read the roster from the game. Returns true when something relevant
-- (membership, online status, rank) changed.
function Roster.refresh()
    local total = GetNumGuildMembers and GetNumGuildMembers() or 0
    if not total or total == 0 then
        return false
    end
    local myGuid = UnitGUID and UnitGUID("player")
    local members, order = {}, {}
    for i = 1, total do
        local name, rankName, rankIndex, level, classDisplay, zone, _, _, online, _, classFile, _, _, _, _, _, guid =
            GetGuildRosterInfo(i)
        if name then
            name = ns.NormalizeName(name)
            members[name] = {
                name = name,
                rank = rankIndex,
                rankName = rankName,
                level = level,
                class = classDisplay,
                classFile = classFile,
                zone = zone,
                online = online and true or false,
                guid = guid,
            }
            order[#order + 1] = name
            if myGuid and guid == myGuid then
                Roster.selfName = name
            end
        end
    end
    if not Roster.selfName and GetUnitName then
        -- Fallback for clients whose roster carries no GUIDs.
        local full = ns.NormalizeName(GetUnitName("player", true))
        if full and members[full] then
            Roster.selfName = full
        end
    end
    table.sort(order)
    local before = signature(Roster.members)
    Roster.members, Roster.order, Roster.loaded = members, order, true
    local changed = signature(members) ~= before
    if changed then
        for _, fn in ipairs(Roster.listeners) do
            fn()
        end
    end
    return changed
end

-- Called for every incoming addon message.
function Roster.heard(name)
    local known = Roster.members[name]
    local wasOnline = isOnline(name)
    Roster.seenAt[name] = GetTime()
    if not known then
        Roster.request() -- somebody who joined the guild after our last refresh
    elseif not wasOnline then
        for _, fn in ipairs(Roster.listeners) do
            fn()
        end
        Roster.request()
    end
end

Roster.port = {
    self = function()
        return Roster.selfName
    end,
    isMember = function(name)
        return Roster.members[name] ~= nil
    end,
    isOnline = isOnline,
    rank = function(name)
        local m = Roster.members[name]
        return m and m.rank
    end,
    members = function()
        return Roster.order
    end,
    info = function(name)
        return Roster.members[name]
    end,
    onChange = function(fn)
        Roster.listeners[#Roster.listeners + 1] = fn
    end,
}
