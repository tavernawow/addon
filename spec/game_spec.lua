local Wow = require("spec.support.wow")

-- The whole addon, loaded as the game loads it, on a stubbed WoW API.

-- A replicated collection for the tests, registered before the kernel starts.
local function withNotes(client)
    client.beforeLogin = function(ns, self)
        local module = ns.kernel:module("t")
        function module:init(ctx)
            self.notes = ctx.store:collection("notes", { replication = "durable", maxBytes = 3000, maxPerAuthor = 40 })
            self.now = ctx.store:collection("now", { replication = "ephemeral", maxTtl = 3600, maxPerAuthor = 40 })
        end
        self.mod = module
    end
    return client
end

test("the addon loads from the toc and starts alone", function()
    local world = Wow.world()
    world:member("Dusty Road", 6, true) -- a guildmate without the addon
    local me = world:client("Tavern Keeper", 3):login()
    world:run(5)
    ok(me.ns.Network.started, "kernel started once the roster arrived")
    eq(me.ns.Roster.selfName, "Tavern Keeper", "full name found by GUID, not UnitName")
    eq(me.ns.kernel.sync.state, "alone")
    local summary = me.ns.Online:summary()
    eq(summary.online, 2)
    eq(summary.withAddon, 1)
end)

test("slash commands and the window work in every network state", function()
    local world = Wow.world()
    local me = world:client("Tavern Keeper", 3):login()
    for _, command in ipairs({ "", "show", "net", "version", "help", "debug", "nonsense", "net" }) do
        me:slash(command)
    end
    world:run(5)
    for _, command in ipairs({ "", "", "net", "show" }) do
        me:slash(command)
    end
    ok(#me.printed > 0)
    ok(me.env.SlashCmdList["TAVERNA"])
    local launcher = me.ns.Shell.launcher
    ok(launcher and launcher.shown, "the launcher button exists and is visible")
    launcher.scripts.OnEnter(launcher)
    launcher.scripts.OnLeave(launcher)
    launcher.scripts.OnClick()
    launcher.scripts.OnDragStart(launcher)
    launcher.scripts.OnDragStop(launcher)
    ok(me.env.TavernaCharDB.launcher, "its position is remembered")
    me:slash("icon")
    eq(me.env.TavernaCharDB.launcher, nil, "and can be reset")
end)

test("two real clients find each other and synchronize", function()
    local world = Wow.world()
    local a = withNotes(world:client("Tavern Keeper", 3))
    local b = withNotes(world:client("Barley Mow", 6))
    a:login()
    world:run(30)
    b:login()
    world:run(30)
    eq(a.ns.kernel.sync.state, "synced")
    eq(b.ns.kernel.sync.state, "synced")
    eq(a.ns.kernel.sync:peers()[1], "Barley Mow")
    eq(a.ns.Online:summary().withAddon, 2)
    local state, peers = b.ns.Network:Status()
    eq(state, "synced")
    eq(peers, 1)
    ok(a.ns.Shell:NetworkText():find("1"), "indicator shows one peer")
end)

test("records travel through the real codec and transport, long ones in chunks", function()
    local world = Wow.world()
    local a = withNotes(world:client("Tavern Keeper", 3))
    local b = withNotes(world:client("Barley Mow", 6))
    a:login()
    b:login()
    world:run(30)
    local long = string.rep("Нагорье Арати — ", 60) -- far beyond one 255-byte message
    ok(a.mod.notes:put("n1", { text = long, n = 7 }))
    ok(a.mod.now:put("g1", { target = "Fozruk" }))
    world:run(15)
    local got = b.mod.notes:get("Tavern Keeper", "n1")
    ok(got, "the long record arrived")
    eq(got.data.text, long)
    eq(got.data.n, 7)
    eq(b.mod.now:get("Tavern Keeper", "g1").data.target, "Fozruk")
end)

test("a latecomer gets durable data from a carrier over whispers", function()
    local world = Wow.world()
    local c = withNotes(world:client("Misty Vale", 6))
    local a = withNotes(world:client("Tavern Keeper", 3))
    local b = withNotes(world:client("Barley Mow", 6))
    a:login()
    b:login()
    world:run(30)
    for i = 1, 12 do
        a.mod.notes:put("n" .. i, { text = "note " .. i })
    end
    world:run(30)
    a:logout()
    world:run(20)
    c:login()
    world:run(60)
    eq(c.ns.kernel.sync.state, "synced")
    eq(#c.mod.notes:query(), 12)
    eq(c.mod.notes:get("Tavern Keeper", "n12").unconfirmed, true)
end)

test("state survives logout through SavedVariables, per guild", function()
    local world = Wow.world()
    local a = withNotes(world:client("Tavern Keeper", 3))
    local b = withNotes(world:client("Barley Mow", 6))
    a:login()
    b:login()
    world:run(30)
    a.mod.notes:put("n1", { text = "raid on Friday" })
    world:run(10)
    a:logout()
    b:logout()
    ok(b.saved.TavernaDB.guilds["Tavern Guild"].store["t.notes"], "written under the guild's name")
    world:run(600)
    b:login()
    world:run(5)
    eq(b.ns.kernel.sync.state, "alone")
    eq(b.mod.notes:get("Tavern Keeper", "n1").data.text, "raid on Friday", "readable from the cache while alone")
    local _, why = b.mod.notes:put("n2", { text = "x" })
    eq(why, "alone", "but writing waits for a sync")
end)

test("a burst of writes is paced under the game throttle and nothing is lost", function()
    local world = Wow.world()
    local a = withNotes(world:client("Tavern Keeper", 3))
    local b = withNotes(world:client("Barley Mow", 6))
    a:login()
    b:login()
    world:run(60)
    for i = 1, 35 do
        ok(a.mod.now:put("g" .. i, { target = "mob " .. i }))
    end
    world:run(90)
    eq(#b.mod.now:query(), 35)
    local throttled = 0
    for _, code in ipairs(a.sendCodes) do
        if code == 3 then
            throttled = throttled + 1
        end
    end
    eq(throttled, 0, "the link never ran into the game's throttle")
end)

test("the online status follows the roster as players come and go", function()
    local world = Wow.world()
    local dot = world:member("Dusty Road", 6, true)
    local a = world:client("Tavern Keeper", 3):login()
    world:run(5)
    eq(a.ns.Online:summary().online, 2)
    dot.online = false
    world:run(20) -- picked up by the next roster poll
    eq(a.ns.Online:summary().online, 1)
end)

test("a guildmate missing from the cached roster is picked up after a refresh", function()
    local world = Wow.world()
    local a = withNotes(world:client("Tavern Keeper", 3)):login()
    world:run(30)
    -- Joined the guild after our last roster refresh.
    local b = withNotes(world:client("Barley Mow", 6)):login()
    world:run(200)
    eq(a.ns.kernel.sync.state, "synced")
    eq(b.ns.kernel.sync.state, "synced")
end)

-- The scenario reported from the game: one player writes a note while the
-- other is offline; the other must get it after coming back.
local function catchUp(tweak)
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    a:login()
    b:login()
    world:run(60)
    a:logout()
    world:run(120)
    b:slash("note made while the other was offline")
    world:run(300)
    if tweak then
        tweak(world, a, b)
    end
    a:login()
    local waited
    for step = 1, 40 do
        world:run(1)
        if not waited and #a.ns.Notes:list() > 0 then
            waited = step
        end
    end
    return waited, a, b
end

test("a note written while the other was offline arrives when they return", function()
    local waited, a = catchUp()
    ok(waited and waited <= 15, "arrived after " .. tostring(waited) .. " s")
    eq(a.ns.Notes:list()[1].unconfirmed, false, "handed over by its author")
end)

test("...even if everything sent in the first seconds after login is lost", function()
    local waited = catchUp(function(world, a)
        local deadline
        a.sendFilter = function()
            deadline = deadline or world.sim.time + 3
            if world.sim.time < deadline then
                return 0 -- the game says "sent", nobody receives it
            end
        end
    end)
    ok(waited and waited <= 25, "arrived after " .. tostring(waited) .. " s")
end)

test("...even if the game cannot deliver whispers at all", function()
    local function noWhispers(channel)
        if channel == "WHISPER" then
            return 12
        end
    end
    local waited = catchUp(function(_, a, b)
        a.sendFilter, b.sendFilter = noWhispers, noWhispers
    end)
    ok(waited and waited <= 15, "arrived after " .. tostring(waited) .. " s")
end)

test("the whisper mode can be switched on and the diagnostics command works", function()
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    a:login()
    a:slash("diag")
    a:slash("whisper")
    b:login()
    b:slash("whisper")
    world:run(30)
    eq(a.ns.kernel.sync.direct, "whisper")
    eq(a.ns.kernel.sync.state, "synced")
    a:slash("note через шёпот")
    a:logout()
    world:run(5)
    a:login()
    world:run(30)
    eq(a.ns.kernel.sync.direct, "whisper", "the choice is remembered")
    a:slash("diag")
    local out = table.concat(a.printed, "\n")
    ok(out:find("notes.note", 1, true))
    ok(out:find("direct: whisper", 1, true))
    ok(out:find("game codes", 1, true))
end)

-- Gatherings through the real UI code paths on the stubbed client.

-- Finds a button the UI created, by its label, and clicks it.
local function click(client, label)
    for _, frame in ipairs(client.frames) do
        local shown, up = true, frame
        while type(up) == "table" do -- a button inside a hidden window cannot be clicked
            shown = shown and up.shown ~= false
            up = rawget(up, "parent")
        end
        if shown and frame.scripts.OnClick and (frame.text == label or (frame.label and frame.label.text == label)) then
            frame.scripts.OnClick(frame)
            return true
        end
    end
    return false
end

test("gatherings: one line to call, a centre window to answer, automatic invitation", function()
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    local c = world:client("Misty Vale", 6)
    a:login()
    a:slash("lfg Fozruk, нужен танк")
    ok(a.printed[#a.printed]:find("Сбор не создан") or a.printed[#a.printed]:find("Загружается"), a.printed[#a.printed])
    b:login()
    c:login()
    world:run(30)

    -- The creator has Fozruk targeted and opens the window: the name is offered.
    a.target = "Fozruk"
    a:slash("show")
    local field
    for _, frame in ipairs(a.frames) do
        if frame.scripts.OnEnterPressed then
            field = frame
        end
    end
    eq(field.text, "Fozruk", "the targeted creature is prefilled")
    field:SetText("Fozruk, нужен танк")
    ok(click(a, "Позвать"))
    eq(field.text, "", "the line is cleared after calling")
    world:run(4)

    ok(table.concat(b.printed, "\n"):find("зовёт — Fozruk, нужен танк (Нагорье Арати)", 1, true), "chat trace")
    eq(#b.sounds, 1, "the call comes with a sound")
    ok(click(b, "Иду"), "the window offers 'I'm in'")
    ok(click(c, "Нет"), "and 'No'")
    world:run(4)

    eq(a.partyInvites[1], "Barley Mow", "whoever said yes is invited at once")
    eq(#a.partyInvites, 1)
    ok(table.concat(b.printed, "\n"):find("придёт приглашение", 1, true))
    eq(c.ns.Lfg:list()[1].dismissed, true)
    eq(b.ns.Shell.badge.text, "")
    eq(c.ns.Shell.badge.text, "", "a declined call no longer counts on the launcher")

    a:slash("lfg")
    ok(table.concat(a.printed, "\n"):find("Откликнулись: Barley Mow", 1, true))
    ok(click(a, "Закрыть"))
    world:run(4)
    eq(#b.ns.Lfg:list(), 0)
    eq(#c.ns.Lfg:list(), 0)
end)

test("gatherings: the call window counts down and goes away by itself", function()
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    a:login()
    b:login()
    world:run(30)
    a:slash("lfg Kovork")
    world:run(10)
    local timer
    for _, text in ipairs(b.texts) do
        if text.text and text.text:find("осталось", 1, true) then
            timer = text
        end
    end
    ok(timer, "a countdown is shown")
    ok(timer.text:find("0:5", 1, true), "about fifty seconds left: " .. timer.text)
    world:run(60)
    ok(not click(b, "Иду"), "the window closed when the time ran out")
    eq(#b.ns.Lfg:list(), 1, "the call itself is still in the list")
    b:slash("join 1")
    world:run(4)
    eq(a.partyInvites[1], "Barley Mow")
end)

test("gatherings: the popup waits while the player is in combat", function()
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    a:login()
    b:login()
    world:run(30)
    b.inCombat = true
    a:slash("lfg Fozruk")
    world:run(10)
    ok(not click(b, "Иду"), "nothing pops up mid-fight")
    ok(table.concat(b.printed, "\n"):find("зовёт — Fozruk", 1, true), "the chat line still appears")
    eq(#b.sounds, 0, "and no sound yet")
    b.inCombat = false
    world:run(4)
    ok(click(b, "Иду"), "shown once the fight is over")
    world:run(4)
    eq(#a.ns.Lfg:list()[1].members, 1)
end)

test("the launcher exists even when the client has no minimap frame", function()
    local world = Wow.world()
    local me = world:client("Tavern Keeper", 3)
    me.noMinimap = true
    me:login()
    ok(me.ns.Shell.launcher and me.ns.Shell.launcher.shown)
end)

test("the launcher badge counts gatherings waiting for an answer", function()
    local world = Wow.world()
    local a = world:client("Tavern Keeper", 3)
    local b = world:client("Barley Mow", 6)
    a:login()
    b:login()
    world:run(30)
    a:slash("lfg Fozruk")
    world:run(4)
    eq(b.ns.Shell.badge.text, "1")
    eq(a.ns.Shell.badge.text, "", "the creator's own gathering does not count")
    b:slash("join 1")
    world:run(1)
    eq(b.ns.Shell.badge.text, "")
end)

test("an older client keeps working next to a newer one and is told to update", function()
    local world = Wow.world()
    local old = world:client("Tavern Keeper", 3)
    local new = world:client("Barley Mow", 6)
    old.version = "0.3.1"
    new.version = "0.4.0"
    old:login()
    new:login()
    world:run(30)
    eq(old.ns.kernel.sync.state, "synced")
    new:slash("lfg Fozruk")
    world:run(4)
    eq(#old.ns.Lfg:list(), 1, "gatherings flow between versions")
    old:slash("show")
    ok(old.ns.Shell.status.text:find("0.4.0", 1, true), "the window says an update is available")
    ok(not (new.ns.Shell.status and new.ns.Shell.status.text or ""):find("Доступна", 1, true))
end)
