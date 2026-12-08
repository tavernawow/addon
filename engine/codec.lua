local _, ns = ...

-- Compact, dependency-free serializer for protocol messages.
--   T / F            booleans
--   i<digits>;       integer          n<repr>;   other numbers
--   s<len>:<bytes>   string (NUL bytes are stripped: the chat channel forbids them)
--   [ v v v ]        array            { k v k v }   any other table
local Codec = {}
ns.Codec = Codec

local MAX_DEPTH = 12

local function encode(value, out, depth)
    local kind = type(value)
    if kind == "boolean" then
        out[#out + 1] = value and "T" or "F"
    elseif kind == "number" then
        if value == math.floor(value) and value > -9e15 and value < 9e15 then
            -- "%.0f" rather than "%d": the latter is 32-bit on some platforms.
            out[#out + 1] = "i" .. string.format("%.0f", value) .. ";"
        else
            out[#out + 1] = "n" .. string.format("%.17g", value) .. ";"
        end
    elseif kind == "string" then
        local clean = value:gsub("%z", "")
        out[#out + 1] = "s" .. #clean .. ":" .. clean
    elseif kind == "table" then
        if depth >= MAX_DEPTH then
            error("table nested too deep")
        end
        local n, count = #value, 0
        for _ in pairs(value) do
            count = count + 1
        end
        if n > 0 and count == n then
            out[#out + 1] = "["
            for i = 1, n do
                encode(value[i], out, depth + 1)
            end
            out[#out + 1] = "]"
        else
            local keys = {}
            for k in pairs(value) do
                keys[#keys + 1] = k
            end
            table.sort(keys, function(a, b)
                if type(a) == type(b) then
                    return a < b
                end
                return type(a) < type(b)
            end)
            out[#out + 1] = "{"
            for _, k in ipairs(keys) do
                encode(k, out, depth + 1)
                encode(value[k], out, depth + 1)
            end
            out[#out + 1] = "}"
        end
    else
        error("cannot encode a " .. kind)
    end
end

function Codec.encode(value)
    local out = {}
    encode(value, out, 0)
    return table.concat(out)
end

local decode

local function decodeNumber(text, pos)
    local stop = text:find(";", pos, true)
    if not stop then
        error("unterminated number")
    end
    local number = tonumber(text:sub(pos, stop - 1))
    if not number then
        error("bad number")
    end
    return number, stop + 1
end

decode = function(text, pos, depth)
    if depth > MAX_DEPTH then
        error("nested too deep")
    end
    local tag = text:sub(pos, pos)
    if tag == "T" then
        return true, pos + 1
    elseif tag == "F" then
        return false, pos + 1
    elseif tag == "i" or tag == "n" then
        return decodeNumber(text, pos + 1)
    elseif tag == "s" then
        local colon = text:find(":", pos, true)
        local length = colon and tonumber(text:sub(pos + 1, colon - 1))
        if not length or length < 0 or length ~= math.floor(length) or colon + length > #text then
            error("bad string")
        end
        return text:sub(colon + 1, colon + length), colon + length + 1
    elseif tag == "[" then
        local list = {}
        pos = pos + 1
        while text:sub(pos, pos) ~= "]" do
            if pos > #text then
                error("unterminated array")
            end
            list[#list + 1], pos = decode(text, pos, depth + 1)
        end
        return list, pos + 1
    elseif tag == "{" then
        local map = {}
        pos = pos + 1
        while text:sub(pos, pos) ~= "}" do
            if pos > #text then
                error("unterminated table")
            end
            local key, value
            key, pos = decode(text, pos, depth + 1)
            value, pos = decode(text, pos, depth + 1)
            if type(key) == "table" then
                error("bad key")
            end
            map[key] = value
        end
        return map, pos + 1
    end
    error("unknown tag")
end

-- Returns the decoded value, or nil for anything malformed.
function Codec.decode(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local ok, value, pos = pcall(decode, text, 1, 0)
    if not ok or pos ~= #text + 1 then
        return nil
    end
    return value
end
