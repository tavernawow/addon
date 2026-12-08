local _, ns = ...

-- Pure-Lua helpers shared by the engine. No WoW API in this directory.
local Util = {}
ns.Util = Util

local MOD = 4294967296 -- 2^32; doubles keep every intermediate value exact

-- String hash (djb2 variant). Lua 5.1 has no bit operators, so hashes are
-- combined with addition modulo 2^32 instead of XOR: still order-independent.
function Util.hash(str)
    local h = 5381
    for i = 1, #str do
        h = (h * 33 + str:byte(i)) % MOD
    end
    return h
end

function Util.combine(a, b)
    return (a + b) % MOD
end

function Util.copy(value)
    if type(value) ~= "table" then
        return value
    end
    local result = {}
    for k, v in pairs(value) do
        result[k] = Util.copy(v)
    end
    return result
end

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

function Util.base36(n)
    n = math.floor(n)
    if n <= 0 then
        return "0"
    end
    local out = ""
    while n > 0 do
        local d = n % 36
        out = DIGITS:sub(d + 1, d + 1) .. out
        n = (n - d) / 36
    end
    return out
end

-- True when version string a ("1.2.10") is newer than b ("1.2.9").
function Util.versionNewer(a, b)
    local function parts(v)
        local list = {}
        for num in tostring(v or ""):gmatch("%d+") do
            list[#list + 1] = tonumber(num)
        end
        return list
    end
    local pa, pb = parts(a), parts(b)
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then
            return x > y
        end
    end
    return false
end

-- Tiny observer list. Listener errors are reported, not propagated, so one
-- broken subscriber cannot stall replication.
function Util.emitter(onError)
    local listeners = {}
    local emitter = {}

    function emitter.subscribe(fn)
        listeners[#listeners + 1] = fn
        return function()
            for i = #listeners, 1, -1 do
                if listeners[i] == fn then
                    table.remove(listeners, i)
                end
            end
        end
    end

    function emitter.emit(...)
        local snapshot = {}
        for i = 1, #listeners do
            snapshot[i] = listeners[i]
        end
        for i = 1, #snapshot do
            local ok, err = pcall(snapshot[i], ...)
            if not ok and onError then
                onError(err)
            end
        end
    end

    return emitter
end
