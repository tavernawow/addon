-- Minimal test runner (no external dependencies). Usage, from the repo root:
--   luajit spec/run.lua            run every spec
--   luajit spec/run.lua store      run specs whose file name contains "store"

package.path = "./?.lua;" .. package.path

local SPECS = {
    "spec/store_spec.lua", "spec/link_spec.lua", "spec/net_spec.lua", "spec/sync_spec.lua",
    "spec/converge_spec.lua", "spec/online_spec.lua", "spec/notes_spec.lua", "spec/lfg_spec.lua", "spec/game_spec.lua",
}

local passed, failed = 0, {}
local current = ""

function test(name, fn)
    local ok, err = xpcall(fn, function(e) return debug.traceback(tostring(e), 2) end)
    if ok then
        passed = passed + 1
    else
        failed[#failed + 1] = current .. " :: " .. name .. "\n" .. err
    end
end

local function show(v)
    if type(v) == "string" then
        return string.format("%q", v)
    end
    return tostring(v)
end

function eq(actual, expected, message)
    if actual ~= expected then
        error((message and (message .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
    end
end

function ok(value, message)
    if not value then
        error(message or "expected a truthy value", 2)
    end
end

local filter = arg[1]
for _, path in ipairs(SPECS) do
    if not filter or path:find(filter, 1, true) then
        current = path
        local chunk, err = loadfile(path)
        if chunk then
            local loaded, loadErr = pcall(chunk)
            if not loaded then
                failed[#failed + 1] = path .. " :: (load)\n" .. tostring(loadErr)
            end
        else
            failed[#failed + 1] = path .. " :: (syntax)\n" .. tostring(err)
        end
    end
end

for _, message in ipairs(failed) do
    print("FAIL " .. message .. "\n")
end
print(string.format("%d passed, %d failed", passed, #failed))
os.exit(#failed == 0 and 0 or 1)
