-- A small test guild on the simulator: every node runs one module "t"
-- with an ephemeral collection, an open durable one and an officer-only one.
local Sim = require("spec.support.sim")

local DAY = 86400
local Guild = {}

function Guild.setup(kernel, node)
    local module = kernel:module("t")
    function module:init(ctx)
        node.ctx = ctx
        node.now = ctx.store:collection("now", { replication = "ephemeral", maxTtl = 3600, maxPerAuthor = 3 })
        node.events = ctx.store:collection("events", { replication = "durable", maxTtl = 7 * DAY, maxPerAuthor = 5 })
        node.raids = ctx.store:collection("raids", { replication = "durable", maxTtl = 7 * DAY, writeRank = 2 })
        node.changes = {}
        node.events:subscribe(function(change)
            node.changes[#node.changes + 1] = change.kind
        end)
    end
end

-- names: list of { name, rank }. Returns sim and nodes by short alias.
function Guild.new(opts, members)
    local sim = Sim.new(opts)
    local nodes = {}
    for alias, spec in pairs(members) do
        nodes[alias] = sim:node(spec[1], spec[2], Guild.setup)
    end
    return sim, nodes
end

function Guild.default(opts)
    return Guild.new(opts, {
        anton = { "Anton Ivanov", 1 },  -- officer
        vasya = { "Vasya Petrov", 5 },
        olga = { "Olga Smirnova", 5 },
        petr = { "Petr Sidorov", 5 },
    })
end

-- Raw protocol message, for tests that play a misbehaving client.
function Guild.envelope(kind, body, version, to)
    return Sim.codec.encode({ v = version or 1, t = kind, b = body, to = to })
end

-- A raw addressed message from `sender` to `target`.
function Guild.direct(sim, sender, target, kind, body)
    sim:broadcastAs(sender, Guild.envelope(kind, body, nil, target))
end

return Guild
