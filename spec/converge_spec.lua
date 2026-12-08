local Guild = require("spec.support.guild")

-- Randomised runs: clients come and go, crash, write and delete over a lossy
-- network. After the activity stops, everyone online must agree.

local MEMBERS = {
    { "Anton Ivanov", 1 }, { "Vasya Petrov", 5 }, { "Olga Smirnova", 2 },
    { "Petr Sidorov", 5 }, { "Dusty Road", 5 }, { "Barley Mow", 5 },
}

local function snapshot(node, col, author)
    local parts = {}
    for _, rec in ipairs(node.kernel.store:list(col, { author = author, deleted = true })) do
        parts[#parts + 1] = rec.author .. "/" .. rec.key .. "@" .. rec.ver .. (rec.deleted and "x" or "")
    end
    return table.concat(parts, " ")
end

local function scenario(seed)
    -- Odd seeds send addressed messages over the guild channel, even ones by whisper.
    local sim, n = Guild.new({ seed = seed, loss = 0.15, direct = seed % 2 == 0 and "whisper" or "guild" }, MEMBERS)
    local nodes = {}
    for _, node in pairs(n) do
        nodes[#nodes + 1] = node
    end
    table.sort(nodes, function(a, b) return a.name < b.name end)

    local state = seed * 7919 + 13
    local function rnd(max)
        state = (state * 1103515245 + 12345) % 2147483648
        return state % max + 1
    end

    for _ = 1, 400 do
        local node = nodes[rnd(#nodes)]
        local roll = rnd(100)
        if not node.online then
            if roll <= 50 then
                node:login()
            end
        elseif roll <= 8 then
            node:logout()
        elseif roll <= 11 then
            node:logout(true)
        elseif roll <= 40 then
            node.now:put("g" .. rnd(2), { target = "mob " .. rnd(50) }, { ttl = 600 + rnd(3000) })
        elseif roll <= 50 then
            node.now:delete("g" .. rnd(2))
        elseif roll <= 80 then
            node.events:put("e" .. rnd(4), { text = "event " .. rnd(50) })
        elseif roll <= 90 then
            node.events:delete("e" .. rnd(4))
        else
            node.raids:put("r" .. rnd(3), { target = "raid " .. rnd(50) })
        end
        sim:run(rnd(40))
    end

    -- Quiet period: make sure a few clients are online and let the network settle.
    for i = 1, 4 do
        if not nodes[i].online then
            nodes[i]:login()
        end
    end
    sim.loss = 0.03
    sim:run(3600)

    local live = {}
    for _, node in ipairs(nodes) do
        if node.online then
            live[#live + 1] = node
        end
    end
    return sim, live
end

for seed = 1, 25 do
    test("online clients converge, seed " .. seed, function()
        local sim, live = scenario(seed)
        ok(#live >= 4)
        local first = live[1]
        for _, node in ipairs(live) do
            eq(node:state(), "synced", node.name .. " state")
            for _, col in ipairs({ "t.events", "t.raids" }) do
                eq(snapshot(node, col), snapshot(first, col), col .. " on " .. node.name)
            end
            -- Gatherings: everyone holds exactly what each online author holds.
            for _, author in ipairs(live) do
                eq(snapshot(node, "t.now", author.name), snapshot(author, "t.now", author.name),
                    "gatherings of " .. author.name .. " on " .. node.name)
            end
        end
        ok(sim.stats.sent > 0)
    end)
end
