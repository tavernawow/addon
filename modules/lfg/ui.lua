local _, ns = ...
local L = ns.L
local Lfg = ns.Lfg
local Shell = ns.Shell

-- "Gatherings" tab, the create form, the "I'm in / No" popup and chat commands.

local POPUP_SECONDS = 60

local function reasonText(reason)
    return L["LFG_FAIL_" .. tostring(reason)]
end

---------------------------------------------------------------------------
-- Tab: one line to call the guild, and the list of calls
---------------------------------------------------------------------------

local input
local prefilledFor = -1

local function submit()
    local id, reason = Lfg:create({ target = strtrim(input:GetText() or "") })
    if not id then
        ns:Print(L["LFG_NOT_CREATED"]:format(reasonText(reason)))
        return
    end
    input:SetText("")
    input:ClearFocus()
    Shell:Refresh()
end

local function rowsFor(g)
    local rows = {}
    local action
    if g.mine then
        action = { text = L["LFG_CLOSE"], onClick = function() Lfg:close(g.id) end }
    elseif g.joined then
        action = { text = L["LFG_LEAVE"], onClick = function() Lfg:leave(g.id) end }
    else
        action = { text = L["LFG_JOIN"], onClick = function()
            local _, reason = Lfg:join(g.id)
            if reason then
                ns:Print(L["LFG_NOT_JOINED"]:format(reasonText(reason)))
            else
                ns:Print(L["LFG_JOINED"]:format(g.target))
            end
        end }
    end
    rows[#rows + 1] = { left = "|cffffd100" .. g.target .. "|r", button = action }
    local minutes = math.max(0, math.floor((g.expiresAt - ns.Ports.clock.now()) / 60))
    local who = g.mine and L["LFG_YOU"] or g.author
    local details = who .. (g.zone and (" · " .. g.zone) or "") .. " · " .. L["LFG_ANSWERS"]:format(#g.members, minutes)
    rows[#rows + 1] = { left = "   |cffaaaaaa" .. details .. "|r" }
    if g.mine then
        for _, member in ipairs(g.members) do
            local mark = member.invited and (" |cff55ff55" .. L["LFG_INVITED"] .. "|r") or ""
            rows[#rows + 1] = {
                left = "      " .. member.name .. mark,
                -- Normally everyone is invited automatically; the button is
                -- there for when that did not happen.
                button = (not member.invited) and { text = L["LFG_INVITE"], onClick = function()
                    Lfg:invite(g.id, member.name)
                end } or nil,
            }
        end
    end
    return rows
end

Shell:AddTab("lfg", L["TAB_LFG"], function(page)
    input = Shell:CreateInput(page, 270)
    input:SetPoint("TOPLEFT", page, "TOPLEFT", 6, -2)
    input:SetScript("OnEnterPressed", submit)
    local call = Shell:CreateButton(page, L["LFG_CALL"], 100, submit)
    call:SetPoint("TOPLEFT", page, "TOPLEFT", 288, 0)
    local hint = page:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("TOPLEFT", page, "TOPLEFT", 4, -28)
    local caption = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    caption:SetPoint("TOPLEFT", page, "TOPLEFT", 4, -52)
    local list = Shell:CreateActionList(page, -72)

    return function()
        if not ns.Network.started then
            hint:SetText(L["NET_LOADING"])
            return
        end
        local blocked = Lfg:blocked()
        if blocked then
            hint:SetText("|cffff6050" .. L["LFG_BLOCKED"]:format(reasonText(blocked)) .. "|r")
        else
            hint:SetText(L["LFG_HINT"]:format(Lfg.place.zone() or "?"))
        end
        -- Once per opening of the window: offer the targeted creature's name.
        if prefilledFor ~= Shell.openCount then
            prefilledFor = Shell.openCount
            local target = Lfg.place.target()
            if target and (input:GetText() or "") == "" then
                input:SetText(target)
            end
        end
        local rows = {}
        local gatherings = Lfg:list()
        for _, g in ipairs(gatherings) do
            for _, row in ipairs(rowsFor(g)) do
                rows[#rows + 1] = row
            end
        end
        caption:SetText(#gatherings > 0 and L["LFG_LIST_TITLE"] or ("|cffaaaaaa" .. L["LFG_EMPTY"] .. "|r"))
        list:SetRows(rows)
    end
end)

Shell:AddStatusSource(function()
    if not ns.Network.started then
        return nil
    end
    local n = #Lfg:list()
    return n > 0 and L["LFG_STATUS"]:format(n) or nil
end)

-- The launcher shows how many gatherings of others still await an answer.
Shell:AddBadgeSource(function()
    if not ns.Network.started then
        return 0
    end
    local n = 0
    for _, g in ipairs(Lfg:list()) do
        if not g.mine and not g.joined and not g.dismissed then
            n = n + 1
        end
    end
    return n
end)

---------------------------------------------------------------------------
-- The call window: centre of the screen, with a sound and a countdown,
-- modelled on the retail "your group is ready" dialog.
---------------------------------------------------------------------------

local popup
local queue = {}   -- ids waiting to be shown
local current      -- id on screen
local shownAt = 0

local function buildPopup()
    local frame = CreateFrame("Frame", "TavernaLfgPopup", UIParent)
    frame:SetWidth(380)
    frame:SetHeight(190)
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
    frame:SetFrameStrata("DIALOG")
    Shell:Fill(frame, 0.04, 0.04, 0.06, 0.96)
    frame:EnableMouse(true)
    frame:Hide()

    local function line(font, y)
        local text = frame:CreateFontString(nil, "OVERLAY", font)
        text:SetPoint("TOP", frame, "TOP", 0, y)
        text:SetWidth(350)
        return text
    end
    local title = line("GameFontNormalLarge", -14)
    title:SetText(L["LFG_POPUP_HEADER"])
    local target = line("GameFontHighlightLarge", -48)
    local zone = line("GameFontNormal", -92)
    local from = line("GameFontHighlightSmall", -112)
    local timer = line("GameFontDisableSmall", -168)

    local function answer(accept)
        return function()
            local id = current
            current = nil
            frame:Hide()
            if not id then
                return
            end
            if accept then
                local _, reason = Lfg:join(id)
                if reason then
                    ns:Print(L["LFG_NOT_JOINED"]:format(reasonText(reason)))
                else
                    ns:Print(L["LFG_WAIT_INVITE"])
                end
            else
                Lfg:dismiss(id)
            end
            Shell:Refresh()
        end
    end
    local yes = Shell:CreateButton(frame, L["LFG_JOIN"], 130, answer(true))
    yes:SetHeight(28)
    yes:SetPoint("BOTTOMRIGHT", frame, "BOTTOM", -8, 30)
    local no = Shell:CreateButton(frame, L["LFG_NO"], 130, answer(false))
    no:SetHeight(28)
    no:SetPoint("BOTTOMLEFT", frame, "BOTTOM", 8, 30)
    popup = { frame = frame, target = target, zone = zone, from = from, timer = timer }
end

-- Called every second: keep the countdown going, take the window down when
-- its gathering is gone or time is up, and show the next call once the
-- player is free (not fighting, not in a dungeon).
local function pumpPopup()
    if current then
        local g = Lfg:get(current)
        local left = POPUP_SECONDS - (GetTime() - shownAt)
        if not g or g.joined or g.dismissed or left <= 0 then
            current = nil
            popup.frame:Hide()
        else
            popup.timer:SetText(L["LFG_POPUP_TIMER"]:format(math.floor(left / 60), math.floor(left % 60)))
        end
    end
    if current or #queue == 0 or Lfg.busy() then
        return
    end
    while #queue > 0 do
        local id = table.remove(queue, 1)
        local g = Lfg:get(id)
        if g and not g.joined and not g.dismissed and not g.away then
            if not popup then
                buildPopup()
            end
            current, shownAt = id, GetTime()
            popup.target:SetText(g.target)
            popup.zone:SetText(g.zone or "")
            popup.from:SetText(L["LFG_POPUP_FROM"]:format(g.author))
            popup.timer:SetText(L["LFG_POPUP_TIMER"]:format(math.floor(POPUP_SECONDS / 60), POPUP_SECONDS % 60))
            popup.frame:Show()
            Lfg.alert()
            return
        end
    end
end

ns.Network:OnChange(function(change)
    if change.kind ~= "started" then
        return
    end
    local events = Lfg.ctx.events
    events:on("lfg.changed", function()
        Shell:Refresh()
    end)
    events:on("lfg.invite", function(id)
        local g = Lfg:get(id)
        if g then
            -- The chat line stays as a trace if the window is missed or postponed.
            ns:Print(L["LFG_CHAT"]:format(g.author, g.target, g.zone and (" (" .. g.zone .. ")") or ""))
        end
        queue[#queue + 1] = id
        pumpPopup()
    end)
    events:on("lfg.closed", function()
        pumpPopup()
    end)
    ns.Ports.timer.every(1, pumpPopup)
end)

---------------------------------------------------------------------------
-- Chat commands: a way to do everything without the window
---------------------------------------------------------------------------

local function printList()
    local list = Lfg:list()
    if #list == 0 then
        ns:Print(L["LFG_EMPTY"])
        return
    end
    for i, g in ipairs(list) do
        local names = {}
        for _, member in ipairs(g.members) do
            names[#names + 1] = member.name
        end
        ns:Print(("%d. %s — %s%s"):format(i, g.author, g.target, g.zone and (" (" .. g.zone .. ")") or ""))
        if #names > 0 then
            ns:Print("    " .. L["LFG_ANSWERED"]:format(table.concat(names, ", ")))
        end
    end
end

local function byNumber(text)
    return Lfg:list()[tonumber(text or "") or 0]
end

-- /tav lfg                     list
-- /tav lfg <text>             call the guild from the current zone
-- /tav lfg close               close own gatherings
function ns.commands.lfg(args)
    if not ns.Network.started then
        ns:Print(L["NET_LOADING"])
        return
    end
    args = args and strtrim(args) or ""
    if args == "" then
        printList()
        return
    end
    if args == "close" then
        for _, g in ipairs(Lfg:list()) do
            if g.mine then
                Lfg:close(g.id)
            end
        end
        ns:Print(L["LFG_CLOSED"])
        return
    end
    local id, reason = Lfg:create({ target = args })
    if id then
        ns:Print(L["LFG_CREATED"])
    else
        ns:Print(L["LFG_NOT_CREATED"]:format(reasonText(reason)))
    end
end

-- /tav join <number from /tav lfg>
function ns.commands.join(args)
    if not ns.Network.started then
        ns:Print(L["NET_LOADING"])
        return
    end
    local g = byNumber(args) or Lfg:list()[1]
    if not g then
        ns:Print(L["LFG_EMPTY"])
        return
    end
    local _, reason = Lfg:join(g.id)
    ns:Print(reason and L["LFG_NOT_JOINED"]:format(reasonText(reason)) or L["LFG_JOINED"]:format(g.target))
end
