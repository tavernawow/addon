local addonName, ns = ...
local L = ns.L

-- Entry point: wires the addon lifecycle to game events.

local function onAddonLoaded(event, loadedName)
    if loadedName ~= addonName then
        return
    end
    ns:UnregisterEvent(event, onAddonLoaded)

    ns:InitDatabase()
    ns:CallModules("OnInitialize")
end

local function onPlayerLogin()
    ns:CallModules("OnEnable")
    ns:Print("v" .. ns.version, L["LOADED"])
end

ns:RegisterEvent("ADDON_LOADED", onAddonLoaded)
ns:RegisterEvent("PLAYER_LOGIN", onPlayerLogin)
