local _, ns = ...
local Util = ns.Util

-- Replicated state: collections of single-writer records.
-- A record is identified by (collection, author, key); the highest version
-- wins.
local Store = {}
Store.__index = Store
ns.Store = Store

Store.SKEW = 120        -- how far in the future a version may be, seconds
Store.HASH_MARGIN = 300 -- records expiring sooner are left out of hashes
Store.TOMBSTONES = 4    -- tombstones allowed per author = maxPerAuthor * this
Store.MAX_KEY = 40

local DAY = 86400

local DEFAULT_REQUIRES = { ["local"] = "none", ephemeral = "peers", durable = "synced" }

-- deps: clock, roster, codec, log
function Store.new(deps)
    local self = setmetatable({}, Store)
    self.clock = deps.clock
    self.roster = deps.roster
    self.codec = deps.codec
    self.log = deps.log
    self.cols = {}
    self.keySeq = 0
    self.all = Util.emitter(function(err) deps.log.warn("store listener:", err) end)
    return self
end

function Store:define(name, policy)
    assert(type(name) == "string" and name ~= "", "collection name required")
    assert(not self.cols[name], "collection already defined: " .. name)
    assert(DEFAULT_REQUIRES[policy.replication], "bad replication for " .. name)
    local p = {
        replication = policy.replication,
        schema = policy.schema or 1,
        maxTtl = policy.maxTtl or 7 * DAY,
        maxPerAuthor = policy.maxPerAuthor or 10,
        maxBytes = policy.maxBytes or 200,
        minInterval = policy.minInterval or 0,
        writeRank = policy.writeRank,
        requires = policy.requires or DEFAULT_REQUIRES[policy.replication],
        validate = policy.validate,
    }
    self.cols[name] = {
        name = name,
        policy = p,
        recs = {}, -- [author][key] = record
        emitter = Util.emitter(function(err) self.log.warn("collection listener:", name, err) end),
    }
    return p
end

function Store:policy(name)
    local col = self.cols[name]
    return col and col.policy
end

function Store:collections()
    local names = {}
    for name in pairs(self.cols) do
        names[#names + 1] = name
    end
    table.sort(names)
    return names
end

function Store:get(colName, author, key)
    local col = self.cols[colName]
    local mine = col and col.recs[author]
    return mine and mine[key]
end

-- Live records of a collection. filter: { author = name, deleted = true }
function Store:list(colName, filter)
    local col = self.cols[colName]
    local out = {}
    if not col then
        return out
    end
    local now = self.clock.now()
    for author, recs in pairs(col.recs) do
        if not (filter and filter.author) or filter.author == author then
            for _, rec in pairs(recs) do
                if rec.expiresAt > now and ((filter and filter.deleted) or not rec.deleted) then
                    out[#out + 1] = rec
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.author ~= b.author then
            return a.author < b.author
        end
        return a.key < b.key
    end)
    return out
end

function Store:subscribe(colName, fn)
    return self.cols[colName].emitter.subscribe(fn)
end

function Store:subscribeAll(fn)
    return self.all.subscribe(fn)
end

function Store:emit(col, change)
    col.emitter.emit(change)
    self.all.emit(change)
end

local function count(recs, deleted)
    local n = 0
    for _, rec in pairs(recs or {}) do
        if (rec.deleted or false) == deleted then
            n = n + 1
        end
    end
    return n
end

-- The merge rule. source: "local" (own write), "put" (from the author,
-- verified by the game server), "sync" (relayed by a third party),
-- "recover" (own record that came back from the network after data loss).
-- Returns the stored record, or nil and a reason.
function Store:accept(rec, source)
    local col = self.cols[rec.col]
    if not col then
        return nil, "unknown_col"
    end
    local p = col.policy
    if p.replication == "local" and source ~= "local" then
        return nil, "local_only"
    end
    if (source == "sync" or source == "recover") and p.replication ~= "durable" then
        return nil, "not_durable"
    end
    if (rec.schema or 1) ~= p.schema then
        return nil, "schema"
    end
    if type(rec.author) ~= "string" or type(rec.key) ~= "string" or rec.key == "" or #rec.key > Store.MAX_KEY
        or type(rec.ver) ~= "number" or type(rec.expiresAt) ~= "number" then
        return nil, "malformed"
    end

    local now = self.clock.now()
    if rec.expiresAt <= now then
        return nil, "expired"
    end
    if rec.expiresAt - now > p.maxTtl then
        return nil, "ttl"
    end
    if rec.ver > now + Store.SKEW then
        return nil, "future"
    end
    if not self.roster.isMember(rec.author) then
        return nil, "not_member"
    end
    if p.writeRank and (self.roster.rank(rec.author) or math.huge) > p.writeRank then
        return nil, "rank"
    end

    local mine = col.recs[rec.author]
    local cur = mine and mine[rec.key]
    if cur and cur.ver >= rec.ver then
        if source == "put" and cur.ver == rec.ver then
            cur.receivedAt = now -- the author still stands behind it
        end
        -- The author vouching for a relayed copy clears its "unconfirmed" mark.
        if source == "put" and cur.ver == rec.ver and cur.unconfirmed then
            cur.unconfirmed = nil
            self:emit(col, { kind = "confirm", rec = cur, source = source })
            return cur
        end
        return nil, "stale"
    end

    local deleted = rec.deleted and true or false
    if deleted then
        if not cur and count(mine, true) >= p.maxPerAuthor * Store.TOMBSTONES then
            return nil, "limit"
        end
    else
        if type(rec.data) ~= "table" then
            return nil, "invalid"
        end
        if #self.codec.encode(rec.data) > p.maxBytes then
            return nil, "too_big"
        end
        if p.validate then
            local ok, valid = pcall(p.validate, rec)
            if not ok or not valid then
                return nil, "invalid"
            end
        end
        if (not cur or cur.deleted) and count(mine, false) >= p.maxPerAuthor then
            return nil, "limit"
        end
    end

    local stored = {
        col = rec.col,
        author = rec.author,
        key = rec.key,
        ver = rec.ver,
        expiresAt = rec.expiresAt,
        deleted = deleted or nil,
        data = (not deleted) and Util.copy(rec.data) or nil,
        unconfirmed = (source == "sync") or nil,
        receivedAt = now,
    }
    if not mine then
        mine = {}
        col.recs[rec.author] = mine
    end
    mine[rec.key] = stored

    local kind = deleted and "delete" or "put"
    if source == "recover" then
        kind = "recovered"
    end
    self:emit(col, { kind = kind, rec = stored, prev = cur, source = source })
    return stored
end

local function nextVersion(cur, now, above)
    return math.max(cur and cur.ver + 1 or 0, (above or 0) + 1, now)
end

-- Own write. opts: { ttl = seconds } or { expiresAt = time }.
function Store:write(colName, key, data, opts)
    local col = self.cols[colName]
    if not col then
        return nil, "unknown_col"
    end
    local me = self.roster.self()
    local now = self.clock.now()
    local cur = self:get(colName, me, key)
    local expiresAt = (opts and opts.expiresAt) or now + ((opts and opts.ttl) or col.policy.maxTtl)
    return self:accept({
        col = colName,
        author = me,
        key = key,
        ver = nextVersion(cur, now),
        expiresAt = expiresAt,
        data = data,
        schema = col.policy.schema,
    }, "local")
end

-- Own delete: leaves a tombstone that lives as long as the record would have.
function Store:remove(colName, key)
    local col = self.cols[colName]
    if not col then
        return nil, "unknown_col"
    end
    local me = self.roster.self()
    local cur = self:get(colName, me, key)
    if not cur or cur.deleted then
        return nil, "missing"
    end
    return self:accept({
        col = colName,
        author = me,
        key = key,
        ver = nextVersion(cur, self.clock.now()),
        expiresAt = cur.expiresAt,
        deleted = true,
        schema = col.policy.schema,
    }, "local")
end

-- Re-publish an own record with a version above a (possibly forged) copy
-- seen on the network. The content stays as the author has it.
function Store:reassert(colName, key, aboveVer)
    local col = self.cols[colName]
    local cur = col and self:get(colName, self.roster.self(), key)
    if not cur then
        return nil, "missing"
    end
    cur.ver = nextVersion(cur, self.clock.now(), aboveVer)
    self:emit(col, { kind = cur.deleted and "delete" or "put", rec = cur, prev = cur, source = "local" })
    return cur
end

function Store:newKey()
    self.keySeq = self.keySeq + 1
    return Util.base36(self.clock.now()) .. "-" .. Util.base36(self.keySeq)
end

-- Every record of an author, tombstones included (what SYNC sends).
function Store:authorRecords(colName, author)
    local col = self.cols[colName]
    local out = {}
    local now = self.clock.now()
    for _, rec in pairs((col and col.recs[author]) or {}) do
        if rec.expiresAt > now then
            out[#out + 1] = rec
        end
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end

-- { [author] = hash } over records that are not about to expire.
function Store:authorHashes(colName)
    local col = self.cols[colName]
    local out = {}
    if not col then
        return out
    end
    local horizon = self.clock.now() + Store.HASH_MARGIN
    for author, recs in pairs(col.recs) do
        local h, any = 0, false
        for key, rec in pairs(recs) do
            if rec.expiresAt > horizon then
                h = Util.combine(h, Util.hash(key .. ":" .. rec.ver))
                any = true
            end
        end
        if any then
            out[author] = h
        end
    end
    return out
end

function Store:colHash(colName)
    local h = 0
    for author, ah in pairs(self:authorHashes(colName)) do
        h = Util.combine(h, Util.hash(author .. "=" .. ah))
    end
    return h
end

-- { ["<collection>#<schema>"] = hash } for durable collections; this is what
-- peers compare. The schema is part of the key so that clients on different
-- versions of a collection's format do not try to reconcile it at all.
function Store:hashes()
    local out = {}
    for name, col in pairs(self.cols) do
        if col.policy.replication == "durable" then
            out[name .. "#" .. col.policy.schema] = self:colHash(name)
        end
    end
    return out
end

-- Drop expired records, tombstones included.
function Store:gc()
    local now = self.clock.now()
    for _, col in pairs(self.cols) do
        for author, recs in pairs(col.recs) do
            for key, rec in pairs(recs) do
                if rec.expiresAt <= now then
                    recs[key] = nil
                    self:emit(col, { kind = "expire", rec = rec, source = "gc" })
                end
            end
            if next(recs) == nil then
                col.recs[author] = nil
            end
        end
    end
end

-- Forget an author's ephemeral records that the author has not repeated
-- since `since`. Used after the author starts a new session: whatever they
-- no longer announce is gone on their side (e.g. lost in a crash).
function Store:dropUnseen(author, since)
    for _, col in pairs(self.cols) do
        local recs = col.policy.replication == "ephemeral" and col.recs[author]
        if recs then
            for key, rec in pairs(recs) do
                if rec.receivedAt < since then
                    recs[key] = nil
                    self:emit(col, { kind = "expire", rec = rec, source = "drop" })
                end
            end
            if next(recs) == nil then
                col.recs[author] = nil
            end
        end
    end
end

-- Plain-table snapshot for the Storage port.
function Store:dump()
    local out = {}
    for name, col in pairs(self.cols) do
        local list = {}
        for _, recs in pairs(col.recs) do
            for _, rec in pairs(recs) do
                local copy = Util.copy(rec)
                copy.col = nil
                list[#list + 1] = copy
            end
        end
        out[name] = list
    end
    return out
end

-- Load a snapshot from a previous session. It is a cache: expired records
-- are skipped, and so are other players' ephemeral records (stale by now).
function Store:restore(snapshot)
    local now = self.clock.now()
    local me = self.roster.self()
    for name, list in pairs(snapshot or {}) do
        local col = self.cols[name]
        if col and type(list) == "table" then
            for _, saved in pairs(list) do
                local keep = type(saved) == "table" and type(saved.author) == "string"
                    and type(saved.key) == "string" and type(saved.ver) == "number"
                    and type(saved.expiresAt) == "number" and saved.expiresAt > now
                    and (col.policy.replication ~= "ephemeral" or saved.author == me)
                if keep then
                    local rec = Util.copy(saved)
                    rec.col = name
                    col.recs[rec.author] = col.recs[rec.author] or {}
                    col.recs[rec.author][rec.key] = rec
                end
            end
        end
    end
end
