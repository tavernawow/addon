local addonName, ns = ...

-- Shared addon namespace. Every file receives it as the second vararg:
--   local addonName, ns = ...
ns.name = addonName

local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
ns.version = getMetadata(addonName, "Version") or "dev"

local PREFIX = "|cffd9a441" .. addonName .. "|r: "

function ns:Print(...)
    print(PREFIX .. strjoin(" ", tostringall(...)))
end

function ns:Debug(...)
    if TavernaDB and TavernaDB.debug then
        print(PREFIX .. "|cff888888" .. strjoin(" ", tostringall(...)) .. "|r")
    end
end

-- Modules register themselves here and get lifecycle callbacks:
--   module:OnInitialize() - after SavedVariables are loaded (ADDON_LOADED)
--   module:OnEnable()     - when the player enters the world (PLAYER_LOGIN)
ns.modules = {}

function ns:NewModule(name)
    local module = { name = name }
    self.modules[#self.modules + 1] = module
    self[name] = module
    return module
end

function ns:CallModules(method)
    for _, module in ipairs(self.modules) do
        if module[method] then
            module[method](module)
        end
    end
end
