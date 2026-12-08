# Taverna

English · [Русский](README.ru.md)

Serverless guild addon for WoW Forever: call your guildmates to a group in one line, see who's online, and stay in sync peer-to-peer over the guild channel.

There is no backend. Each client keeps its own copy of the guild's shared state and exchanges it with other clients through addon messages. Not everyone has to install it: Taverna knows which guildmates online are running it and tells you plainly when there is nobody to call.

## Features

- **Gatherings.** Type one line, such as "Fozruk, need a tank", and press **Call**. Guildmates with the addon get a window in the middle of the screen, with a sound and two buttons: **I'm in** and **No**. Whoever says yes is invited to your group automatically.
- **Guild online.** Who is in the game right now, with level and zone. Guildmates running the addon are marked.
- **On-screen button.** The Taverna square opens the window and shows how many gatherings are waiting for your answer. Drag it wherever you like.

## Installation

1. Download `Taverna-<version>.zip` from [Releases](../../releases).
2. Extract it into `World of Warcraft/_forever_/Interface/AddOns/`, so that you end up with `AddOns/Taverna`.
3. Restart the game and make sure Taverna is enabled in the addon list.

To update, extract the new archive over the old folder. When a guildmate runs a newer version, the addon says so in chat and in the window title.

## Usage

Click the Taverna button on your screen. If you cannot see it, type `/tav icon` and it will appear in the middle of the screen.

Everything in the window is also available as a chat command:

| Command | What it does |
|---|---|
| `/tav` | Open or close the window |
| `/tav lfg` | List gatherings |
| `/tav lfg <text>` | Call the guild |
| `/tav join <number>` | Answer a gathering |
| `/tav lfg close` | Close your gatherings |
| `/tav net` | Addon network status |
| `/tav diag` | Diagnostics for a bug report |
| `/tav help` | All commands |

The interface is available in English and Russian and follows the game client's language.

## Troubleshooting

Turn on Lua error display with `/console scriptErrors 1`, repeat what you were doing, and open an [issue](../../issues) with the error text and the output of `/tav diag`.

## How it works

- **Transport.** Addon messages on the guild channel. The game server guarantees that only guild members receive them and that the sender's name is genuine.
- **Data model.** Every record has exactly one writer, its author, and the highest version wins. This makes merging trivial and independent of message order.
- **Two kinds of data.** Short-lived records (a gathering happening now) are sent only by their author. Long-lived records are carried by everyone who has them, so they reach players who log in after the author has left.
- **Network state.** A client that has not yet reached any other client treats its data as a stale cache and blocks actions that need the network until it has synchronized.
- **Throttling.** Outgoing messages are queued and paced to the limit measured in the game client: ten at once, then one per second.

## Development

The core (`engine/`) and the module logic (`modules/*/domain.lua`) are plain Lua with no game API calls. They are tested outside the game: on a network simulator with message loss, logins, logouts and crashes, and on a stubbed game client that loads the whole addon in `taverna.toc` order.

```sh
scripts/test.sh        # tests and linter (requires luajit and luacheck)
scripts/package.sh     # tests, then builds .release/Taverna-<version>.zip
scripts/link.sh        # symlinks the working copy into the game's AddOns folder
```

Layout:

| Path | Contents |
|---|---|
| `engine/` | Replicated store, sync protocol, module kernel, codec, send queue |
| `adapters/` | Game-side implementations of the engine's ports |
| `modules/` | Features: `lfg` (gatherings), `online`, `notes` (debug) |
| `ui/` | Window, tabs, on-screen button |
| `core/` | Addon namespace, events, saved variables, slash commands |
| `spec/` | Tests, the network simulator and the game client stub |

### Releasing

1. Bump `## Version` in `taverna.toc`.
2. Commit and push a tag with the same number: `git tag v0.5.0 && git push origin master v0.5.0`.

GitHub Actions runs the tests, builds the archive and publishes it under Releases. The release stops if the tag does not match the version in `taverna.toc`.

Players do not update at the same time, so versions are always mixed. When you change what a collection's records contain or what its validator accepts, bump that collection's `schema`; add new features as new fields, collections or message types rather than changing existing ones.
