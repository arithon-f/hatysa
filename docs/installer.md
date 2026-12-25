# How the setup works

This page is for people working on the setup code. If you only want to install Hatysa, read [installing.md](installing.md).

It describes the setup pipeline that prepares Hatysa's runtime data folder from a player's copy of *Master of Orion* (2016) for Mac and the Unofficial Code Patch (UCP). Hatysa distributes no game files, no files derived from the game, and no UCP files.

## What `Hatysa.app` ships

The app bundle ships only Hatysa's own binaries, open-source runtimes, and public space imagery. `Contents/MacOS/Hatysa` is the Swift client. `Contents/Resources/engine/` holds `MooServer` and `UnityPatcher`, published self-contained against the same .NET 11 arm64 runtime. `Contents/Resources/setup/` holds `tools/instalar/instalar.py`, the extraction scripts, and a portable CPython 3.13 runtime built from `tools/instalar/requisitos.txt` (without `fmod_toolkit`, which `tools/rutas.py` stubs out so the proprietary FMOD library is never bundled). `Contents/Resources/free/` holds the processed NASA, ESA, and ESO images, accompanied by `CREDITS.md`, `LICENSE`, and third-party license texts under `Contents/Resources/licenses/`.

At launch, `MooMacApp` checks whether the data folder is missing or out of date. When setup is required, it opens `SetupView` instead of starting `MooServer`.

## Inputs required from the player

Setup needs a Mac copy of *Master of Orion* (2016) built on Unity `5.2.1p4`, either installed (GOG or Steam) or provided as the Mac GOG `.pkg` installer. GOG has been tested; Steam path detection and UCP hashes are implemented, though nobody has tested Steam yet.

Setup also needs Unofficial Code Patch `6.4b` as a zip archive or extracted folder. That input is skipped if the installed game already contains UCP `6.4b` (confirmed by the SHA-256 hash of `Assembly-CSharp.dll` and the presence of `StreamingAssets/Localization/Frontend/Unofficial Code Patch - Frontend.csv`) and `~/Master of Orion/Mods/Unofficial Code Patch` already exists.

## Data folder layout and resolution

Release bundles (`build.sh` or `MooMac/construir.sh --publica`) store data in `~/Library/Application Support/Hatysa/Data`. Local development bundles (`MooMac/construir.sh` without `--publica`), debug builds, and standalone invocations of `MooServer` or the Python scripts default to `~/Builds/MOO2016`; `construir.sh` records this path in `Info.plist` under `MOODataDir`. Setting `MOO_DATA_DIR` overrides every default, and `MooMac` always passes `MOO_DATA_DIR` when spawning `MooServer`.

Inside the data root, setup maintains the following structure:

```text
game/Data/                   Real directories with one symlink per original game file;
                             files replaced by UCP are copied on top
game/unity default resources Symlink to the game's unity default resources file
game/config.cfg              Symlink to the game's config.cfg when present
source/                      Unpacked game data (~6.8 GB) plus .package.json, only when
                             setup used a GOG .pkg installer
patched/                     Patched DLLs produced by UnityPatcher from game/Data/Managed
extracted/                   Converted images, 3D scenes, SWF UI art, fonts, and audio
ucp/                         Saved subset of the player's UCP 6.4b files, reused on updates
ucp-mod/                     Private copy of UCP's mod folder when the game does not have it
install.json                 Game metadata, UCP version, and per-step versions and fingerprints
run/                         MooServer working directory (receives a copy of config.cfg)
```

Transient files `.install.lock`, `.install-*` staging directories, and `.steps.json` (completed steps recorded mid-run so an interrupted setup can resume) also sit at the root while setup runs and are removed on completion.

### Why symbolic links instead of APFS clones

When setup runs against an installed game, `game/Data/` uses per-file symbolic links rather than APFS clones or copies. With clones, Hatysa would keep working after the original game is deleted. Symbolic links take no space, work when the game sits on another disk, and leave the original installation unmodified because UCP replacements are copied only into the mirror. This is not copy protection (`extracted/` and `patched/` are conversions of the player's own files totaling roughly 1.9 GB), but it guarantees that Hatysa distributes nothing from the game and always resolves against the player's copy.

Because .NET's `File.Exists` can return true for a broken symbolic link, `instalar.py` calls `os.stat` on every file in the mirror (`indice_espejo`) during `--check` before `MooMac` launches `MooServer`. Any broken link (other than `config.cfg`, which is ignored because the original game rewrites it) invalidates the mirror and routes the app back to setup.

### Fingerprints and incremental rebuilds

Whenever `install.json` exists, `MooMac` runs `instalar.py --check` at launch. `install.json` stores the game's path, `Data` path, version, and store (`gog` or `steam`), the UCP version (`6.4b`), and a `steps` map. Each entry in `steps` records the step's integer `version`, the SHA-256 `inputs` fingerprint over `[size, mtime_ns]` of every file in `game/` matching that step's input patterns (excluding `config.cfg`), and the `outputs` paths it wrote. `install.json` never stores paths pointing inside `Hatysa.app`.

If an input file changes, an output goes missing, or a contributor raises a step's `version` in `PASOS` or `PATCHED` inside `instalar.py`, `--check` reports only the affected steps in `stale` and setup rebuilds only those steps. Finished steps are flushed to `.steps.json` as they complete, so an interrupted setup resumes without repeating completed work.

## Setup steps

### 1. Find the game and UCP

Without `--game`, setup tries the game recorded in `install.json`, then an unpacked `source/`, then the usual GOG and Steam locations. It checks that the files it needs are there and that the game is the Unity `5.2.1p4` build. It also has to know which store the game came from, because UCP has a different library for each one. UCP 6.4b is recognized by the SHA-256 hash of that library.

With a GOG `.pkg`, setup checks the free space and then extracts only the game's data into `source/`. It runs nothing from the package. If a later setup uses an installed game, `source/` is deleted.

### 2. Build the mirror (`mirror`)

Setup recreates the game's `Data` folder with real directories and one link per file, and copies UCP's files on top. Some of UCP's localization files have columns for languages that the GOG build does not know. The game fails to load them, so setup removes those columns from the copies.

### 3. Patch the libraries (`patched`)

Setup runs the `--patcher` command on the mirror's `Managed` folder, checks its output, and swaps it into `patched/`. [architecture.md](architecture.md) explains what the patcher changes.

### 4. Convert the assets

The steps listed in `PASOS` run in parallel, limited by the number of processor cores and the memory. A step can name others that must finish first in `antes`: `advisor_voices`, for example, reads what `resources` writes.

Each step works in a temporary folder and replaces its own output only when it is complete. A failed or canceled step therefore leaves the previous version working. Files that no step produces, such as the models of a custom mod, are left alone. Some folders are shared between setup and mods; they are listed in `COMPARTIDAS`, and setup keeps the files and index entries there that are not its own.

After `characters`, setup uses the `--renderer` command to draw two still pictures of the Antarans. Without it, the app shows the 3D model instead.

Setup also raises the limit of open files. An app opened from Finder starts with a limit of 256, and the conversion needs more.

### 5. Install the UCP mod (`mods`)

If the player's game already has UCP 6.4b and its mod folder, setup uses them where they are. Otherwise it copies the mod folder to `ucp-mod/`. It never writes to `~/Master of Orion/Mods`, because the original game turns on any mod it finds there. The engine reads `ucp-mod/` first and the player's folder second.

If UCP is not in `mods.json`, setup adds it, turned on and first in the load order. Existing mods and saves are not touched.

### 6. Write `install.json`

This is always the last thing written, so an interrupted setup is never mistaken for a finished one.

## CLI contract and JSON-lines protocol

`SetupModel` runs the bundled Python interpreter with `-I -B` (isolated mode, no `.pyc` bytecode) so Python never writes `__pycache__` inside the signed app bundle:

```text
python3 -I -B tools/instalar/instalar.py \
  --data <root> \
  [--game <app, folder, or .pkg>] \
  [--ucp <zip or folder>] \
  [--patcher "<command>"] \
  [--renderer "<command>"] \
  [--mods <mods dir>] \
  [--mods-config <mods.json path>] \
  [--check] \
  [--only <step>]
```

| Flag | Behavior |
|---|---|
| `--data` | Required. Data root directory. |
| `--game` | Optional path to the app, folder, or GOG `.pkg`. Defaults to `install.json`, `source/`, then GOG and Steam locations. |
| `--ucp` | Optional path to the UCP 6.4b zip or folder. Saved to `<root>/ucp` on first use. |
| `--patcher` | Command split with `shlex.split` and invoked as `<command> <Managed> <output>`. Required when `patched` runs. |
| `--renderer` | Command split with `shlex.split` (the `Hatysa` binary) and invoked with `MOO_RENDER_PORTRAIT` and `MOO_MUTE=1`. Optional. |
| `--mods`, `--mods-config` | Override the player mods folder and `mods.json` path (defaulting to `MOO_MODS_DIR` or `~/Master of Orion/Mods`, and `MOO_MODS_CONFIG_FILE` or `~/Library/Application Support/Hatysa/mods.json`), primarily for tests. |
| `--check` | Prints one status JSON object and exits 0 without modifying disk. |
| `--only` | Runs one step from `TODOS` (`mirror`, `patched`, any key in `PASOS`, or `mods`) plus any stale prerequisites. Any value other than `patched` requires an existing `install.json`; `patched` is allowed standalone so `build.sh` can compile `MooServer`. |

When spawning extraction scripts, `instalar.py` strips inherited `MOO_*` variables and sets `MOO_GAME_DATA` (the mirror's `game/Data`), `MOO_DATA_DIR` (the step's staging root), `MOO_AVANCE=1`, and `MOO_HILOS`. Extraction scripts emit sub-progress on stdout as `@avance <done> <total>`.

### Output lines

Structured messages are printed to stdout as one JSON object per line, while diagnostic logs go to stderr.

With `--check`, `instalar.py` prints a single object and exits 0:

```json
{"ok": true, "game": "/Applications/Master of Orion.app", "gameVersion": "<version>", "store": "gog", "ucp": "saved", "stale": []}
```

`store` is `"gog"`, `"steam"`, or `null`; `ucp` is `"game"`, `"saved"`, or `"missing"`; and `stale` lists every step that must run.

During a normal run, stdout carries progress updates (with `overall` weighted by each step's `segundos` estimate and throttled to 0.2 seconds per step except on completion), followed by either a finished marker (exit 0) or an error object (exit 1):

```json
{"step": "characters", "done": 12, "total": 40, "overall": 0.31}
{"finished": true}
{"error": "ucp_missing", "message": "The Unofficial Code Patch 6.4b is needed. Download it and choose the zip file or its folder."}
```

### Step names, error codes, and signals

Step names emitted in progress lines and `stale` are `unpack` (only when extracting a `.pkg`), `mirror`, `patched`, `news`, `characters`, `council`, `resources`, `voices`, `sounds`, `advisor_voices`, `advisors`, `colonization`, `victory`, `battles`, `structures`, `planets`, `system`, `assault`, `interface`, `fonts`, and `mods`. Whenever you change what a script or `UnityPatcher` produces, bump that step's `version` in `PASOS` or `PATCHED` so existing installations redo only that step.

Error codes are `game_not_found`, `game_unsupported`, `ucp_missing`, `ucp_unsupported`, `no_space`, and `failed`.

On `SIGTERM` or `SIGINT`, `instalar.py` waits for any active atomic directory swap to finish, kills child process groups with `SIGKILL` (including subprocesses such as `afconvert`), removes its temporary `.install-*` folder, and writes `{"error": "failed", "message": "The setup was cancelled."}` before exiting 1.
