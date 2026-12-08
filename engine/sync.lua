local _, ns = ...
local Util = ns.Util

-- Replication protocol and network state.
local Sync = {}
Sync.__index = Sync
ns.Sync = Sync

Sync.PROTOCOL = 1

-- Wire message types.
local HELLO, PUT, DIGEST, SUMMARY, CLAIM, WELCOME, WANT, SYNC, MSG = "H", "P", "D", "S", "C", "W", "N", "Y", "M"

Sync.TICK = 5                  -- housekeeping period, seconds
Sync.GC_EVERY = 30
Sync.EXCHANGE_TIMEOUT = 30     -- silence after which a reconciliation is dropped
Sync.HELLO_FIRST_RETRY = 10    -- the very first HELLO may be lost while logging in
Sync.HELLO_RETRY_PEERS = 30    -- not synced, but somebody is around
Sync.HELLO_RETRY_ALONE = 120   -- not synced and nobody was heard
Sync.HELLO_RETRY_EMPTY = 60    -- synced, but the peer list ran empty
Sync.CLAIM_WINDOW = 3          -- reply delay window; clients without fresh
Sync.CLAIM_PER_PEER = 0.25     -- state wait one window longer, so that the
Sync.CLAIM_WINDOW_MAX = 8      -- fresh one answers first
Sync.DIGEST_PERIOD = { 180, 300 }
Sync.STUCK_BACKOFF = 1800      -- pause before retrying a reconciliation that changed nothing
Sync.REPEAT_PERIOD = { 60, 90 }
Sync.ANNOUNCE_DELAY = { 0, 3 }
Sync.GHOST_GRACE = { 10, 10 }  -- time a new session has to re-announce its gatherings
Sync.AWAY_AFTER = 120          -- author offline this long counts as away
Sync.BATCH = 5                 -- records per PUT / SYNC message
Sync.MAX_BATCH_IN = 50

-- deps: store, transport, codec, clock, timer, roster, random, log, version
function Sync.new(deps)
    local self = setmetatable({}, Sync)
    self.store = deps.store
    self.transport = deps.transport
    self.codec = deps.codec
    self.clock = deps.clock
    self.timer = deps.timer
    self.roster = deps.roster
    self.random = deps.random
    self.log = deps.log
    self.version = deps.version or "0"
    -- How addressed messages travel: "guild" (broadcast carrying the
    -- addressee's name; everyone else ignores it) or "whisper".
    self.direct = deps.direct or "guild"
    self.counts = { rx = {}, tx = {} }

    self.state = "alone"   -- alone | syncing | synced
    self.heard = {}        -- [name] = true: sent us an addon message this session
    self.offlineSince = {} -- [name] = time
    self.away = {}         -- [name] = true
    self.pendingClaims = {} -- [peer] = cancel function
    self.exchanges = {}    -- [peer] = { cols = { [col] = true }, deadline = time }
    self.stuck = {}        -- [peer] = { signature, at }: a difference that survived an exchange
    self.lastSent = {}     -- [record id] = time of the last PUT
    self.putTimers = {}    -- [record id] = true while a delayed PUT is queued
    self.topics = {}       -- [topic] = emitter
    self.cancels = {}
    self.lastHello = -math.huge
    self.ticks = 0
    self.skipDigest = false
    self.confirmedOwn = false
    self.running = false
    self.changes = Util.emitter(function(err) deps.log.warn("net listener:", err) end)
    return self
end

---------------------------------------------------------------------------
-- Public state
---------------------------------------------------------------------------

function Sync:peers()
    local list = {}
    for name in pairs(self.heard) do
        if self.roster.isOnline(name) then
            list[#list + 1] = name
        end
    end
    table.sort(list)
    return list
end

function Sync:isAway(name)
    return self.away[name] or false
end

function Sync:subscribe(fn)
    return self.changes.subscribe(fn)
end

function Sync:setState(state)
    if self.state ~= state then
        self.state = state
        self.changes.emit({ kind = "state", state = state })
        if state == "synced" and not self.confirmedOwn then
            self.confirmedOwn = true
            self:later(Sync.ANNOUNCE_DELAY, function() self:announce("durable", "NORMAL") end)
        end
    end
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function Sync:start()
    self.running = true
    self.me = self.roster.self()
    self.transport.onMessage(function(sender, bytes, channel)
        self:onMessage(sender, bytes, channel)
    end)
    self.roster.onChange(function()
        if self.running then
            self:onRoster()
        end
    end)
    self.cancels[#self.cancels + 1] = self.store:subscribeAll(function(change)
        if change.source == "local" then
            self:markDirty(change.rec)
        end
    end)
    self.cancels[#self.cancels + 1] = self.timer.every(Sync.TICK, function() self:tick() end)
    self:loop(Sync.DIGEST_PERIOD, function() self:sendDigest() end)
    self:loop(Sync.REPEAT_PERIOD, function() self:announce("ephemeral", "NORMAL") end)
    self:sendHello()
    self.cancels[#self.cancels + 1] = self.timer.after(Sync.HELLO_FIRST_RETRY, function()
        if self.running and self.state == "alone" then
            self:sendHello()
        end
    end)
    -- Gatherings of ours that survived a relog are published again right away.
    self:later(Sync.ANNOUNCE_DELAY, function() self:announce("ephemeral", "NORMAL") end)
end

function Sync:stop()
    self.running = false
    for _, cancel in ipairs(self.cancels) do
        cancel()
    end
    self.cancels = {}
    for _, cancel in pairs(self.pendingClaims) do
        cancel()
    end
    self.pendingClaims = {}
end

function Sync:later(range, fn)
    local cancel = self.timer.after(self.random.uniform(range[1], range[2]), function()
        if self.running then
            fn()
        end
    end)
    self.cancels[#self.cancels + 1] = cancel
    return cancel
end

function Sync:loop(range, fn)
    local function step()
        fn()
        self:later(range, step)
    end
    self:later(range, step)
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

function Sync:send(kind, body, target, prio)
    self.counts.tx[kind] = (self.counts.tx[kind] or 0) + 1
    local bytes = self.codec.encode({ v = Sync.PROTOCOL, t = kind, b = body, to = target })
    if not target then
        self.transport.broadcast(bytes, prio or "NORMAL")
    elseif self.direct == "whisper" then
        -- Whispering an offline player makes the game print an error to the
        -- sender, so only players the roster shows online are addressed.
        if self.roster.isOnline(target) then
            self.transport.whisper(target, bytes, prio or "NORMAL")
        end
    else
        self.transport.broadcast(bytes, prio or "NORMAL")
    end
end

local function toWire(rec, withAuthor)
    return {
        c = rec.col,
        k = rec.key,
        v = rec.ver,
        e = rec.expiresAt,
        d = rec.deleted and true or nil,
        x = rec.data,
        a = withAuthor and rec.author or nil,
    }
end

local function fromWire(w, schema)
    if type(w) ~= "table" then
        return nil
    end
    return {
        col = w.c,
        key = w.k,
        ver = w.v,
        expiresAt = w.e,
        deleted = w.d and true or nil,
        data = w.x,
        author = w.a,
        schema = schema,
    }
end

function Sync:sendPut(recs, prio)
    for from = 1, #recs, Sync.BATCH do
        local batch = {}
        for i = from, math.min(from + Sync.BATCH - 1, #recs) do
            local rec = recs[i]
            local w = toWire(rec, false)
            w.s = self.store:policy(rec.col).schema
            batch[#batch + 1] = w
            self.lastSent[rec.col .. "\0" .. rec.key] = self.clock.now()
        end
        self:send(PUT, { r = batch }, nil, prio)
    end
end

-- A local write: publish it, but no more often than the collection allows.
function Sync:markDirty(rec)
    local policy = self.store:policy(rec.col)
    if policy.replication == "local" then
        return
    end
    local id = rec.col .. "\0" .. rec.key
    local now = self.clock.now()
    local due = (self.lastSent[id] or -math.huge) + policy.minInterval
    if due <= now then
        self:sendPut({ rec }, "ALERT")
    elseif not self.putTimers[id] then
        self.putTimers[id] = true
        local col, key = rec.col, rec.key
        self.cancels[#self.cancels + 1] = self.timer.after(due - now, function()
            self.putTimers[id] = nil
            local latest = self.store:get(col, self.me, key)
            if latest and self.running then
                self:sendPut({ latest }, "NORMAL")
            end
        end)
    end
end

-- Re-publish own records of one replication class, tombstones included.
function Sync:announce(replication, prio)
    local recs = {}
    for _, name in ipairs(self.store:collections()) do
        if self.store:policy(name).replication == replication then
            for _, rec in ipairs(self.store:authorRecords(name, self.me)) do
                recs[#recs + 1] = rec
            end
        end
    end
    if #recs > 0 then
        self:sendPut(recs, prio)
    end
end

function Sync:sendHello()
    self.lastHello = self.clock.now()
    self:send(HELLO, { a = self.version, h = self.store:hashes() })
end

function Sync:sendDigest()
    if self.skipDigest then
        self.skipDigest = false
        return
    end
    if self.state == "synced" and #self:peers() > 0 then
        self:send(DIGEST, { h = self.store:hashes() }, nil, "BULK")
    end
end

---------------------------------------------------------------------------
-- Housekeeping
---------------------------------------------------------------------------

function Sync:tick()
    self.ticks = self.ticks + 1
    if self.ticks % math.floor(Sync.GC_EVERY / Sync.TICK) == 0 then
        self.store:gc()
    end
    local now = self.clock.now()

    for peer, exchange in pairs(self.exchanges) do
        if exchange.deadline <= now then
            self.exchanges[peer] = nil
        end
    end
    if self.state == "syncing" and next(self.exchanges) == nil then
        self:setState("alone")
    end

    for name, since in pairs(self.offlineSince) do
        if not self.away[name] and now - since >= Sync.AWAY_AFTER then
            self.away[name] = true
            self.changes.emit({ kind = "away", name = name })
        end
    end

    local sinceHello = now - self.lastHello
    local peers = #self:peers()
    if self.state == "synced" then
        if peers == 0 and sinceHello >= Sync.HELLO_RETRY_EMPTY then
            self:sendHello()
        end
    elseif next(self.exchanges) == nil then
        local wait = peers > 0 and Sync.HELLO_RETRY_PEERS or Sync.HELLO_RETRY_ALONE
        if sinceHello >= wait then
            self:sendHello()
        end
    end
end

function Sync:onRoster()
    local now = self.clock.now()
    for name in pairs(self.heard) do
        if self.roster.isOnline(name) then
            self.offlineSince[name] = nil
            if self.away[name] then
                self.away[name] = nil
                self.changes.emit({ kind = "back", name = name })
            end
        elseif not self.offlineSince[name] then
            self.offlineSince[name] = now
        end
    end
    for peer, cancel in pairs(self.pendingClaims) do
        if not self.roster.isOnline(peer) then
            cancel()
            self.pendingClaims[peer] = nil
        end
    end
    for peer in pairs(self.exchanges) do
        if not self.roster.isOnline(peer) then
            self.exchanges[peer] = nil
        end
    end
    if self.state == "syncing" and next(self.exchanges) == nil then
        self:setState("alone")
    end
    self.changes.emit({ kind = "peers" })
end

function Sync:heardFrom(name)
    if not self.heard[name] then
        self.heard[name] = true
        self.changes.emit({ kind = "peers" })
    end
end

---------------------------------------------------------------------------
-- Reconciliation of durable collections
---------------------------------------------------------------------------

-- Collections both sides know and whose hashes differ.
local function diffCols(mine, theirs)
    local out = {}
    if type(theirs) ~= "table" then
        return out
    end
    for key, hash in pairs(mine) do
        if theirs[key] ~= nil and theirs[key] ~= hash then
            out[#out + 1] = (key:gsub("#%d+$", "")) -- keys are "<collection>#<schema>"
        end
    end
    table.sort(out)
    return out
end

-- Identifies one particular disagreement: which collections differ and how.
local function mismatchSignature(mine, theirs)
    local parts = {}
    for key, hash in pairs(mine) do
        if type(theirs) == "table" and theirs[key] ~= nil and theirs[key] ~= hash then
            parts[#parts + 1] = key .. ":" .. hash .. ":" .. tostring(theirs[key])
        end
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

-- Authors whose records the other side has and we may lack or hold stale.
-- Authors only we know are skipped: the other side asks for those itself.
local function wantedAuthors(mine, theirs)
    local out = {}
    for author, hash in pairs(theirs) do
        if type(author) == "string" and mine[author] ~= hash then
            out[#out + 1] = author
        end
    end
    table.sort(out)
    return out
end

function Sync:beginExchange(peer, cols)
    local exchange = self.exchanges[peer] or { cols = {} }
    for _, col in ipairs(cols) do
        exchange.cols[col] = true
    end
    exchange.deadline = self.clock.now() + Sync.EXCHANGE_TIMEOUT
    self.exchanges[peer] = exchange
    if self.state ~= "synced" then
        self:setState("syncing")
    end
end

function Sync:touchExchange(peer)
    local exchange = self.exchanges[peer]
    if exchange then
        exchange.deadline = self.clock.now() + Sync.EXCHANGE_TIMEOUT
    end
end

function Sync:colDone(peer, col)
    local exchange = self.exchanges[peer]
    if not exchange then
        return
    end
    exchange.cols[col] = nil
    if next(exchange.cols) == nil then
        self.exchanges[peer] = nil
        self:setState("synced")
    end
end

-- Answer a HELLO or a mismatching DIGEST, unless somebody else does first.
function Sync:scheduleClaim(peer, theirHashes)
    if self.pendingClaims[peer] or self.exchanges[peer] then
        return
    end
    -- The more clients may answer, the wider the window, so that the first
    -- CLAIM has time to reach the others and only one of them replies.
    local window = math.min(Sync.CLAIM_WINDOW_MAX, Sync.CLAIM_WINDOW + Sync.CLAIM_PER_PEER * #self:peers())
    local range = self.state == "synced" and { 0, window } or { window, 2 * window }
    self.pendingClaims[peer] = self:later(range, function()
        self.pendingClaims[peer] = nil
        self:claim(peer, theirHashes)
    end)
end

function Sync:claim(peer, theirHashes)
    if not self.roster.isOnline(peer) then
        return
    end
    local mine = self.store:hashes()
    self:send(CLAIM, { to = peer })
    self:send(WELCOME, { h = mine }, peer)
    local cols = diffCols(mine, theirHashes)
    if #cols == 0 then
        self:setState("synced") -- our state already matches a live peer
    else
        self:beginExchange(peer, cols)
    end
end

local handlers = {}

handlers[HELLO] = function(self, sender, body, direct)
    if direct then
        return
    end
    if Util.versionNewer(body.a, self.version) and not self.newerVersion then
        self.newerVersion = body.a
        self.changes.emit({ kind = "newer_version", version = body.a })
    end
    self:later(Sync.ANNOUNCE_DELAY, function() self:announce("ephemeral", "NORMAL") end)
    -- The sender began a new session and re-announces what it still has;
    -- its gatherings that are not repeated in time are dropped as ghosts.
    local helloAt = self.clock.now()
    self:later(Sync.GHOST_GRACE, function() self.store:dropUnseen(sender, helloAt) end)
    -- A returning client restarts any reconciliation with it from scratch.
    self.exchanges[sender] = nil
    self:scheduleClaim(sender, body.h)
end

handlers[DIGEST] = function(self, sender, body, direct)
    if direct then
        return
    end
    local mine = self.store:hashes()
    if #diffCols(mine, body.h) == 0 then
        self.skipDigest = true
        if next(self.exchanges) == nil then
            self:setState("synced")
        end
        return
    end
    -- If reconciling with this client already failed to remove exactly this
    -- difference (e.g. its version rejects records ours accepts), do not
    -- repeat the same exchange every few minutes.
    local signature = mismatchSignature(mine, body.h)
    local stuck = self.stuck[sender]
    local now = self.clock.now()
    if stuck and stuck.signature == signature and now - stuck.at < Sync.STUCK_BACKOFF then
        return
    end
    self.stuck[sender] = { signature = signature, at = now }
    self:scheduleClaim(sender, body.h)
end

handlers[CLAIM] = function(self, _, body, direct)
    if direct then
        return
    end
    local cancel = self.pendingClaims[body.to]
    if cancel then
        cancel()
        self.pendingClaims[body.to] = nil
    end
end

handlers[WELCOME] = function(self, sender, body, direct)
    if not direct then
        return
    end
    local cols = diffCols(self.store:hashes(), body.h)
    if #cols == 0 then
        if next(self.exchanges) == nil then
            self:setState("synced")
        end
        return
    end
    self:beginExchange(sender, cols)
    for _, col in ipairs(cols) do
        self:send(SUMMARY, { c = col, a = self.store:authorHashes(col), r = true }, sender, "BULK")
    end
end

handlers[SUMMARY] = function(self, sender, body, direct)
    local policy = self.store:policy(body.c)
    if not direct or not policy or policy.replication ~= "durable" or type(body.a) ~= "table" then
        return
    end
    local mine = self.store:authorHashes(body.c)
    if body.r then
        self:send(SUMMARY, { c = body.c, a = mine }, sender, "BULK")
    end
    local authors = wantedAuthors(mine, body.a)
    if #authors > 0 then
        self:beginExchange(sender, { body.c })
        self:send(WANT, { c = body.c, a = authors }, sender, "BULK")
    else
        self:touchExchange(sender)
        self:colDone(sender, body.c)
    end
end

handlers[WANT] = function(self, sender, body, direct)
    local policy = self.store:policy(body.c)
    if not direct or not policy or policy.replication ~= "durable" or type(body.a) ~= "table" then
        return
    end
    local recs = {}
    for i, author in ipairs(body.a) do
        if i > 200 then
            break
        end
        for _, rec in ipairs(self.store:authorRecords(body.c, author)) do
            recs[#recs + 1] = toWire(rec, true)
        end
    end
    if #recs == 0 then
        self:send(SYNC, { c = body.c, r = {}, l = true }, sender, "BULK")
        return
    end
    for from = 1, #recs, Sync.BATCH do
        local batch = {}
        for i = from, math.min(from + Sync.BATCH - 1, #recs) do
            batch[#batch + 1] = recs[i]
        end
        local last = from + Sync.BATCH > #recs
        self:send(SYNC, { c = body.c, s = policy.schema, r = batch, l = last or nil }, sender, "BULK")
    end
end

handlers[SYNC] = function(self, sender, body, direct)
    local policy = self.store:policy(body.c)
    if not direct or not policy or policy.replication ~= "durable" or type(body.r) ~= "table" then
        return
    end
    for i, w in ipairs(body.r) do
        if i > Sync.MAX_BATCH_IN then
            break
        end
        local rec = fromWire(w, body.s)
        if rec then
            rec.col = body.c
            if rec.author == sender then
                -- First hand after all: the game server vouches for the sender.
                self.store:accept(rec, "put")
            else
                self:acceptRelayed(rec)
            end
        end
    end
    self:touchExchange(sender)
    if body.l then
        self:colDone(sender, body.c)
    end
end

handlers[PUT] = function(self, sender, body, direct)
    if direct or type(body.r) ~= "table" then
        return
    end
    for i, w in ipairs(body.r) do
        if i > Sync.MAX_BATCH_IN then
            break
        end
        local rec = fromWire(w, type(w) == "table" and w.s or nil)
        if rec then
            rec.author = sender -- the game server vouches for the sender; any "a" field is ignored
            local _, reason = self.store:accept(rec, "put")
            if reason and reason ~= "stale" then
                self.log.debug("PUT rejected:", sender, tostring(rec.col), reason)
            end
        end
    end
end

handlers[MSG] = function(self, sender, body, direct)
    local topic = self.topics[body.t]
    if topic then
        topic.emit(sender, body.x, direct and "WHISPER" or "GUILD")
    end
end

-- A record relayed by a third party. Our own records get special care:
-- nobody else may move them forward.
function Sync:acceptRelayed(rec)
    if rec.author ~= self.me then
        local _, reason = self.store:accept(rec, "sync")
        if reason and reason ~= "stale" then
            self.log.debug("SYNC rejected:", tostring(rec.author), tostring(rec.col), reason)
        end
        return
    end
    if type(rec.key) ~= "string" or type(rec.ver) ~= "number" then
        return
    end
    local mine = self.store:get(rec.col, self.me, rec.key)
    if not mine then
        self.store:accept(rec, "recover") -- we lost it (crash); take it back
    elseif rec.ver > mine.ver and rec.ver <= self.clock.now() + ns.Store.SKEW then
        self.store:reassert(rec.col, rec.key, rec.ver)
    end
end

function Sync:onMessage(sender, bytes, channel)
    if not self.running or sender == self.me or not self.roster.isMember(sender) then
        return
    end
    local envelope = self.codec.decode(bytes)
    if type(envelope) ~= "table" or type(envelope.v) ~= "number" or type(envelope.b) ~= "table" then
        return
    end
    if envelope.v > Sync.PROTOCOL then
        if not self.outdated then
            self.outdated = true
            self.changes.emit({ kind = "outdated" })
        end
        return
    end
    self:heardFrom(sender)
    -- A message is "direct" when it names an addressee, whichever channel
    -- carried it. Unaddressed traffic is only trusted from the guild channel.
    local direct = envelope.to ~= nil
    if direct then
        if envelope.to ~= self.me then
            return
        end
    elseif channel ~= "GUILD" then
        return
    end
    self.counts.rx[envelope.t] = (self.counts.rx[envelope.t] or 0) + 1
    local handler = handlers[envelope.t]
    if handler then
        handler(self, sender, envelope.b, direct)
    end
end

---------------------------------------------------------------------------
-- Stateless messages for modules (ctx.bus)
---------------------------------------------------------------------------

function Sync:publish(topic, body)
    self:send(MSG, { t = topic, x = body })
end

function Sync:sendTo(name, topic, body)
    self:send(MSG, { t = topic, x = body }, name)
end

function Sync:subscribeTopic(topic, fn)
    if not self.topics[topic] then
        self.topics[topic] = Util.emitter(function(err) self.log.warn("bus listener:", topic, err) end)
    end
    return self.topics[topic].subscribe(fn)
end
