# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Taverna is a guild addon for the "WoW Forever" client (interface 16001, Lua 5.1). It has no server: clients replicate shared state peer-to-peer through addon messages on the guild channel. Not every guildmate runs the addon, so "nobody else is online with it" is a normal state the code must handle.

The game cannot be run from here. All verification happens outside it, on a network simulator and on a stubbed game client; anything touching real UI widgets or game API is unverified until a human tests it in the game. Say so when reporting such changes.

## Commands

```sh
scripts/test.sh              # all specs + luacheck (needs luajit and luacheck)
luajit spec/run.lua          # specs only
luajit spec/run.lua lfg      # only spec files whose name contains "lfg"
scripts/package.sh           # tests, then builds .release/Taverna-<version>.zip
scripts/version.sh           # version from taverna.toc; --check vX.Y.Z compares a tag
scripts/link.sh              # symlink the repo into the game's AddOns folder
```

Run everything from the repo root: specs load files by relative path. There is no way to run a single `test(...)` case; filter by file name, or temporarily narrow the file.

Specs use a home-grown runner (`spec/run.lua`) exposing three globals: `test(name, fn)`, `eq(actual, expected, msg)`, `ok(value, msg)`. A new spec file must be added to the `SPECS` list in `spec/run.lua`.

`scripts/test.sh` runs luacheck twice: once with `--no-config --std lua51` over `engine/` and `modules/*/domain.lua` (so any WoW global there is an error), and once over the whole repo with `.luacheckrc`. A new WoW global used in game-side code must be declared in `.luacheckrc`.

## Releasing

Bump `## Version` in `taverna.toc`, commit, then push a tag `v<same version>` to `master`. `.github/workflows/release.yml` checks the tag against the toc, runs the tests, builds the zip and publishes a GitHub release. `ci.yml` does tests + package on pushes to `master` and on PRs.

The archive contains only files listed in `taverna.toc` (plus the toc itself), so a new source file is not shipped, nor loaded by the game or by `spec/game_spec.lua`, until it is added there. Paths in the toc use backslashes and must match the real file-name case.

## Architecture

Hexagonal. Dependencies point one way: game-side adapters and UI → modules → engine → ports.

**Loading.** There is no `require`. The game loads files in `taverna.toc` order and passes each `(addonName, ns)`; every file starts with `local _, ns = ...` and hangs its exports on the shared `ns` table (`ns.Store`, `ns.Sync`, `ns.Kernel`, `ns.Lfg`, ...). Load order is therefore dependency order.

**Pure vs game-side.** `engine/` and `modules/*/domain.lua` are plain Lua 5.1 with no WoW API (no `bit` library either: hashes combine by addition mod 2^32). Everything they need from the outside world arrives as a port. Game API lives only in `adapters/`, `core/`, `ui/`, `bootstrap.lua` and the non-domain files of a module (`ui.lua`, `party_wow.lua`).

**Engine** (`engine/`):
- `store.lua` — replicated state. A record is `(collection, author, key)` with exactly one writer, its author; the highest `ver` wins, and `ver = max(prev + 1, server time)` so it survives losing local state. Deletes are tombstones. Each collection has a policy (`replication`: `local` / `ephemeral` / `durable`, `schema`, TTL, per-author limits, `writeRank`, `requires`, `validate`). `Store:accept` is the single merge rule for every source (`local`, `put`, `sync`, `recover`).
- `sync.lua` — the wire protocol and the network state machine (`alone` → `syncing` → `synced`). Ephemeral records are sent only by their author (`PUT`, re-announced periodically and on others' `HELLO`). Durable records are reconciled by comparing hashes: `HELLO`/`DIGEST` → one responder wins via `CLAIM` → `WELCOME` → `SUMMARY` → `WANT` → `SYNC`. A record's author in a `PUT` is always the message sender as reported by the game, never a field in the message; records relayed by a third party are marked `unconfirmed`.
- `kernel.lua` — module registry and the `ctx` object, the only thing a module gets (`ctx.store`, `ctx.bus`, `ctx.events`, `ctx.net`, `ctx.roster`, `ctx.clock`, `ctx.timer`, `ctx.settings`, `ctx.identity`). It also enforces a collection's `requires`: writes return `nil, "alone"` / `nil, "not_synced"` when the network state does not allow them; deleting an own record is always allowed.
- `codec.lua`, `link.lua` — message serializer, and framing plus a priority send queue paced to the game's throttle (ten messages at once, then one per second; the game silently truncates text over 255 bytes).

**Ports** are plain tables of functions called with a dot (`clock.now()`, `roster.isOnline(name)`); `ctx` facades are objects called with a colon (`ctx.net:state()`, `col:put(...)`). Game implementations are in `adapters/`; test implementations are in `spec/support/sim.lua`.

**Modules** (`modules/<name>/`): `domain.lua` registers with `ns.kernel:module("<name>")`, declares collections in `init(ctx)`, and exposes queries and commands; it announces changes through `ctx.events`. `ui.lua` adds a tab, status/badge sources and slash commands to the shell and calls the domain. Modules never reference each other or the transport. `lfg` (gatherings) is the main feature, `online` is a module with no replicated state, `notes` is a debug module for exercising both replication classes in the game.

**Startup.** `bootstrap.lua` builds `ns.kernel` at file load so modules can register, but starts it only once the guild roster has arrived and the player's own full name is known. `core/` is a thin pre-existing skeleton (namespace, event bus, SavedVariables, slash dispatcher) with its own `ns:NewModule` lifecycle (`OnInitialize` / `OnEnable`), which `bootstrap.lua` and `ui/shell.lua` use; feature modules use the kernel instead.

## Tests

- `spec/support/sim.lua` — network simulator: virtual time, shared roster, message loss and latency, the game's throttle, logins, logouts and crashes (`node:logout(true)` skips saving). `spec/support/guild.lua` builds a small test guild on it.
- `spec/support/wow.lua` — a stubbed game client that loads the whole addon in toc order into a sandbox, with several clients sharing one world. `spec/game_spec.lua` drives real adapters, UI code paths and slash commands through it. Widgets are permissive mocks, so these tests catch runtime errors and logic, not how anything looks.
- `spec/converge_spec.lua` runs randomized scenarios and asserts that online clients end up with identical state. A change to `store.lua` or `sync.lua` should keep it green.

## Facts about the game client

Measured in the real client; the code and the stubs depend on them:

- A character name is two words ("First Last") with no realm suffix. `UnitName("player")` returns only the first word; the own full name is found by matching `UnitGUID` against the guild roster.
- `C_ChatInfo.SendAddonMessage` returns a result code: 0 success, 3 throttled, 11 lockdown, 12 target offline.
- The cached roster's online flags lag by many seconds, so a fresh addon message counts as proof that its sender is online (`adapters/roster.lua`).
- Subscribing to combat-log events is forbidden to addons and pops a blocking error dialog. `pcall` does not prevent that dialog, so never probe protected API speculatively in shipped code.
- Addressed protocol messages travel over the guild channel with a `to` field by default; whisper delivery between two players is unconfirmed and stays behind `/tav whisper`.

## Conventions

- Players update by hand at different times, so mixed versions are always present. Changing what a collection's records contain or what its `validate` accepts requires bumping that collection's `schema` (clients on different schemas neither exchange nor reconcile it). Add features as new fields, collections or message types; unknown ones are ignored by older clients. Avoid bumping `Sync.PROTOCOL`: older clients stop hearing newer ones.
- User-facing strings go through `ns.L` and must be added to both `locales/enUS.lua` and `locales/ruRU.lua`. Code comments are in English.
- Most players are not technical: every feature needs to be reachable from the window and the on-screen button, with slash commands only as a fallback.
- Test fixtures use invented character and guild names; do not paste real names or probe logs from the game into the repo (`logs/` is git-ignored for that reason).
