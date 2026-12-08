local _, ns = ...
local L = ns.L
local Notes = ns.Notes
local Shell = ns.Shell

-- Chat commands and a tab for the debug notes module.

local function explain(reason)
    return L["NOTE_FAIL_" .. tostring(reason)]
end

local function describe(note)
    local marks = {}
    if note.live then
        marks[#marks + 1] = L["NOTE_MARK_LIVE"]
    end
    if note.unconfirmed then
        marks[#marks + 1] = L["NOTE_MARK_UNCONFIRMED"]
    end
    if note.away then
        marks[#marks + 1] = L["NOTE_MARK_AWAY"]
    end
    local suffix = #marks > 0 and (" |cffaaaaaa[" .. table.concat(marks, ", ") .. "]|r") or ""
    return "|cffffd100" .. note.author .. "|r: " .. note.text .. suffix
end

local function add(text, live)
    if not ns.Network.started then
        ns:Print(L["NET_LOADING"])
        return
    end
    text = text and strtrim(text) or ""
    if text == "" then
        ns:Print(live and L["HELP_SHOUT"] or L["HELP_NOTE"])
        return
    end
    local _, reason = Notes:add(text, live)
    if reason then
        ns:Print(L["NOTE_FAIL"]:format(explain(reason)))
    else
        ns:Print(live and L["NOTE_SENT_LIVE"] or L["NOTE_SENT"])
    end
end

function ns.commands.note(args)
    add(args, false)
end

function ns.commands.shout(args)
    add(args, true)
end

function ns.commands.notes(args)
    if not ns.Network.started then
        ns:Print(L["NET_LOADING"])
        return
    end
    if args and strtrim(args) == "clear" then
        ns:Print(L["NOTES_CLEARED"]:format(Notes:clear()))
        return
    end
    local list = Notes:list()
    ns:Print(L["NOTES_HEADER"]:format(#list))
    for _, note in ipairs(list) do
        ns:Print("  " .. describe(note))
    end
end

Shell:AddTab("notes", L["TAB_NOTES"], function(page)
    local header = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    header:SetPoint("TOPLEFT", page, "TOPLEFT", 4, 0)
    header:SetText(L["NOTES_HINT"])
    local list = Shell:CreateList(page, -24)
    return function()
        local rows = {}
        if ns.Network.started then
            for _, note in ipairs(Notes:list()) do
                rows[#rows + 1] = { left = describe(note), right = "" }
            end
        end
        list:SetRows(rows)
    end
end)

-- Say in chat what arrives from others, so replication is visible as it happens.
ns.Network:OnChange(function(started)
    if started.kind ~= "started" then
        return
    end
    Notes.ctx.events:on("notes.changed", function(change, live)
        Shell:Refresh()
        if change.source == "local" or change.source == "gc" then
            return
        end
        local rec = change.rec
        if change.kind == "put" then
            local how = change.source == "sync" and L["NOTE_VIA_RELAY"] or L["NOTE_VIA_AUTHOR"]
            local kind = live and L["NOTE_KIND_LIVE"] or L["NOTE_KIND_DURABLE"]
            ns:Print(L["NOTE_RECEIVED"]:format(kind, rec.author, rec.data.text, how))
        elseif change.kind == "recovered" then
            ns:Print(L["NOTE_RECOVERED"]:format(rec.data.text))
        elseif change.kind == "confirm" then
            ns:Print(L["NOTE_CONFIRMED"]:format(rec.author, rec.data.text))
        elseif change.kind == "delete" then
            ns:Print(L["NOTE_DELETED"]:format(rec.author))
        elseif change.kind == "expire" and change.source == "drop" then
            ns:Print(L["NOTE_DROPPED"]:format(rec.author))
        end
    end)
end)
