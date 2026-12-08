local _, ns = ...
local Lfg = ns.Lfg

-- Game-side ports of the gatherings module: inviting and the current zone.

local rawInvite = (C_PartyInfo and C_PartyInfo.InviteUnit) or InviteUnit

Lfg.party = {
    invite = function(name)
        if rawInvite then
            rawInvite(name)
        end
    end,
}

Lfg.place = {
    zone = function()
        local zone = GetRealZoneText and GetRealZoneText()
        if zone and zone ~= "" then
            return zone
        end
        return nil
    end,
    -- Name of the creature the player has targeted, to prefill a call.
    target = function()
        if UnitExists and UnitExists("target") and not (UnitIsPlayer and UnitIsPlayer("target")) then
            local name = UnitName("target")
            if name and name ~= "" then
                return name
            end
        end
        return nil
    end,
}

-- The sound of the retail "your group is ready" window, where the client has it.
function Lfg.alert()
    if not PlaySound then
        return
    end
    local kit = SOUNDKIT and (SOUNDKIT.READY_CHECK or SOUNDKIT.LFG_ROLE_CHECK)
    if not (kit and pcall(PlaySound, kit, "Master")) then
        pcall(PlaySound, "ReadyCheck")
    end
end

-- Notifications wait while the player is fighting or inside an instance.
function Lfg.busy()
    if InCombatLockdown and InCombatLockdown() then
        return true
    end
    if IsInInstance then
        local inside, kind = IsInInstance()
        if inside and (kind == "party" or kind == "raid") then
            return true
        end
    end
    return false
end
