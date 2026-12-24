# Architecture

Hatysa splits *Master of Orion* (2016) into two cooperating processes plus a one-time setup pipeline, all shipped inside a single macOS bundle (`Hatysa.app`). The native Mac app owns every screen, animation, and sound; a headless .NET process runs the original game's rules and AI without Unity; and a Python setup script prepares the data folder that both processes read.

## How the pieces fit together

`MooMac` (compiled to `Hatysa.app/Contents/MacOS/Hatysa`) is the Swift app. It renders the galaxy map in Metal, 3D leaders, advisors, planets, and cutscenes in SceneKit, and music, sound effects, and speech through `AVAudioPlayer`. On launch, `MooMacApp` checks whether the data folder is present and up to date through `SetupModel`. If anything is missing or stale, it opens `SetupView`; otherwise it calls `GameStore.boot()`.

`MooServer` (a self-contained .NET 11 arm64 executable in `Contents/Resources/engine/MooServer`) is spawned by `MooMac` as a child process. It loads patched copies of the game's original managed libraries (`Assembly-CSharp.dll`, `UnityEngine.dll`, and `Assembly-CSharp-firstpass.dll`), starts the original `Server` and `Universe` classes in single-player in-memory mode (so GOG's x86_64 `libGalaxy.dylib` is never loaded), and serves requests over newline-delimited JSON-RPC on stdin and stdout.

The setup pipeline (`tools/instalar/instalar.py`, shipped with portable CPython 3.13 in `Contents/Resources/setup/` and `UnityPatcher` in `Contents/Resources/engine/UnityPatcher`) builds the data folder from the player's own copy of the game and UCP 6.4b. Public-domain and CC BY 4.0 planet textures, nebulas, and asteroid meshes generated from NASA, ESA, and ESO material live in `free/` and are bundled into `Contents/Resources/free/`.

## Following one action: Next Turn

Next Turn touches every layer, so it is a good first path to read through the code.

1. **The app decides whether the turn can end.** The button in `HUD.swift` and the Return key in `MapKeys.swift` both call `store.nextThing()`, in `GameStore+Pendientes.swift`. If a decision is pending or a fleet is idle, it takes the player there. Otherwise it calls `endTurn()` in `GameStore.swift`.
2. **The app sends one request.** `ServerClient.swift` writes a `turn_end` line to the engine's stdin and waits for the answer.
3. **The engine checks that the turn is free to end.** `Program.cs` receives the line. If the turn is already paused, or a mandatory decision remains, `GameSession.Pendientes.cs` answers with that instead of ending it. The turn-start autosave, when enabled, is written before the first order of the turn.
4. **The game's own code plays the turn.** `EndTurn()` in `GameSession.cs` moves the fleets, runs the AI players and lets the original `Universe` close the turn. A turn can pause halfway for a Galactic Council vote, a proposal from an AI, or a fleet that may retreat. The engine then returns the question, and the turn continues when the player answers.
5. **The engine reports what happened.** It writes the autosaves and returns the new state of the galaxy with the battles, completed research, news and other events of the turn.
6. **The app shows it.** `GameStore` applies the new state, which updates the map and the sound. `GameStore+Eventos.swift` then uses the player's Events options to decide what opens full screen, what opens as a panel and what stays as a notice.

## Why the game's libraries need patching

The original simulation lives inside `Assembly-CSharp.dll` and `Assembly-CSharp-firstpass.dll`, compiled for Unity 5.2's Mono runtime. Loading them directly on .NET 11 on Apple silicon fails for three reasons. First, `UnityEngine.dll` declares dozens of `InternalCall` methods implemented inside Unity's C++ engine, which is not present. Second, the older Mono compiler emitted metadata and IL patterns that modern CoreCLR rejects. Third, a couple of helper DLLs carry x86 architecture flags.

During setup (and during `build.sh`), `HeadlessPrototype/UnityPatcher/Program.cs` uses Mono.Cecil to read five DLLs from `game/Data/Managed/` and write adapted copies into `<data>/patched/`.

For `UnityEngine.dll`, the patcher replaces the native methods that the rules use (logging, time, random numbers, preferences and resource loading) with calls to `HeadlessUnityBridge` (`HeadlessPrototype/UnityBridge/HeadlessUnityBridge.cs`). That bridge serves `Resources.Load` from YAML and text files extracted to `extracted/Resources/`, keeps `PlayerPrefs` in memory, reports macOS platform values, and sends Unity logs to stderr.

`Assembly-CSharp.dll` holds the rules, and gets two kinds of changes. The first kind only makes it load and run on .NET:

- It repairs references and jumps that Mono tolerated and CoreCLR rejects.
- It skips the unused interface classes when the game scans its own types.
- It replaces `System.Random` with `MonoRandom` (`UnityBridge/MonoRandom.cs`), so a seed produces the same galaxy as in the original game.

The second kind changes how the game plays, and is kept to a minimum:

- It corrects the leader bonuses against Antarans and monsters, which a typo kept from applying.
- It adds a hook to autobuild, so `GameSession.Adaptive.cs` can drive the Adaptive Autobuild mod.

For `Assembly-CSharp-firstpass.dll`, the patcher converts `SequentialLayout` on reference classes inheriting from `AutoLayout` base classes (such as `MonoBehaviour`) to `AutoLayout`, which CoreCLR otherwise refuses to load. Finally, it flips `GalaxyCSharp.dll` and `Tobii.EyeX.Client.Net20.dll` to IL-only AnyCPU so CoreCLR on arm64 can load their metadata if referenced.

At runtime, `MooServer` hooks `AssemblyLoadContext.Default.Resolving` in `Program.cs` to resolve assemblies from `patched/` first (or `MOO_PATCHED_DIR` in tests) and fall back to `game/Data/Managed/`.

## The JSON-RPC protocol

`MooMac` and `MooServer` talk over the child process's stdin and stdout with one JSON object per line. `ServerClient` serializes calls one at a time on a single DispatchQueue, so responses arrive in exact request order. Every diagnostic message from `MooServer` or Unity goes to stderr (`[MooServer]`, `[Unity:LOG]`, `[Unity:ERR]`, `[Unity:EXC]`), keeping stdout strictly pure JSON.

A request carries an `id`, a `method` name, and an optional `params` object. A response echoes `id` and includes `ok`, `result`, and `error` (all serialized in camelCase with `DefaultIgnoreCondition.Never`, so unused fields appear as `null`). When `MooMac` boots the engine, it sends `ping`:

Request:

```json
{"id":1,"method":"ping"}
```

Response:

```json
{"id":1,"ok":true,"result":{"ready":true,"arch":"Arm64","mods":["Unofficial Code Patch"],"modFolders":["/path/to/Data/ucp-mod/Unofficial Code Patch"],"loaded":false,"turn":0},"error":null}
```

When a call fails, `ok` is `false`, `result` is `null`, and `error` contains a message. `Program.MensajeParaElJugador` forwards messages verbatim only from `RpcCodeException` or from `InvalidOperationException` and `ArgumentException` thrown directly by `MooServer`. Unexpected exceptions from the game's DLLs or .NET runtime are logged in full to stderr and returned to the app as `"Game engine error."`.

## Where to look for what

| Path | Responsibility |
|---|---|
| `MooMac/Sources/MooMac/MooMacApp.swift` | Entry point, setup-vs-game launch decision, and macOS menu bar commands |
| `MooMac/Sources/MooMac/ContentView.swift` | Stacks the Metal galaxy map, overlays, HUD, full-screen views, and menus |
| `MooMac/Sources/MooMac/GameStore.swift` and `GameStore+*.swift` | Main observable state and RPC calls, split into one extension per feature |
| `MooMac/Sources/MooMac/ServerClient.swift` | Spawns `MooServer` and manages the stdin/stdout JSON-RPC channel |
| `MooMac/Sources/MooMac/MooPaths.swift` | Single source of truth for disk paths on the Swift side |
| `MooMac/Sources/MooMac/Setup.swift` | First-launch and update UI wrapping `tools/instalar/instalar.py` |
| `MooMac/Sources/MooMac/DisplaySettings.swift`, `EventOptions.swift` | Display modes, user preferences, and per-event presentation rules |
| `MooMac/Sources/MooMac/MapKeys.swift`, `HUD.swift` | Map keyboard monitor, `?` shortcut overlay, top bar, and Next Turn bar |
| `MooMac/Sources/MooMac/Galaxy*.swift` | Metal galaxy renderer, territory borders, 3D planet globes, and fleet motion |
| `MooMac/Sources/MooMac/AudioManager.swift`, `AdvisorVoice.swift` | Context-aware music, sound effects, and voice playback |
| `MooMac/Sources/MooMac/Theme.swift`, `PlateStyle.swift`, `GlassStyle.swift` | Original, Plates, and Glass UI themes |
| `MooMac/Sources/MooMac/Screens/` | Gameplay views (colony, empire, research, diplomacy, espionage, leaders, ship design, fleets, planets, victory, GNN, council, assault, search) and `Screens/Menu/` (main menu, options, mods, saves, custom race, match setup) |
| `HeadlessPrototype/MooServer/Program.cs`, `Protocol.cs`, `MooPaths.cs` | Assembly resolver, JSON-RPC loop, core DTOs, and engine path resolution |
| `HeadlessPrototype/MooServer/GameSession.cs`, `GameSession.Extensions.cs`, `GameSession.*.cs` | Headless `Client`/`Universe` bootstrap, core turn loop, and per-feature partial classes (`Partida`, `Pendientes`, `Cola`, `Autosave`, `Mods`, `Adaptive`, `Investigacion`, `Fallos`, and one partial per gameplay area) |
| `HeadlessPrototype/UnityPatcher/`, `HeadlessPrototype/UnityBridge/` | Mono.Cecil DLL patcher, `HeadlessUnityBridge` shims, and `MonoRandom` |
| `tools/` | `instalar/instalar.py` and `requisitos.txt`, `rutas.py` (shared paths and `fmod_toolkit` stub), `python_instalador.sh`, and the Unity/SWF/FSB5 extraction scripts |
| `mods/Adaptive Autobuild/` | Optional Adaptive Autobuild mod (`AutoBuildQueue.yaml`, localization CSV, description) |
| `free/` | Processed NASA, ESA, and ESO textures, nebulas, and asteroid meshes (`CREDITS.md`) |
| `build.sh`, `MooMac/construir.sh` | Top-level release build script and macOS app bundler |

## The data folder

Every component resolves its paths through `MooPaths.swift`, `MooPaths.cs`, or `tools/rutas.py` rather than hardcoding locations. The data root is picked in three steps: first `MOO_DATA_DIR` from the environment (`MooMac` always passes its resolved `MooPaths.data` to `MooServer` via `MOO_DATA_DIR`), then `MOODataDir` from `Hatysa.app/Contents/Info.plist` (which `MooMac/construir.sh` writes for local development builds and omits for `--publica`), and finally `~/Library/Application Support/Hatysa/Data` for release builds (or `~/Builds/MOO2016` for debug builds, standalone `MooServer` runs, and extraction scripts).

Inside that root live the symlink mirror (`game/`), unpacked GOG package data when used (`source/`), patched DLLs (`patched/`), extracted assets (`extracted/`), the saved UCP files (`ucp/`), Hatysa's private copy of the UCP mod (`ucp-mod/`), the engine's working folder (`run/`), and `install.json`. See [installer.md](installer.md) for the exact folder layout, fingerprinting rules, and CLI contract.
