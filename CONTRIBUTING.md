# Contributing to Hatysa

Thank you for taking an interest in Hatysa. Before opening an issue or pull request, here is what you should know about what belongs in this repository, how to build and test without touching your own saves, and what makes a bug report easy to act on.

## What must never be added

Hatysa is an unofficial, open-source client and is not affiliated with or endorsed by Wargaming. The MIT license covers only the code written for this project, and the images in `free/` remain under the public-domain or CC BY 4.0 terms listed in [CREDITS.md](CREDITS.md).

Never add files from *Master of Orion* (2016) or from the Unofficial Code Patch to this repository (DLLs, textures, models, audio, YAML files, localization CSVs, or SWF files), and never add code copied or decompiled from either of them. Do not commit personal save files or proprietary dependencies either. For example, `tools/rutas.py` deliberately stubs out `fmod_toolkit` before importing `UnityPy` so the proprietary FMOD library is never bundled.

## Language

Most code comments and internal identifiers in the codebase are in Spanish. You do not need to translate existing comments, and issues and pull requests in either English or Spanish are welcome. User-facing text in the app and the documentation under `docs/` are in English.

## Building from source

You need a Mac with Apple silicon, macOS 26 or later, Xcode 26 or later (tested with 27.3, providing `swift` and `vtool`), the .NET 11 SDK (`dotnet`), [uv](https://docs.astral.sh/uv/), and your own copy of *Master of Orion* (2016) for Mac plus UCP 6.4b (unless your copy already has it). The game is needed at build time because `MooServer` compiles against the patched game libraries.

To build a distributable app bundle from the repository root, run:

```bash
./build.sh --ucp ~/Downloads/UnofficialCodePatch-Release.zip
```

Leave out `--ucp` if your installed copy already has UCP 6.4b, and pass `--game <path>` if your game is in a non-standard location or if you want to build from the GOG `.pkg` installer. `build.sh` builds the portable CPython 3.13 runtime via `tools/python_instalador.sh`, publishes `UnityPatcher`, runs `instalar.py --only patched` into `build/game`, and calls `MooMac/construir.sh --publica`, saving the result to `build/publica/Hatysa.app`.

Run the same command again after a change. It compiles only what changed. The first time you open the app you built, it runs the normal setup, just like a downloaded copy.

## Testing a change safely

Environment variables can point the app and the engine at other files, so a test never touches your real saves, mod list or custom races.

### Isolating player files

| Variable | Effect |
|---|---|
| `MOO_SAVES_DIR` | Redirects listing, saving, deleting, autosaves, and `HallOfFame.ucp` away from `~/Master of Orion/Saves`. |
| `MOO_NO_AUTOSAVE=1` | Disables rotating autosaves and turn-start checkpoints even after `autosave_config` is called. |
| `MOO_DEFAULT_SAVES_DIR` | Overrides `GameSession.DefaultSavesDir` when testing reserved names such as `default.save` without touching real saves. |
| `MOO_MODS_DIR`, `MOO_MODS_CONFIG_FILE` | Redirect the player mods folder and `mods.json` (also available as `--mods` and `--mods-config` on `instalar.py`). |
| `MOO_CUSTOM_RACES_FILE` | Redirects `custom_races.json`. |
| `MOO_MATCH_SETUP_FILE` | Redirects `match_setup.json`. |
| `MOO_MUTED_NOTIFS_FILE` | Redirects `muted_notifications.json`. |
| `MOO_GAME_NEBULAS_FILE` | Redirects `game_nebulas.json`. |
| `MOO_DATA_DIR` | Points both the app and the engine at an alternate data root. |
| `MOO_PATCHED_DIR` | Points `MooServer` at an alternate `patched/` folder. |
| `MOO_SERVER_DLL` | Tells `MooMac` to run a freshly built `MooServer.dll` via system `dotnet` instead of the bundled engine. |

Copy your `mods.json` into the scratch folder instead of starting without one. If the file is missing, the engine runs without UCP and turns won't finish.

This example opens the Empire screen from a copy of one of your saves, without sound:

```bash
TMP=$(mktemp -d)
mkdir "$TMP/saves"
cp "$HOME/Master of Orion/Saves/<your save>.save" "$TMP/saves/test.save"
cp "$HOME/Library/Application Support/Hatysa/mods.json" "$TMP/mods.json"

MOO_SAVES_DIR="$TMP/saves" \
MOO_MODS_CONFIG_FILE="$TMP/mods.json" \
MOO_CUSTOM_RACES_FILE="$TMP/custom_races.json" \
MOO_MATCH_SETUP_FILE="$TMP/match_setup.json" \
MOO_MUTED_NOTIFS_FILE="$TMP/muted_notifications.json" \
MOO_GAME_NEBULAS_FILE="$TMP/game_nebulas.json" \
MOO_SAVE="$TMP/saves/test.save" \
MOO_SCREEN=empire \
MOO_MUTE=1 \
build/publica/Hatysa.app/Contents/MacOS/Hatysa
```

Your preferences are the exception. Anything you change in Options is saved to the real ones.

### Jumping to a state or running scripted checks

A second group of variables lets you skip straight to a screen, override display preferences for a single run, or drive scripted input without modifying `UserDefaults`:

| Variable | Effect |
|---|---|
| `MOO_SAVE` | Skips the main menu and loads the named save file or path on launch. |
| `MOO_SCREEN` | Opens a gameplay screen right after loading (`galaxy`, `system`, `fleet`, `fleet:<id>[:move=<nodeId>]`, `colony`, `colony:<id>`, `planet:<id>`, `star:<id>`, `empire`, `research`, `diplomacy`, `search`, `victory`, `espionage`, `leaders`, `shipdesign`, `fleets`, `planets`, or `endturn:<N>[:war=<civId>][:continue]`). |
| `MOO_MENU` | Opens a menu route directly (`main`, `hof`, `credits`, `mods`, `options`, `load`, `save`, `ingame`, `race`, `custom`, or `setup`). |
| `MOO_SETUP_GAME`, `MOO_SETUP_UCP` | Pre-fill the game and UCP paths in `SetupView` when testing setup. |
| `MOO_MUTE=1` | Disables audio playback while still logging `[audio]` lines to stderr. |
| `MOO_EVENTS`, `MOO_PLACAS=1`, `MOO_ESTILO`, `MOO_DIPLO_3D=0`, `MOO_GNN_3D=0` | Override event pace or style (`cinematic`, `balanced`, `fast`, `full`, `panel`, `notice`), planet plates, interface style (`0`, `1`, or `2`), or 3D scenes for one run without changing saved preferences. |
| `MOO_BACKGROUND=1`, `MOO_WINDOW_SIZE`, `MOO_CLICKS`, `MOO_CAPTURE_PREFIX`, `MOO_CAPTURE_STEPS` | Run scripted clicks and offscreen captures (`ClickHarness.swift`, `HeadlessCapture.swift`) behind other windows without taking focus or reacting to the real mouse. |

You can also test `MooServer` directly from a terminal by piping JSON-RPC lines to its stdin with `MOO_DATA_DIR` and `MOO_SAVES_DIR` set. Autosaving stays dormant in `MooServer` until a client explicitly sends `autosave_config`, so manual RPC tests will not write autosaves unless you enable them.

## Reporting a bug usefully

The maintainer is not a programmer and built Hatysa with AI agents, so clear, reproducible bug reports make a big difference.

When opening an issue, include your Mac model (which Apple silicon chip), your macOS version, and the Hatysa version shown in the top-right corner of the main menu. Mention where your copy of *Master of Orion* came from (installed GOG copy, GOG `.pkg`, or Steam) and which mods are enabled in Mods along with their load order.

Describe what you did step by step, what happened, and what you expected instead. Copy the exact error message shown in the app, and if you can reproduce the problem after launching Hatysa from Terminal (`/Applications/Hatysa.app/Contents/MacOS/Hatysa`), include any relevant stderr lines starting with `[MooServer]`, `[Unity:ERR]`, `[Unity:EXC]`, or `[audio]`. If the issue only shows up on a specific turn or screen, mention whether you can share the `.save` file (and its `.moomac.json` companion file, if there is one).
