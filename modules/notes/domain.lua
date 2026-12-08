local _, ns = ...

-- Debug module: short notes replicated across the guild. It exists to check
-- both replication classes in the game before real features are built on
-- them. "note" is durable (relayed by everyone, survives its author going
-- offline); "shout" is ephemeral (sent only by its author). Pure Lua.
local Notes = ns.kernel:module("notes")
ns.Notes = Notes

local DAY = 86400
Notes.MAX_TEXT = 200

local function valid(rec)
    return type(rec.data.text) == "string" and rec.data.text ~= "" and #rec.data.text <= Notes.MAX_TEXT
end

function Notes:init(ctx)
    self.ctx = ctx
    self.durable = ctx.store:collection("note", {
        replication = "durable", maxTtl = DAY, maxPerAuthor = 10, maxBytes = 300, validate = valid,
    })
    self.live = ctx.store:collection("shout", {
        replication = "ephemeral", maxTtl = 1800, maxPerAuthor = 5, maxBytes = 300, validate = valid,
    })
    local function relay(live)
        return function(change)
            ctx.events:emit("notes.changed", change, live)
        end
    end
    self.durable:subscribe(relay(false))
    self.live:subscribe(relay(true))
end

-- Returns the stored record, or nil and a reason:
-- "alone", "not_synced", "limit", "invalid", "too_big".
function Notes:add(text, live)
    local col = live and self.live or self.durable
    return col:put(col:newKey(), { text = text })
end

function Notes:list()
    local me = self.ctx.roster.self()
    local out = {}
    local function collect(col, live)
        for _, rec in ipairs(col:query()) do
            out[#out + 1] = {
                key = rec.key,
                author = rec.author,
                text = rec.data.text,
                live = live,
                mine = rec.author == me,
                unconfirmed = rec.unconfirmed or false,
                away = live and self.ctx.net:isAway(rec.author) or false,
                ver = rec.ver,
                expiresAt = rec.expiresAt,
            }
        end
    end
    collect(self.durable, false)
    collect(self.live, true)
    table.sort(out, function(a, b)
        if a.ver ~= b.ver then
            return a.ver < b.ver
        end
        return a.author .. a.key < b.author .. b.key
    end)
    return out
end

-- Deletes every own note of both kinds; returns how many.
function Notes:clear()
    local me = self.ctx.roster.self()
    local n = 0
    for _, col in ipairs({ self.durable, self.live }) do
        for _, rec in ipairs(col:query({ author = me })) do
            if col:delete(rec.key) then
                n = n + 1
            end
        end
    end
    return n
end
