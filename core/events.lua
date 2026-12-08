local _, ns = ...

-- Minimal event bus on top of a single hidden frame.
--   ns:RegisterEvent("PLAYER_TARGET_CHANGED", function(event, ...) end)
local frame = CreateFrame("Frame")
local handlers = {}

function ns:RegisterEvent(event, handler)
    if not handlers[event] then
        handlers[event] = {}
        frame:RegisterEvent(event)
    end
    table.insert(handlers[event], handler)
end

function ns:UnregisterEvent(event, handler)
    local list = handlers[event]
    if not list then
        return
    end
    for i = #list, 1, -1 do
        if list[i] == handler then
            table.remove(list, i)
        end
    end
    if #list == 0 then
        handlers[event] = nil
        frame:UnregisterEvent(event)
    end
end

frame:SetScript("OnEvent", function(_, event, ...)
    local list = handlers[event]
    if not list then
        return
    end
    -- Iterate over a copy: handlers may unregister themselves while running.
    for _, handler in ipairs({ unpack(list) }) do
        handler(event, ...)
    end
end)
