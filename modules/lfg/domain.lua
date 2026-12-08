local _, ns = ...
local Util = ns.Util

-- Gatherings "right now": a guildmate calls for a group (a mob, a quest, a
-- dungeon), the others answer, the creator invites.
-- Pure Lua: inviting and the current zone come through ports set by the
-- game-side adapter (Lfg.party, Lfg.place).
local Lfg = ns.kernel:module("lfg")
ns.Lfg = Lfg

Lfg.KINDS = { "mobs", "quest", "dungeon", "raid" }
Lfg.ROLES = { "tank", "heal", "dps" }
Lfg.TTL = 1800              -- a gathering lives 30 minutes unless extended
Lfg.NOTIFY_GAP = 120        -- at most one notification per author in this time
Lfg.MAX_TARGET, Lfg.MAX_ZONE, Lfg.MAX_NOTE = 120, 60, 120 -- bytes; Cyrillic takes two per letter

local KIND_SET, ROLE_SET = {}, {}
for _, kind in ipairs(Lfg.KINDS) do
    KIND_SET[kind] = true
end
for _, role in ipairs(Lfg.ROLES) do
    ROLE_SET[role] = true
end

local function text(value, max, required)
    if value == nil then
        return not required
    end
    return type(value) == "string" and #value <= max and (not required or value ~= "")
end

local function validGathering(rec)
    local d = rec.data
    if not (KIND_SET[d.kind] and text(d.target, Lfg.MAX_TARGET, true)
        and text(d.zone, Lfg.MAX_ZONE) and text(d.note, Lfg.MAX_NOTE)) then
        return false
    end
    if d.need ~= nil then
        if type(d.need) ~= "table" then
            return false
        end
        for role, count in pairs(d.need) do
            if not ROLE_SET[role] or type(count) ~= "number" or count < 0 or count > 40 then
                return false
            end
        end
    end
    return true
end

local function validJoin(rec)
    local d = rec.data
    return type(d.a) == "string" and d.a ~= "" and type(d.k) == "string" and d.k ~= ""
        and (d.role == nil or ROLE_SET[d.role] == true)
end

-- Ports with harmless defaults; the game adapter replaces them.
Lfg.party = { invite = function() end }
Lfg.place = { zone = function() return nil end }

function Lfg:init(ctx)
    self.ctx = ctx
    self.gatherings = ctx.store:collection("now", {
        replication = "ephemeral", maxTtl = 2 * Lfg.TTL, maxPerAuthor = 2, maxBytes = 400,
        minInterval = 2, validate = validGathering,
        schema = 2, -- 2: the call is one free-form line in `target` (up to 120 bytes)
    })
    self.joins = ctx.store:collection("join", {
        replication = "ephemeral", maxTtl = 2 * Lfg.TTL, maxPerAuthor = 5, maxBytes = 150,
        validate = validJoin,
    })
    self.dismissed = {}    -- [id] = true: the player said "no" (this session only)
    self.lastNotified = {} -- [author] = time
    if ctx.settings.notify == nil then
        ctx.settings.notify = true
    end
    if ctx.settings.autoInvite == nil then
        ctx.settings.autoInvite = true
    end
    -- [id][name] = true: invitations already sent. Kept across /reload so the
    -- creator does not invite the same people twice.
    ctx.settings.invited = ctx.settings.invited or {}
    self.invited = ctx.settings.invited
    ctx.settings.kinds = ctx.settings.kinds or {}
end

-- A gathering is addressed by "<author>/<key>".
local function idOf(author, key)
    return author .. "/" .. key
end

local function split(id)
    local author, key = tostring(id):match("^(.*)/([^/]+)$")
    return author, key
end

-- One join record per (member, gathering); the key must be unique across
-- authors, whose own keys may collide.
local function joinKey(author, key)
    return key .. "@" .. Util.base36(Util.hash(author))
end

function Lfg:enable()
    local ctx = self.ctx
    self.gatherings:subscribe(function(change)
        self:onGathering(change)
        ctx.events:emit("lfg.changed")
    end)
    self.joins:subscribe(function(change)
        self:onJoin(change)
        ctx.events:emit("lfg.changed")
    end)
    ctx.net:subscribe(function(change)
        if change.kind == "away" or change.kind == "back" or change.kind == "peers" or change.kind == "state" then
            ctx.events:emit("lfg.changed")
        end
    end)
    self:prune()
end

function Lfg:onGathering(change)
    local rec = change.rec
    local me = self.ctx.roster.self()
    local id = idOf(rec.author, rec.key)
    if change.kind == "delete" or change.kind == "expire" then
        self.dismissed[id] = nil
        self.invited[id] = nil
        self:prune()
        self.ctx.events:emit("lfg.closed", id)
        return
    end
    if change.kind ~= "put" or rec.author == me then
        return
    end
    -- Only a new gathering notifies; edits and periodic repeats do not.
    if change.prev and not change.prev.deleted then
        return
    end
    local settings = self.ctx.settings
    if settings.notify == false or settings.kinds[rec.data.kind] == false then
        return
    end
    local now = self.ctx.clock.now()
    local last = self.lastNotified[rec.author]
    if last and now - last < Lfg.NOTIFY_GAP then
        return
    end
    self.lastNotified[rec.author] = now
    self.ctx.events:emit("lfg.invite", id)
end

-- Somebody answered: if the gathering is ours, invite them right away.
function Lfg:onJoin(change)
    local rec = change.rec
    local me = self.ctx.roster.self()
    if change.kind ~= "put" or rec.author == me or rec.data.a ~= me then
        return
    end
    if self.ctx.settings.autoInvite == false then
        return
    end
    local id = idOf(me, rec.data.k)
    if self.gatherings:get(me, rec.data.k) and not (self.invited[id] and self.invited[id][rec.author]) then
        self:invite(id, rec.author)
    end
end

-- Drop own answers to gatherings that no longer exist.
function Lfg:prune()
    local me = self.ctx.roster.self()
    for id in pairs(self.invited) do
        local author, key = split(id)
        if not (author and self.gatherings:get(author, key)) then
            self.invited[id] = nil
        end
    end
    for _, join in ipairs(self.joins:query({ author = me })) do
        if not self.gatherings:get(join.data.a, join.data.k) then
            self.joins:delete(join.key)
        end
    end
end

-- Why a gathering cannot be created right now ("alone"), or nil.
function Lfg:blocked()
    return self.gatherings:blocked()
end

-- fields: kind, target, zone, note, need. Returns the id, or nil and a reason:
-- "alone", "limit", "invalid", "too_big".
function Lfg:create(fields)
    local data = {
        kind = fields.kind or "mobs",
        target = fields.target,
        zone = fields.zone or self.place.zone(),
        note = fields.note ~= "" and fields.note or nil,
        need = fields.need,
    }
    if data.zone == "" then
        data.zone = nil
    end
    local key = self.gatherings:newKey()
    local rec, reason = self.gatherings:put(key, data, { ttl = Lfg.TTL })
    if not rec then
        return nil, reason
    end
    return idOf(rec.author, rec.key)
end

function Lfg:own(id)
    local author, key = split(id)
    if author ~= self.ctx.roster.self() then
        return nil
    end
    return self.gatherings:get(author, key), key
end

-- Start the 30 minutes over for an own gathering.
function Lfg:extend(id)
    local rec, key = self:own(id)
    if not rec then
        return nil, "missing"
    end
    return self.gatherings:put(key, rec.data, { ttl = Lfg.TTL })
end

function Lfg:close(id)
    local rec, key = self:own(id)
    if not rec then
        return nil, "missing"
    end
    return self.gatherings:delete(key)
end

function Lfg:join(id, role)
    local author, key = split(id)
    local gathering = author and self.gatherings:get(author, key)
    if not gathering then
        return nil, "missing"
    end
    if author == self.ctx.roster.self() then
        return nil, "own"
    end
    self.dismissed[id] = nil
    return self.joins:put(joinKey(author, key), { a = author, k = key, role = role },
        { expiresAt = gathering.expiresAt })
end

function Lfg:leave(id)
    local author, key = split(id)
    if not author then
        return nil, "missing"
    end
    return self.joins:delete(joinKey(author, key))
end

-- "No": hide the notification locally; nothing goes to the network.
function Lfg:dismiss(id)
    self.dismissed[id] = true
end

-- Invite a member who answered an own gathering.
function Lfg:invite(id, name)
    if not self:own(id) then
        return nil, "missing"
    end
    self.invited[id] = self.invited[id] or {}
    self.invited[id][name] = true
    self.party.invite(name)
    return true
end

local function view(self, rec, joinsByGathering)
    local me = self.ctx.roster.self()
    local id = idOf(rec.author, rec.key)
    local members, joined = {}, false
    for _, join in ipairs(joinsByGathering[id] or {}) do
        if join.author == me then
            joined = true
        end
        members[#members + 1] = {
            name = join.author,
            role = join.data.role,
            invited = (self.invited[id] and self.invited[id][join.author]) or false,
            away = self.ctx.net:isAway(join.author),
        }
    end
    table.sort(members, function(a, b) return a.name < b.name end)
    return {
        id = id,
        author = rec.author,
        kind = rec.data.kind,
        target = rec.data.target,
        zone = rec.data.zone,
        note = rec.data.note,
        need = rec.data.need,
        mine = rec.author == me,
        joined = joined,
        dismissed = self.dismissed[id] or false,
        away = self.ctx.net:isAway(rec.author),
        createdAt = rec.expiresAt - Lfg.TTL,
        expiresAt = rec.expiresAt,
        members = members,
    }
end

function Lfg:joinsByGathering()
    local map = {}
    for _, join in ipairs(self.joins:query()) do
        local id = idOf(join.data.a, join.data.k)
        if join.author ~= join.data.a then
            map[id] = map[id] or {}
            map[id][#map[id] + 1] = join
        end
    end
    return map
end

function Lfg:get(id)
    local author, key = split(id)
    local rec = author and self.gatherings:get(author, key)
    return rec and view(self, rec, self:joinsByGathering())
end

-- Live gatherings: own first, then the newest. Gatherings whose author has
-- been offline for a while are left out (they come back if the author does).
function Lfg:list()
    local joins = self:joinsByGathering()
    local out = {}
    for _, rec in ipairs(self.gatherings:query()) do
        local item = view(self, rec, joins)
        if item.mine or not item.away then
            out[#out + 1] = item
        end
    end
    table.sort(out, function(a, b)
        if a.mine ~= b.mine then
            return a.mine
        end
        if a.expiresAt ~= b.expiresAt then
            return a.expiresAt > b.expiresAt
        end
        return a.id < b.id
    end)
    return out
end
