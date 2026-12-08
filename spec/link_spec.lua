local Sim = require("spec.support.sim")

local function engine()
    return Sim.loadEngine()
end

test("codec round-trips protocol-shaped values", function()
    local Codec = engine().Codec
    local value = {
        v = 1, t = "P",
        b = { r = { { c = "lfg.now", k = "k3f9-1", v = 1796700000, e = 1796703600, d = true,
            x = { kind = "mobs", target = "Fozruk", zone = "Нагорье Арати", need = { tank = 1, heal = 0 } } } } },
        h = 4294967295, f = 0.25, neg = -17, flag = false, list = { "a", "b", "c" },
    }
    local text = Codec.encode(value)
    local back = Codec.decode(text)
    eq(Sim.codec.encode(back), Sim.codec.encode(value))
    ok(not text:find("%z"), "no NUL bytes on the wire")
    ok(#text < #Sim.codec.encode(value), "more compact than a Lua literal")
end)

test("codec strips NUL bytes and keeps colons and delimiters inside strings", function()
    local Codec = engine().Codec
    eq(Codec.decode(Codec.encode({ s = "a\0b" })).s, "ab")
    local tricky = "s3:x;]}{[ i5; \"quoted\""
    eq(Codec.decode(Codec.encode({ tricky })) [1], tricky)
    eq(Codec.decode(Codec.encode("")), "")
end)

test("codec returns nil for malformed input instead of failing", function()
    local Codec = engine().Codec
    local good = Codec.encode({ v = 1, t = "H", b = { a = "0.1.0", h = { ["lfg.planned"] = 12345 } } })
    for cut = 1, #good - 1 do
        eq(Codec.decode(good:sub(1, cut)), nil, "truncated at " .. cut)
    end
    for _, bad in ipairs({ "", "x", "s99:short", "i12", "[[[[[[[[[[[[[[[[[[[[", "{i1;", "Tgarbage", "s-1:", 42 }) do
        eq(Codec.decode(bad), nil)
    end
    local seed = 7
    for _ = 1, 300 do
        local chars = {}
        for i = 1, 40 do
            seed = (seed * 1103515245 + 12345) % 2147483648
            chars[i] = string.char(seed % 96 + 32)
        end
        Codec.decode(table.concat(chars)) -- must not raise
    end
end)

-- A link between two endpoints with a scripted raw channel.
local function pair(opts)
    opts = opts or {}
    local ns = engine()
    local sim = Sim.new()
    local env = { sim = sim, raw = {}, results = opts.results or {} }
    local function make(name, peer)
        return ns.Link.new({
            now = function() return sim.time end,
            timer = { after = function(sec, fn) return sim:schedule(sec, fn) end },
            log = { debug = function() end },
            sendRaw = function(text, channel, target)
                local scripted = table.remove(env.results, 1)
                if scripted and scripted ~= "ok" then
                    return scripted
                end
                env.raw[#env.raw + 1] = { at = sim.time, text = text, channel = channel, target = target }
                if not opts.blackhole then
                    sim:schedule(0.1, function() env[peer]:receive(name, text, channel) end)
                end
                return "ok"
            end,
        })
    end
    env.a = make("A", "b")
    env.b = make("B", "a")
    env.got = {}
    env.b:onMessage(function(sender, bytes, channel) env.got[#env.got + 1] = { sender, bytes, channel } end)
    env.Link = ns.Link
    return env
end

test("link delivers short messages in one frame", function()
    local env = pair()
    env.a:broadcast("hello", "NORMAL")
    env.sim:run(1)
    eq(#env.raw, 1)
    eq(env.got[1][1], "A")
    eq(env.got[1][2], "hello")
    eq(env.got[1][3], "GUILD")
end)

test("link splits long messages, never exceeds the game limit, and reassembles them", function()
    local env = pair()
    local long = string.rep("абв-", 200) -- 1400 bytes
    env.a:whisper("B", long, "BULK")
    env.sim:run(10)
    ok(#env.raw >= 6)
    for _, frame in ipairs(env.raw) do
        ok(#frame.text <= env.Link.MAX_TEXT, "frame of " .. #frame.text .. " bytes")
        eq(frame.target, "B")
    end
    eq(#env.got, 1)
    eq(env.got[1][2], long)
    eq(env.got[1][3], "WHISPER")
end)

test("link paces sends to the throttle: a burst, then one per second", function()
    local env = pair({ blackhole = true })
    for i = 1, 30 do
        env.a:broadcast("m" .. i, "NORMAL")
    end
    env.sim:run(0.5)
    eq(#env.raw, env.Link.BURST)
    env.sim:run(10)
    ok(#env.raw >= env.Link.BURST + 9 and #env.raw <= env.Link.BURST + 11, "sent " .. #env.raw)
    env.sim:run(30)
    eq(#env.raw, 30, "nothing is lost, only delayed")
end)

test("link sends urgent messages before queued bulk ones", function()
    local env = pair({ blackhole = true })
    for i = 1, 20 do
        env.a:broadcast("bulk" .. i, "BULK")
    end
    env.a:broadcast("click", "ALERT")
    env.sim:run(1.5)
    eq(env.raw[#env.raw].text, "Sclick", "the user's action jumps the queue")
end)

test("link retries when the game reports throttling or lockdown, and drops hard failures", function()
    local env = pair({ results = { "throttle", "ok", "retry", "retry", "ok", "fail" } })
    env.a:broadcast("one", "NORMAL")
    env.a:broadcast("two", "NORMAL")
    env.a:broadcast("three", "NORMAL")
    env.sim:run(1)
    eq(#env.got, 0, "held back after the throttle code")
    env.sim:run(30)
    eq(#env.got, 2)
    eq(env.got[1][2], "one")
    eq(env.got[2][2], "two")
    eq(env.a.stats.dropped, 1, "a hard failure (e.g. target offline) is not retried")
end)

test("link ignores orphan chunks and unknown frames", function()
    local env = pair()
    env.b:receive("A", "Mzzmiddle", "GUILD")
    env.b:receive("A", "Lzzend", "GUILD")
    env.b:receive("A", "?what", "GUILD")
    env.b:receive("A", "", "GUILD")
    eq(#env.got, 0)
    -- Chunks from different senders with the same id do not mix.
    env.b:receive("A", "F01aaa", "GUILD")
    env.b:receive("C", "F01ccc", "GUILD")
    env.b:receive("A", "L01AAA", "GUILD")
    eq(env.got[1][2], "aaaAAA")
end)
