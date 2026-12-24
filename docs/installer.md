# Installer: design

Goal: someone who owns Master of Orion (2016) for Mac can play the native port. The game must be installed, or the player gives us its GOG installer. We never distribute game files, files derived from them, or the Unofficial Code Patch (UCP).

## What we ship

One app, `Hatysa.app`, with:

- our code (MooMac, MooServer, UnityPatcher, the extraction scripts);
- the .NET runtime and a Python runtime with its libraries, so the player installs nothing else;
- the NASA, ESA and ESO images we use (public domain or CC BY 4.0) with their credits.

The setup runs inside the app: if the data is missing or out of date, it opens a setup window instead of the game.

## What the player brings

1. The original game (GOG or Steam), installed anywhere, or the GOG installer for Mac (`.pkg`).
2. The UCP download (zip or folder). It is not needed if the game already has it installed. The port does not work without it.

## The data folder

Default: `~/Library/Application Support/Hatysa/Data`. Developers use `~/Builds/MOO2016`. `MOO_DATA_DIR` overrides both.

    game/Data/        mirror of the game's Data folder: real folders, one symbolic link per file.
                      The files UCP replaces are copies of the player's own UCP files.
    game/config.cfg   link to the game's file, when there is one
    source/           only when the player chose the GOG installer: the game's data, unpacked from it (6.7 GB)
    patched/          game DLLs adapted to run without Unity, made from game/Data/Managed
    extracted/        what the scripts convert from game/Data (images, sounds, models)
    ucp/              the player's UCP files, so a later update does not ask for the download again
    ucp-mod/          UCP's mod folder, when the player's game does not have it
    install.json      versions, the location of the game, and fingerprints of its files
    run/              working files of the engine

Why links and not APFS clones: with clones the port would keep working after the original is deleted. With links it needs the game on this Mac, they take no space, and they work when the game is on another disk. This is not copy protection: `extracted/` and `patched/` are conversions of the player's own files (about 1.7 GB). It means that we distribute nothing of the game and that the port asks for it. The original is never modified: the UCP files live only in our mirror.

At launch the app checks `install.json`: if the game is missing it asks for it; if its files or our data version changed, it redoes only the affected steps. Fingerprints are size and date of the files we read, never `config.cfg`, which the original rewrites. A broken link counts as a missing game: .NET's `File.Exists` says yes to it, so the app checks the targets before starting the engine. `install.json` never stores paths inside our own bundle.

## Steps

1. Locate and check the game (GOG and Steam layouts, or a folder the player chooses) and the free space. Only UCP 6.4b is supported for now, recognized by its hash.
   With the GOG installer, the game's data is read from the package into `source/` and the rest continues as with an installed game. Nothing in the package is run. The player can delete the package afterward. If a later setup uses an installed game, `source/` is removed.
2. Build the mirror with the UCP files on top. `Localization/**/*.csv` from UCP lose the columns of languages this build does not have: the GOG build fails with them.
3. Make the patched DLLs.
4. Extract. Each output (`Resources`, `audio`, `personajes`...) is built in a temporary folder and replaces only its own folder when it is complete, so a failure or a cancel leaves the previous one working and a partial redo does not touch the rest. Steps declare what they need first (the advisor's voices read `Resources`). What we do not produce in `extracted/`, like the models of a custom mod, stays. The folders a mod also writes to (`COMPARTIDAS` in `instalar.py`) keep the files and index entries that are not ours.
5. If the game does not already have this version of UCP, copy its `Unofficial Code Patch` mod folder to `ucp-mod/` in the data folder, with the same column trimming. Never to `~/Master of Orion/Mods`: the original game turns on any mod it finds there. The engine reads `ucp-mod/` first and then the player's folder. Mark it active in the port's `mods.json` when it is not listed. Never touch existing mods or saves.
6. Write `install.json` last.

## Contract between the parts

- Python scripts read `MOO_GAME_DATA` (the `game/Data` folder) and `MOO_DATA_DIR` (the root). Default root for us: `~/Builds/MOO2016`.
- `python tools/instalar/instalar.py --data <root> [--game <path>] [--ucp <zip or folder>] --patcher "<command>" [--renderer "<command>"] [--check] [--only <step>]` runs everything. It prints one JSON object per line on stdout: `{"step":"characters","done":12,"total":40,"overall":0.31}`, `{"error":"<code>","message":"<English sentence>"}`, `{"finished":true}`. Logs go to stderr.
- Without `--game` it uses the game in `install.json`, then the usual GOG and Steam places. `--patcher` is called as `<command> <Managed> <output>`. `--renderer` is the MooMac binary, which draws the two still pictures of the Antarans; without it the app uses the 3D model. `--mods` and `--mods-config` redirect the mod step, for tests.
- `--check` prints one line and exits 0: `{"ok","game","gameVersion","store":"gog|steam","ucp":"game|saved|missing","stale":[...]}`. The app runs it at every launch.
- Steps: `unpack` (only with a package), `mirror`, `patched`, `news`, `characters`, `council`, `assault`, `resources`, `voices`, `sounds`, `advisor_voices`, `advisors`, `colonization`, `victory`, `structures`, `planets`, `system`, `interface`, `fonts`, `mods`. When what a step produces changes, raise its version in `PASOS`: players then redo only that step.
- Error codes: `game_not_found`, `game_unsupported`, `ucp_missing`, `ucp_unsupported`, `no_space`, `failed`.
- The engine gets `MOO_DATA_DIR` from the app.
- Python runs with `-I -B`: writing `__pycache__` inside the bundle would break its signature.

## Before a public release

- Signing: it needs a paid Developer ID certificate and notarization. Every library of the bundled runtimes is signed one by one, and the .NET host needs the `allow-jit` entitlement. Without that, macOS blocks the download on other Macs.
- Without it, the player opens the app once and allows it in System Settings ▸ Privacy & Security ▸ Open Anyway.
- Test on a clean Mac and with the Steam version.
