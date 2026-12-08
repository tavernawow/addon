local Sim = require("spec.support.sim")

local function guild()
    local sim = Sim.new()
    local function setup(kernel, node)
        node.online_ = sim:loadModule(kernel, "modules/online/domain.lua").Online
    end
    local anton = sim:node("Anton Ivanov", 1, setup)
    local vasya = sim:node("Vasya Petrov", 5, setup)
    sim:addMember("Olga Smirnova", 5)   -- online, plays without the addon
    sim:addMember("Petr Sidorov", 5)    -- offline
    sim.members["Olga Smirnova"].online = true
    sim.members["Olga Smirnova"].level = 42
    sim.members["Olga Smirnova"].zone = "Arathi"
    return sim, anton, vasya
end

test("online module counts the roster and marks who runs the addon", function()
    local sim, anton, vasya = guild()
    anton:login()
    local alone = anton.online_:summary()
    eq(alone.online, 2)
    eq(alone.total, 4)
    eq(alone.withAddon, 1, "only the player himself")

    vasya:login()
    sim:run(20)
    local s = anton.online_:summary()
    eq(s.online, 3)
    eq(s.withAddon, 2)
    eq(s.list[1].name, "Anton Ivanov")
    eq(s.list[1].isSelf, true)
    eq(s.list[2].name, "Olga Smirnova")
    eq(s.list[2].addon, false)
    eq(s.list[2].level, 42)
    eq(s.list[2].zone, "Arathi")
    eq(s.list[3].addon, true)
end)

test("online module works with no network at all and announces changes", function()
    local sim, anton, vasya = guild()
    anton:login()
    local fired = 0
    anton.online_.ctx.events:on("online.changed", function() fired = fired + 1 end)
    sim:run(300)
    eq(anton:state(), "alone")
    eq(anton.online_:summary().online, 2, "a local module is never blocked")
    vasya:login()
    sim:run(20)
    ok(fired >= 2, "roster and peer changes are announced")
    vasya:logout()
    sim:run(1)
    eq(anton.online_:summary().online, 2)
end)
