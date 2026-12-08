local _, ns = ...

-- Transport port: addon messages on the GUILD and WHISPER channels.
-- Framing and pacing live in engine/link.lua; this file only talks to the game.
local Transport = {}
ns.Transport = Transport

Transport.PREFIX = "Taverna"

local rawSend = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
local rawRegister = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix

-- Result codes of SendAddonMessage as measured in Forever
-- (Enum.SendAddonMessageResult): 0 Success, 3 AddonMessageThrottle,
-- 8 ChannelThrottle, 11 AddOnMessageLockdown, 12 TargetOffline.
Transport.codes = {}       -- [result code] = how many times the game returned it
Transport.lastFailure = nil -- { code, channel, target, at }

local function sendRaw(text, channel, target)
    local ok, result = pcall(rawSend, Transport.PREFIX, text, channel, target)
    local code = ok and tostring(result) or "error"
    Transport.codes[code] = (Transport.codes[code] or 0) + 1
    if not ok or not (result == nil or result == true or result == 0) then
        Transport.lastFailure = { code = code, channel = channel, target = target, at = GetServerTime() }
    end
    if not ok then
        return "fail"
    end
    if result == nil or result == true or result == 0 then
        return "ok"
    end
    if result == 3 or result == 8 then
        return "throttle"
    end
    if result == 11 then
        return "retry"
    end
    return "fail"
end

local link = ns.Link.new({
    sendRaw = sendRaw,
    now = function() return GetTime() end,
    timer = ns.Ports.timer,
    log = ns.Ports.log,
})
Transport.link = link

Transport.port = {
    broadcast = function(bytes, prio)
        link:broadcast(bytes, prio)
    end,
    whisper = function(name, bytes, prio)
        link:whisper(name, bytes, prio)
    end,
    onMessage = function(fn)
        link:onMessage(fn)
    end,
}

function Transport.enable()
    if rawRegister then
        rawRegister(Transport.PREFIX)
    end
    ns:RegisterEvent("CHAT_MSG_ADDON", function(_, prefix, text, channel, sender)
        if prefix == Transport.PREFIX and (channel == "GUILD" or channel == "WHISPER") then
            local name = ns.NormalizeName(sender)
            ns.Roster.heard(name)
            link:receive(name, text, channel)
        end
    end)
end
