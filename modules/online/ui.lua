local _, ns = ...
local L = ns.L
local Online = ns.Online
local Shell = ns.Shell

-- "Online" tab: the guild roster filtered to who is in the game right now.

local function color(row)
    local c = RAID_CLASS_COLORS and row.classFile and RAID_CLASS_COLORS[row.classFile]
    if c then
        return string.format("|cff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
    end
    return "|cffffffff"
end

Shell:AddTab("online", L["TAB_ONLINE"], function(page)
    local header = page:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    header:SetPoint("TOPLEFT", page, "TOPLEFT", 4, 0)
    local list = Shell:CreateList(page, -24)

    local function refresh()
        if not ns.Network.started then
            header:SetText(L["ONLINE_WAITING"])
            list:SetRows({})
            return
        end
        local summary = Online:summary()
        header:SetText(L["ONLINE_HEADER"]:format(summary.online, summary.total, summary.withAddon))
        local rows = {}
        for _, row in ipairs(summary.list) do
            local mark = row.addon and " |cff55ff55+|r" or ""
            local level = row.level and (" |cffaaaaaa" .. row.level .. "|r") or ""
            rows[#rows + 1] = {
                left = color(row) .. row.name .. "|r" .. level .. mark,
                right = row.zone or "",
            }
        end
        list:SetRows(rows)
    end

    return refresh
end)

Shell:AddStatusSource(function()
    if not ns.Network.started then
        return nil
    end
    local summary = Online:summary()
    return L["ONLINE_STATUS"]:format(summary.online, summary.total)
end)

-- The domain announces roster and peer changes; redraw when they happen.
ns.Network:OnChange(function(change)
    if change.kind == "started" then
        Online.ctx.events:on("online.changed", function()
            Shell:Refresh()
        end)
    end
end)
