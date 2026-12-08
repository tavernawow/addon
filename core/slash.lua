local _, ns = ...
local L = ns.L

-- Subcommands: ns.commands.name = function(args) end
ns.commands = {}

function ns.commands.version()
    ns:Print(ns.version)
end

function ns.commands.debug()
    ns.db.debug = not ns.db.debug
    ns:Print(ns.db.debug and L["DEBUG_ON"] or L["DEBUG_OFF"])
end

local function printHelp()
    ns:Print(L["HELP_HEADER"])
    ns:Print(L["HELP_SHOW"])
    ns:Print(L["HELP_ICON"])
    ns:Print(L["HELP_LFG"])
    ns:Print(L["HELP_JOIN"])
    ns:Print(L["HELP_NET"])
    ns:Print(L["HELP_DIAG"])
    ns:Print(L["HELP_NOTE"])
    ns:Print(L["HELP_SHOUT"])
    ns:Print(L["HELP_NOTES"])
    ns:Print(L["HELP_VERSION"])
    ns:Print(L["HELP_DEBUG"])
end

SLASH_TAVERNA1 = "/taverna"
SLASH_TAVERNA2 = "/tav"

SlashCmdList["TAVERNA"] = function(msg)
    local command, args = strsplit(" ", strtrim(msg or ""), 2)
    command = strlower(command or "")

    if command == "" and ns.commands.show then
        ns.commands.show() -- a bare /taverna opens the window
        return
    end
    if command == "" or command == "help" then
        printHelp()
        return
    end

    local handler = ns.commands[command]
    if handler then
        handler(args)
    else
        ns:Print(L["UNKNOWN_COMMAND"]:format(command))
        printHelp()
    end
end
