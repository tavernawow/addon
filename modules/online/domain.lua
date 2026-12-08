local _, ns = ...

-- Who is online in the guild. A local module: it reads the roster port and
-- keeps no replicated state. Pure Lua, no WoW API.
local Online = ns.kernel:module("online")
ns.Online = Online

function Online:init(ctx)
    self.ctx = ctx
end

function Online:enable()
    local ctx = self.ctx
    ctx.roster.onChange(function()
        ctx.events:emit("online.changed")
    end)
    ctx.net:subscribe(function(change)
        if change.kind == "peers" or change.kind == "state" then
            ctx.events:emit("online.changed")
        end
    end)
end

-- { online = n, total = n, withAddon = n, list = { { name, level, class, ... } } }
function Online:summary()
    local ctx = self.ctx
    local me = ctx.roster.self()
    local hasAddon = { [me or ""] = true }
    for _, name in ipairs(ctx.net:peers()) do
        hasAddon[name] = true
    end
    local members = ctx.roster.members()
    local list, withAddon = {}, 0
    for _, name in ipairs(members) do
        if ctx.roster.isOnline(name) then
            local info = (ctx.roster.info and ctx.roster.info(name)) or {}
            local addon = hasAddon[name] or false
            if addon then
                withAddon = withAddon + 1
            end
            list[#list + 1] = {
                name = name,
                level = info.level,
                class = info.class,
                classFile = info.classFile,
                zone = info.zone,
                rankName = info.rankName,
                addon = addon,
                isSelf = name == me,
            }
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return { online = #list, total = #members, withAddon = withAddon, list = list }
end
