local Sim = require("spec.support.sim")

local NOW = 1796700000
local DAY = 86400

-- A store on hand-made ports: fixed clock, a small guild, the test codec.
local function setup()
    local ns = Sim.loadEngine()
    local env = { now = NOW, me = "Anton Ivanov" }
    env.members = { ["Anton Ivanov"] = 1, ["Vasya Petrov"] = 5, ["Olga Smirnova"] = 2 }
    env.store = ns.Store.new({
        clock = { now = function() return env.now end },
        roster = {
            self = function() return env.me end,
            isMember = function(n) return env.members[n] ~= nil end,
            rank = function(n) return env.members[n] end,
        },
        codec = Sim.codec,
        log = { debug = function() end, info = function() end, warn = function() end },
    })
    env.store:define("t.events", { replication = "durable", maxTtl = 7 * DAY, maxPerAuthor = 3, maxBytes = 60 })
    env.store:define("t.now", { replication = "ephemeral", maxTtl = 3600, maxPerAuthor = 2 })
    env.store:define("t.officer", { replication = "durable", writeRank = 2 })
    env.store:define("t.notes", { replication = "local" })
    env.ns = ns
    return env
end

local function rec(over)
    local r = {
        col = "t.events", author = "Vasya Petrov", key = "k1",
        ver = NOW, expiresAt = NOW + DAY, data = { n = 1 },
    }
    for k, v in pairs(over or {}) do
        r[k] = v
    end
    return r
end

test("accepts a new record and returns it", function()
    local env = setup()
    local stored = env.store:accept(rec(), "put")
    ok(stored)
    eq(env.store:get("t.events", "Vasya Petrov", "k1").data.n, 1)
end)

test("higher version wins, equal and lower are dropped", function()
    local env = setup()
    env.store:accept(rec({ ver = NOW }), "put")
    local _, reason = env.store:accept(rec({ ver = NOW, data = { n = 2 } }), "put")
    eq(reason, "stale")
    _, reason = env.store:accept(rec({ ver = NOW - 5, data = { n = 3 } }), "put")
    eq(reason, "stale")
    ok(env.store:accept(rec({ ver = NOW + 1, data = { n = 4 } }), "put"))
    eq(env.store:get("t.events", "Vasya Petrov", "k1").data.n, 4)
end)

test("rejects by policy: unknown collection, expiry, ttl, future version, schema", function()
    local env = setup()
    local function reason(over, source)
        local _, why = env.store:accept(rec(over), source or "put")
        return why
    end
    eq(reason({ col = "nope.x" }), "unknown_col")
    eq(reason({ expiresAt = NOW }), "expired")
    eq(reason({ expiresAt = NOW + 8 * DAY }), "ttl")
    eq(reason({ ver = NOW + 121 }), "future")
    ok(env.store:accept(rec({ ver = NOW + 120, key = "edge" }), "put"), "skew boundary is allowed")
    eq(reason({ schema = 2 }), "schema")
    eq(reason({ key = "" }), "malformed")
    eq(reason({ ver = "1" }), "malformed")
end)

test("rejects non-members and authors below the required rank", function()
    local env = setup()
    local _, why = env.store:accept(rec({ author = "Stranger Danger" }), "put")
    eq(why, "not_member")
    _, why = env.store:accept(rec({ col = "t.officer" }), "put")
    eq(why, "rank")
    ok(env.store:accept(rec({ col = "t.officer", author = "Olga Smirnova" }), "put"))
end)

test("enforces size, validation and per-author limits", function()
    local env = setup()
    local _, why = env.store:accept(rec({ data = { text = string.rep("x", 100) } }), "put")
    eq(why, "too_big")
    _, why = env.store:accept(rec({ data = "text" }), "put")
    eq(why, "invalid")
    for i = 1, 3 do
        ok(env.store:accept(rec({ key = "k" .. i }), "put"))
    end
    _, why = env.store:accept(rec({ key = "k4" }), "put")
    eq(why, "limit")
    ok(env.store:accept(rec({ key = "k1", ver = NOW + 1 }), "put"), "updating an existing record is not limited")

    env.store:define("t.checked", { replication = "durable", validate = function(r) return r.data.kind == "raid" end })
    _, why = env.store:accept(rec({ col = "t.checked", data = { kind = "tea" } }), "put")
    eq(why, "invalid")
    ok(env.store:accept(rec({ col = "t.checked", data = { kind = "raid" } }), "put"))
end)

test("relayed records are unconfirmed until the author vouches", function()
    local env = setup()
    local stored = env.store:accept(rec(), "sync")
    eq(stored.unconfirmed, true)
    local same = env.store:accept(rec(), "put")
    ok(same, "an equal-version PUT confirms instead of being dropped")
    eq(same.unconfirmed, nil)

    local _, why = env.store:accept(rec({ col = "t.now", expiresAt = NOW + 600 }), "sync")
    eq(why, "not_durable")
    _, why = env.store:accept(rec({ col = "t.notes" }), "put")
    eq(why, "local_only")
end)

test("a tombstone blocks the stale copy from coming back", function()
    local env = setup()
    env.store:accept(rec({ ver = NOW }), "put")
    ok(env.store:accept(rec({ ver = NOW + 1, deleted = true, data = false }), "put"))
    local _, why = env.store:accept(rec({ ver = NOW }), "sync")
    eq(why, "stale")
    eq(#env.store:list("t.events"), 0)
    eq(#env.store:list("t.events", { deleted = true }), 1)
end)

test("merge is order-independent and idempotent", function()
    local updates = {
        rec({ ver = NOW, data = { n = 1 } }),
        rec({ ver = NOW + 2, data = { n = 2 } }),
        rec({ ver = NOW + 1, data = { n = 3 } }),
        rec({ key = "k2", ver = NOW, data = { n = 4 } }),
        rec({ key = "k2", ver = NOW + 3, deleted = true }),
        rec({ author = "Olga Smirnova", ver = NOW + 1, data = { n = 5 } }),
    }
    local function apply(order)
        local env = setup()
        for _, i in ipairs(order) do
            env.store:accept(updates[i], "put")
            env.store:accept(updates[i], "put")
        end
        return env.store
    end
    local a = apply({ 1, 2, 3, 4, 5, 6 })
    local b = apply({ 6, 5, 4, 3, 2, 1 })
    local c = apply({ 3, 5, 1, 6, 2, 4 })
    eq(a:colHash("t.events"), b:colHash("t.events"))
    eq(a:colHash("t.events"), c:colHash("t.events"))
    eq(c:get("t.events", "Vasya Petrov", "k1").data.n, 2)
    eq(c:get("t.events", "Vasya Petrov", "k2").deleted, true)
end)

test("hashes differ when content differs and ignore records about to expire", function()
    local env, other = setup(), setup()
    env.store:accept(rec(), "put")
    ok(env.store:colHash("t.events") ~= other.store:colHash("t.events"))
    other.store:accept(rec(), "put")
    eq(env.store:colHash("t.events"), other.store:colHash("t.events"))
    env.store:accept(rec({ key = "soon", expiresAt = NOW + 200 }), "put")
    eq(env.store:colHash("t.events"), other.store:colHash("t.events"), "a record inside the margin is invisible")
    eq(env.store:hashes()["t.now#1"], nil, "only durable collections are hashed")
    ok(env.store:hashes()["t.events#1"], "keys carry the schema version")
end)

test("own writes take a time-based version and survive losing local state", function()
    local env = setup()
    local first = env.store:write("t.events", "raid", { n = 1 })
    eq(first.ver, NOW)
    eq(first.author, "Anton Ivanov")
    local second = env.store:write("t.events", "raid", { n = 2 })
    eq(second.ver, NOW + 1, "two writes in one second still move forward")

    -- Another client kept the record; the author crashed and starts from nothing.
    local fresh = setup()
    fresh.now = NOW + 30
    local rewritten = fresh.store:write("t.events", "raid", { n = 3 })
    ok(rewritten.ver > second.ver, "no persisted counter is needed to outrank the old copy")
end)

test("remove leaves a tombstone that inherits the expiry", function()
    local env = setup()
    local written = env.store:write("t.events", "raid", { n = 1 }, { ttl = 1000 })
    local tomb = env.store:remove("t.events", "raid")
    eq(tomb.deleted, true)
    eq(tomb.expiresAt, written.expiresAt)
    ok(tomb.ver > NOW - 1)
    local _, why = env.store:remove("t.events", "raid")
    eq(why, "missing")
end)

test("reassert outranks a forged copy without changing the content", function()
    local env = setup()
    env.store:write("t.events", "raid", { n = 1 })
    local bumped = env.store:reassert("t.events", "raid", NOW + 90)
    ok(bumped.ver > NOW + 90)
    eq(bumped.data.n, 1)
end)

test("gc drops expired records and reports them", function()
    local env = setup()
    env.store:accept(rec({ expiresAt = NOW + 100 }), "put")
    env.store:accept(rec({ key = "long" }), "put")
    local expired = {}
    env.store:subscribe("t.events", function(change)
        if change.kind == "expire" then
            expired[#expired + 1] = change.rec.key
        end
    end)
    env.now = NOW + 100
    env.store:gc()
    eq(#expired, 1)
    eq(expired[1], "k1")
    ok(env.store:get("t.events", "Vasya Petrov", "long"))
end)

test("dump and restore keep durable records, own ephemeral ones, and skip the expired", function()
    local env = setup()
    env.store:accept(rec(), "sync")
    env.store:accept(rec({ key = "short", expiresAt = NOW + 50 }), "put")
    env.store:accept(rec({ col = "t.now", expiresAt = NOW + 3000 }), "put")
    env.store:write("t.now", "mine", { n = 1 }, { ttl = 3000 })
    local snapshot = Sim.copy(env.store:dump())

    local later = setup()
    later.now = NOW + 60
    later.store:restore(snapshot)
    local kept = later.store:get("t.events", "Vasya Petrov", "k1")
    ok(kept)
    eq(kept.unconfirmed, true, "the unconfirmed mark survives a restart")
    eq(later.store:get("t.events", "Vasya Petrov", "short"), nil)
    eq(later.store:get("t.now", "Vasya Petrov", "k1"), nil, "foreign ephemeral records are stale after a restart")
    ok(later.store:get("t.now", "Anton Ivanov", "mine"))
end)

test("subscribers see changes; a failing subscriber does not break the store", function()
    local env = setup()
    local kinds = {}
    env.store:subscribe("t.events", function() error("boom") end)
    env.store:subscribe("t.events", function(change) kinds[#kinds + 1] = change.kind end)
    env.store:accept(rec(), "put")
    env.store:accept(rec({ ver = NOW + 1, deleted = true }), "put")
    eq(table.concat(kinds, ","), "put,delete")
end)
