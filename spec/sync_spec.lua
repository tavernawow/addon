local Guild = require("spec.support.guild")

local function online(sim, nodes, list, settle)
    for _, alias in ipairs(list) do
        nodes[alias]:login()
        sim:run(settle or 15)
    end
end

test("an ephemeral record reaches everyone online and nobody relays it", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    ok(n.anton.now:put("g1", { target = "Fozruk", zone = "Arathi" }))
    sim:run(2)
    eq(n.vasya.now:get("Anton Ivanov", "g1").data.target, "Fozruk")
    eq(n.olga.now:get("Anton Ivanov", "g1").data.zone, "Arathi")
    eq(n.vasya.now:get("Anton Ivanov", "g1").unconfirmed, nil)

    -- The author leaves; a newcomer must not get the gathering from the others.
    n.anton:logout()
    n.petr:login()
    sim:run(120)
    eq(n.petr.now:get("Anton Ivanov", "g1"), nil)
end)

test("a newcomer gets live gatherings from their authors on HELLO", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(2)
    n.olga:login()
    sim:run(8)
    ok(n.olga.now:get("Anton Ivanov", "g1"), "re-announced within seconds, not at the next periodic repeat")
end)

test("deleting a gathering removes it everywhere", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(2)
    n.anton.now:delete("g1")
    sim:run(2)
    eq(n.vasya.now:get("Anton Ivanov", "g1"), nil)
end)

test("the periodic repeat heals a lost PUT", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    sim.loss = 1
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(5)
    eq(n.vasya.now:get("Anton Ivanov", "g1"), nil)
    sim.loss = 0
    sim:run(95)
    ok(n.vasya.now:get("Anton Ivanov", "g1"))
end)

test("a durable record reaches a latecomer through a carrier, marked unconfirmed", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    ok(n.anton.raids:put("r1", { target = "Molten Core" }))
    sim:run(2)
    eq(n.vasya.raids:get("Anton Ivanov", "r1").unconfirmed, nil, "first hand from the author")
    n.anton:logout()
    sim:run(5)

    n.olga:login()
    sim:run(20)
    local relayed = n.olga.raids:get("Anton Ivanov", "r1")
    ok(relayed, "Vasya carried the officer's raid")
    eq(relayed.data.target, "Molten Core")
    eq(relayed.unconfirmed, true)
    eq(n.olga:state(), "synced")

    -- The author comes back and vouches for it.
    n.anton:login()
    sim:run(30)
    eq(n.olga.raids:get("Anton Ivanov", "r1").unconfirmed, nil)
end)

test("reconciliation works in both directions", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.raids:put("r1", { target = "MC" })
    n.vasya.events:put("e1", { text = "fishing" })
    sim:run(2)
    n.anton:logout()
    sim:run(1)
    n.vasya.events:put("e2", { text = "ony" })
    sim:run(1)
    n.vasya:logout()
    sim:run(600)

    -- Anton has r1, e1. Vasya has r1, e1, e2. Olga has nothing.
    n.olga:login()
    sim:run(5)
    n.anton:login()
    sim:run(30)
    ok(n.olga.raids:get("Anton Ivanov", "r1"))
    ok(n.olga.events:get("Vasya Petrov", "e1"))
    eq(n.olga.events:get("Vasya Petrov", "e2"), nil)
    n.vasya:login()
    sim:run(30)
    ok(n.olga.events:get("Vasya Petrov", "e2"))
    ok(n.anton.events:get("Vasya Petrov", "e2"))
end)

test("a durable delete propagates to those who were offline", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    n.anton.raids:put("r1", { target = "MC" })
    sim:run(2)
    n.olga:logout()
    sim:run(1)
    n.anton.raids:delete("r1")
    sim:run(2)
    n.anton:logout()
    sim:run(600)
    n.olga:login()
    sim:run(30)
    eq(n.olga.raids:get("Anton Ivanov", "r1"), nil, "the tombstone travelled through Vasya")
end)

test("a rank-restricted collection rejects records from ordinary members", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    local _, why = n.vasya.raids:put("r1", { target = "MC" })
    eq(why, "rank")
    -- A client that skips the local check still cannot get the record accepted.
    sim:broadcastAs("Vasya Petrov", Guild.envelope("P", { r = {
        { c = "t.raids", k = "r1", v = math.floor(sim.time), e = math.floor(sim.time) + 3600,
          x = { target = "MC" }, s = 1 },
    } }))
    sim:run(2)
    eq(n.anton.raids:get("Vasya Petrov", "r1"), nil)
end)

test("the author of a PUT is the sender, whatever the message claims", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    sim:broadcastAs("Vasya Petrov", Guild.envelope("P", { r = {
        { c = "t.raids", k = "fake", a = "Anton Ivanov", v = math.floor(sim.time), e = math.floor(sim.time) + 3600,
          x = { target = "Fake raid" }, s = 1 },
    } }))
    sim:run(2)
    eq(n.olga.raids:get("Anton Ivanov", "fake"), nil)
    eq(n.olga.raids:get("Vasya Petrov", "fake"), nil, "and Vasya lacks the rank to write it as himself")
end)

test("a forged relayed copy is overridden by the author", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    n.anton.raids:put("r1", { target = "Molten Core" })
    sim:run(2)
    local real = n.anton.raids:get("Anton Ivanov", "r1")

    -- Vasya whispers a doctored copy with a higher version to Olga only.
    local forged = { c = "t.raids", s = 1, l = true, r = {
        { a = "Anton Ivanov", k = "r1", v = real.ver + 50, e = real.expiresAt, x = { target = "Deadmines lol" } },
    } }
    Guild.direct(sim, "Vasya Petrov", "Olga Smirnova", "Y", forged)
    sim:run(1)
    eq(n.olga.raids:get("Anton Ivanov", "r1").data.target, "Deadmines lol", "accepted, but flagged")
    eq(n.olga.raids:get("Anton Ivanov", "r1").unconfirmed, true)

    -- The periodic digest exposes the mismatch; the copy reaches its author,
    -- who re-asserts the real record over it.
    sim:run(400)
    local healed = n.olga.raids:get("Anton Ivanov", "r1")
    eq(healed.data.target, "Molten Core")
    eq(healed.unconfirmed, nil)
    eq(n.anton.raids:get("Anton Ivanov", "r1").data.target, "Molten Core")
    eq(n.vasya.raids:get("Anton Ivanov", "r1").data.target, "Molten Core")
end)

test("a relayed version from the far future is rejected", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    n.anton.raids:put("r1", { target = "Molten Core" })
    sim:run(2)
    local real = n.olga.raids:get("Anton Ivanov", "r1")
    Guild.direct(sim, "Vasya Petrov", "Olga Smirnova", "Y", { c = "t.raids", s = 1, l = true, r = {
        { a = "Anton Ivanov", k = "r1", v = real.ver + 100000, e = real.expiresAt, x = { target = "Poison" } },
    } })
    sim:run(2)
    eq(n.olga.raids:get("Anton Ivanov", "r1").data.target, "Molten Core")
end)

test("an author who lost local state recovers the record from the network", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.raids:put("r1", { target = "Molten Core" })
    sim:run(2)
    n.anton:logout(true) -- crash: nothing written to disk
    sim:run(60)
    n.anton:login()
    sim:run(30)
    local back = n.anton.raids:get("Anton Ivanov", "r1")
    ok(back, "recovered from Vasya")
    eq(back.unconfirmed, nil)
    ok(n.anton.raids:put("r1", { target = "Blackwing Lair" }), "and still writable by its author")
    sim:run(2)
    eq(n.vasya.raids:get("Anton Ivanov", "r1").data.target, "Blackwing Lair")
end)

test("a clean logout keeps durable state and own gatherings across sessions", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.raids:put("r1", { target = "MC" })
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(2)
    n.vasya:logout()
    n.anton:logout()
    sim:run(30)
    n.vasya:login()
    sim:run(5)
    ok(n.vasya.raids:get("Anton Ivanov", "r1"), "read from the cache while alone")
    eq(n.vasya:state(), "alone")
    eq(n.vasya.now:get("Anton Ivanov", "g1"), nil, "someone else's gathering is not kept")
    n.anton:login()
    sim:run(15)
    ok(n.vasya.now:get("Anton Ivanov", "g1"), "the author re-announces a gathering that is still alive")
end)

test("rapid edits are coalesced by minInterval", function()
    local sim = require("spec.support.sim").new()
    local function setup(kernel, node)
        local module = kernel:module("c")
        function module:init(ctx)
            node.counter = ctx.store:collection("daily", {
                replication = "ephemeral", maxTtl = 3600, minInterval = 30, requires = "none",
            })
        end
    end
    local a = sim:node("Anton Ivanov", 1, setup):login()
    local b = sim:node("Vasya Petrov", 5, setup):login()
    sim:run(20)
    local before = sim.stats.sent
    for i = 1, 20 do
        a.counter:put("today", { n = i })
        sim:run(1)
    end
    sim:run(40)
    eq(b.counter:get("Anton Ivanov", "today").data.n, 20)
    ok(sim.stats.sent - before <= 6, "20 edits in 20 s cost a couple of PUTs, got " .. (sim.stats.sent - before))
end)

test("a reconciliation cut short by a logout is retried with someone else", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    for i = 1, 5 do
        n.vasya.events:put("e" .. i, { text = "event " .. i })
    end
    sim:run(5)
    n.olga:login()
    sim:run(0.2)
    -- Whoever might answer Olga drops out before the exchange completes.
    sim.loss = 1
    sim:run(8)
    sim.loss = 0
    n.vasya:logout()
    sim:run(120)
    eq(n.olga:state(), "synced")
    ok(n.olga.events:get("Vasya Petrov", "e5"), "Anton still carried Vasya's records")
end)

test("a gathering lost in the author's crash does not linger as a ghost", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(2)
    ok(n.vasya.now:get("Anton Ivanov", "g1"))
    n.anton:logout(true) -- crash: Anton no longer knows about g1
    sim:run(30)
    n.anton:login()
    sim:run(20)
    eq(n.anton.now:get("Anton Ivanov", "g1"), nil)
    eq(n.vasya.now:get("Anton Ivanov", "g1"), nil, "dropped: the new session did not repeat it")
end)

test("a relog keeps the gathering alive for everyone", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton.now:put("g1", { target = "Fozruk" })
    sim:run(2)
    n.anton:logout()
    sim:run(20)
    n.anton:login()
    sim:run(30)
    ok(n.vasya.now:get("Anton Ivanov", "g1"))
end)

test("a lost first HELLO is repeated within seconds, not minutes", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton" })
    n.anton:logout()
    sim:run(30)
    n.vasya:login()
    sim:run(30)
    sim.loss = 1
    n.anton:login()
    sim:run(3)
    sim.loss = 0
    sim:run(20)
    eq(n.anton:state(), "synced")
    eq(n.vasya:state(), "synced")
end)

test("records an author hands over himself during a sync are first hand", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya" })
    n.anton:logout()
    sim:run(30)
    n.vasya.events:put("e1", { text = "made while Anton was away" })
    sim:run(300)
    n.anton:login()
    sim:run(20)
    local got = n.anton.events:get("Vasya Petrov", "e1")
    ok(got, "caught up after coming back")
    eq(got.unconfirmed, nil, "it came from its author, so nothing to confirm")
end)

test("addressed messages meant for someone else are ignored", function()
    local sim, n = Guild.default()
    online(sim, n, { "anton", "vasya", "olga" })
    local now = math.floor(sim.time)
    Guild.direct(sim, "Vasya Petrov", "Olga Smirnova", "Y", { c = "t.events", s = 1, l = true, r = {
        { a = "Petr Sidorov", k = "x", v = now, e = now + 3600, x = { text = "for Olga only" } },
    } })
    sim:run(2)
    ok(n.olga.events:get("Petr Sidorov", "x"))
    eq(n.anton.events:get("Petr Sidorov", "x"), nil)
end)

test("everything also works when addressed messages go by whisper", function()
    local sim, n = Guild.default({ direct = "whisper" })
    online(sim, n, { "anton", "vasya" })
    n.anton.raids:put("r1", { target = "MC" })
    sim:run(2)
    n.anton:logout()
    sim:run(5)
    n.olga:login()
    sim:run(20)
    eq(n.olga:state(), "synced")
    ok(n.olga.raids:get("Anton Ivanov", "r1"))
end)

-- Mixed versions: the same collection with different rules on two clients.
local function mixed(olderSchema, newerSchema)
    local sim = require("spec.support.sim").new()
    local function client(name, schema, acceptsNewKind)
        return sim:node(name, 1, function(kernel, node)
            local module = kernel:module("m")
            function module:init(ctx)
                node.col = ctx.store:collection("plans", {
                    replication = "durable", schema = schema,
                    validate = function(rec) return acceptsNewKind or rec.data.kind ~= "new" end,
                })
            end
        end)
    end
    return sim, client("Old Client", olderSchema, false), client("New Client", newerSchema, true)
end

test("mixed versions: a changed collection format is not reconciled across versions", function()
    local sim, old, new = mixed(1, 2)
    old:login()
    new:login()
    sim:run(30)
    eq(old:state(), "synced")
    eq(new:state(), "synced")
    ok(new.col:put("p1", { kind = "new" }))
    ok(old.col:put("p2", { kind = "old" }))
    local before = sim.stats.sent
    sim:run(7200)
    eq(old.col:get("New Client", "p1"), nil, "the old client does not take a format it cannot read")
    eq(new.col:get("Old Client", "p2"), nil)
    ok(sim.stats.sent - before < 150, "and they do not keep trying: " .. (sim.stats.sent - before))
end)

test("mixed versions: a difference that cannot be removed is not retried every few minutes", function()
    local sim, old, new = mixed(1, 1) -- same format, but the old validator rejects the new kind
    old:login()
    new:login()
    sim:run(30)
    ok(new.col:put("p1", { kind = "new" }))
    ok(new.col:put("p2", { kind = "old" }))
    sim:run(600)
    ok(old.col:get("New Client", "p2"), "what the old client understands still arrives")
    eq(old.col:get("New Client", "p1"), nil)
    local before = sim.stats.sent
    sim:run(7200)
    local perHour = (sim.stats.sent - before) / 2
    ok(perHour < 120, "background traffic stays low: " .. perHour .. " messages per hour")
end)
