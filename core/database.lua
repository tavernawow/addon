local _, ns = ...

-- Defaults for SavedVariables. New keys added here are filled in
-- for existing users on the next load.
local defaults = {
    global = { -- TavernaDB (account-wide)
        debug = false,
    },
    char = { -- TavernaCharDB (per character)
    },
}

local function applyDefaults(target, source)
    for key, value in pairs(source) do
        if type(value) == "table" then
            if type(target[key]) ~= "table" then
                target[key] = {}
            end
            applyDefaults(target[key], value)
        elseif target[key] == nil then
            target[key] = value
        end
    end
    return target
end

function ns:InitDatabase()
    TavernaDB = applyDefaults(TavernaDB or {}, defaults.global)
    TavernaCharDB = applyDefaults(TavernaCharDB or {}, defaults.char)
    self.db = TavernaDB
    self.chardb = TavernaCharDB
end
