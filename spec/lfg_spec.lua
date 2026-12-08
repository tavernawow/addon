local Sim = require("spec.support.sim")

local function guild(opts)
    local sim = Sim.new(opts)
    local function setup(kernel, node)
        local lfg = sim:loadModule(kernel, "modules/lfg/domain.lua").Lfg
        node.lfg = lfg
        node.invites, node.partyInvites, node.closed = {}, {}, {}
        lfg.party = { invite = function(name) node.partyInvites[#node.partyInvites + 1] = name end }
        lfg.place = { zone = function() return node.zone end }
        local init = lfg.init
        function lfg:init(ctx)
            init(self, ctx)
            ctx.events:on("lfg.invite", function(id) node.invites[#node.invites + 1] = id end)
            ctx.events:on("lfg.closed", function(id) node.closed[#node.closed + 1] = id end)
        end
    end
    local anton = sim:node("Anton Ivanov", 1, setup)
    local vasya = sim:node("Vasya Petrov", 5, setup)
    local olga = sim:node("Olga Smirnova", 5, setup)
    return sim, anton, vasya, olga
end

local function all(sim, ...)
    for _, node in ipairs({ ... }) do
        node:login()
    end
    sim:run(20)
end

test("lfg: the Fozruk scenario from start to finish", function()
    local sim, anton, vasya, olga = guild()
    anton.zone = "Нагорье Арати"
    all(sim, anton, vasya, olga)

    local id = anton.lfg:create({ kind = "mobs", target = "Fozruk", note = "нужен танк" })
    ok(id)
    sim:run(3)
    eq(#vasya.invites, 1, "everyone with the addon is notified")
    eq(#olga.invites, 1)
    eq(#anton.invites, 0, "but not the creator")
    local seen = vasya.lfg:get(vasya.invites[1])
    eq(seen.target, "Fozruk")
    eq(seen.zone, "Нагорье Арати", "the creator's zone is filled in")
    eq(seen.note, "нужен танк")
    eq(seen.mine, false)

    ok(vasya.lfg:join(id, "tank"))  -- "I'm in"
    olga.lfg:dismiss(id)            -- "No": local only
    sim:run(3)
    local mine = anton.lfg:list()[1]
    eq(mine.mine, true)
    eq(#mine.members, 1)
    eq(mine.members[1].name, "Vasya Petrov")
    eq(mine.members[1].role, "tank")
    eq(vasya.lfg:list()[1].joined, true)
    eq(olga.lfg:list()[1].dismissed, true)
    eq(#olga.lfg:list()[1].members, 1, "others see who answered too")

    eq(anton.partyInvites[1], "Vasya Petrov", "whoever answers is invited without the creator doing anything")
    eq(#anton.partyInvites, 1)
    eq(anton.lfg:list()[1].members[1].invited, true)
    sim:run(200) -- periodic repeats of the answer must not invite again
    eq(#anton.partyInvites, 1)
    eq((select(2, vasya.lfg:invite(id, "Olga Smirnova"))), "missing", "only the creator invites")

    ok(anton.lfg:close(id))
    sim:run(3)
    eq(#vasya.lfg:list(), 0)
    eq(#olga.lfg:list(), 0)
    eq(vasya.closed[1], id, "open notifications are told to go away")
    eq(#vasya.lfg.joins:query(), 0, "the answer is cleaned up with the gathering")
end)

test("lfg: creating is blocked with nobody around and limited to two at a time", function()
    local sim, anton, vasya = guild()
    anton:login()
    sim:run(20)
    eq(anton.lfg:blocked(), "alone")
    eq((select(2, anton.lfg:create({ target = "Fozruk" }))), "alone")
    vasya:login()
    sim:run(20)
    eq(anton.lfg:blocked(), nil)
    ok(anton.lfg:create({ target = "Fozruk" }))
    ok(anton.lfg:create({ target = "Kovork" }))
    eq((select(2, anton.lfg:create({ target = "Third" }))), "limit")
end)

test("lfg: bad input is rejected", function()
    local sim, anton, vasya = guild()
    all(sim, anton, vasya)
    local function why(fields)
        return (select(2, anton.lfg:create(fields)))
    end
    eq(why({ target = "" }), "invalid")
    eq(why({}), "invalid")
    eq(why({ target = "x", kind = "picnic" }), "invalid")
    eq(why({ target = string.rep("x", 121) }), "invalid")
    ok(anton.lfg:create({ target = "Fozruk, нужен танк и лекарь, собираемся у входа в Каменор" }))
    anton.lfg:close(anton.lfg:list()[1].id)
    eq(why({ target = "x", note = string.rep("y", 121) }), "invalid")
    eq(why({ target = "x", need = { bard = 1 } }), "invalid")
    ok(anton.lfg:create({ target = "x", kind = "dungeon", need = { tank = 1, heal = 1, dps = 3 } }))
    eq((select(2, vasya.lfg:join("Nobody Here/zz"))), "missing")
    eq((select(2, anton.lfg:join(anton.lfg:list()[1].id))), "own")
end)

test("lfg: notifications are throttled per author and respect settings", function()
    local sim, anton, vasya, olga = guild()
    all(sim, anton, vasya, olga)
    olga.lfg.ctx.settings.kinds.quest = false
    local first = anton.lfg:create({ target = "One" })
    sim:run(3)
    anton.lfg:close(first)
    anton.lfg:create({ target = "Two" })
    sim:run(3)
    eq(#vasya.invites, 1, "a second gathering within two minutes stays quiet")
    eq(#vasya.lfg:list(), 1, "but it is in the list")

    sim:run(130)
    vasya.lfg:create({ target = "Quest", kind = "quest" })
    sim:run(3)
    eq(#anton.invites, 1)
    eq(#olga.invites, 1, "Olga muted quests; only Anton's first one notified her")

    olga.lfg.ctx.settings.notify = false
    sim:run(130)
    anton.lfg:close(anton.lfg:list()[1].id)
    anton.lfg:create({ target = "Three" })
    sim:run(3)
    eq(#olga.invites, 1)
    eq(#vasya.invites, 2)
end)

test("lfg: repeats and extensions do not notify again", function()
    local sim, anton, vasya = guild()
    all(sim, anton, vasya)
    local id = anton.lfg:create({ target = "Fozruk" })
    sim:run(600) -- several periodic re-announcements
    eq(#vasya.invites, 1)
    local before = vasya.lfg:get(id).expiresAt
    ok(anton.lfg:extend(id))
    sim:run(3)
    ok(vasya.lfg:get(id).expiresAt > before, "extended for everyone")
    eq(#vasya.invites, 1)
end)

test("lfg: a gathering expires after 30 minutes and takes the answers with it", function()
    local sim, anton, vasya = guild()
    all(sim, anton, vasya)
    local id = anton.lfg:create({ target = "Fozruk" })
    sim:run(3)
    vasya.lfg:join(id)
    sim:run(1830)
    eq(#anton.lfg:list(), 0)
    eq(#vasya.lfg:list(), 0)
    eq(#vasya.lfg.joins:query(), 0)
end)

test("lfg: a gathering hides when its author stays offline and returns with them", function()
    local sim, anton, vasya = guild()
    all(sim, anton, vasya)
    anton.lfg:create({ target = "Fozruk" })
    sim:run(3)
    anton:logout()
    sim:run(60)
    eq(#vasya.lfg:list(), 1, "a relog does not hide it")
    sim:run(90)
    eq(#vasya.lfg:list(), 0, "hidden after two minutes offline")
    anton:login()
    sim:run(20)
    eq(#vasya.lfg:list(), 1)
    eq(#vasya.invites, 1, "coming back is not a new gathering")
end)

test("lfg: leaving withdraws the answer; joining again after 'no' works", function()
    local sim, anton, vasya = guild()
    all(sim, anton, vasya)
    local id = anton.lfg:create({ target = "Fozruk" })
    sim:run(3)
    vasya.lfg:dismiss(id)
    ok(vasya.lfg:join(id))
    sim:run(3)
    eq(#anton.lfg:list()[1].members, 1)
    eq(vasya.lfg:get(id).dismissed, false)
    ok(vasya.lfg:leave(id))
    sim:run(3)
    eq(#anton.lfg:list()[1].members, 0)
end)

test("lfg: the whole guild answering at once stays within the throttle", function()
    local sim = Sim.new({ seed = 5 })
    local nodes = {}
    local function setup(kernel, node)
        node.lfg = sim:loadModule(kernel, "modules/lfg/domain.lua").Lfg
    end
    for i = 1, 25 do
        nodes[i] = sim:node("Member Number" .. i, 5, setup):login()
        sim:run(5)
    end
    sim:run(30)
    local id = nodes[1].lfg:create({ target = "Fozruk", zone = "Нагорье Арати", note = "нужен танк" })
    sim:run(3)
    for i = 2, 25 do
        ok(nodes[i].lfg:join(id, "dps"))
    end
    sim:run(5)
    eq(#nodes[1].lfg:list()[1].members, 24, "all answers reached the creator within seconds")
    ok((sim.stats.maxQueue or 0) <= 12, "nobody queued up behind the throttle: " .. tostring(sim.stats.maxQueue))
end)

test("lfg: with auto-invite off the creator invites by hand; a reload does not re-invite", function()
    local sim, anton, vasya, olga = guild()
    all(sim, anton, vasya, olga)
    anton.lfg.ctx.settings.autoInvite = false
    local id = anton.lfg:create({ target = "Fozruk" })
    sim:run(3)
    vasya.lfg:join(id)
    sim:run(3)
    eq(#anton.partyInvites, 0)
    eq(anton.lfg:list()[1].members[1].invited, false)
    ok(anton.lfg:invite(id, "Vasya Petrov"))
    eq(anton.partyInvites[1], "Vasya Petrov")

    anton.lfg.ctx.settings.autoInvite = true
    olga.lfg:join(id)
    sim:run(3)
    eq(#anton.partyInvites, 2)
    anton:logout()  -- /reload: same gathering, same answers
    anton:login()
    sim:run(120)
    eq(#anton.partyInvites, 0, "the new session invited nobody a second time")
    eq(anton.lfg:list()[1].members[1].invited, true)
end)
