# Installing Hatysa

Hatysa is an unofficial, open-source Mac client for *Master of Orion* (2016). It is not affiliated with or endorsed by Wargaming, and it does not include any files from the game. To play, you bring your own copy of the game and the free Unofficial Code Patch, and Hatysa converts what it needs on your Mac during a one-time setup.

## What you need

You need a Mac with Apple silicon running macOS 26 or later. Hatysa does not run on Intel Macs or earlier versions of macOS.

You also need your own Mac copy of *Master of Orion* (2016), from GOG or Steam. You can keep the game installed on your Mac, or you can hand Hatysa the GOG Mac installer (the `.pkg` file) without installing the original game at all. Hatysa has been tested with the GOG version. Support for Steam is built into the setup, so it should work, but nobody has tested it with Steam yet.

Finally, you need the [Unofficial Code Patch 6.4b](https://www.moddb.com/mods/ucp/downloads) (UCP), which is a free community mod. Hatysa depends on UCP 6.4b to run turns properly and will not work without it. If your installed copy of *Master of Orion* already has UCP 6.4b installed, you do not need to download it again.

Make sure you have about 3 GB of free disk space if you are using an installed copy of the game. If you are using the GOG `.pkg` installer instead, plan on about 10 GB of free space, because Hatysa has to unpack about 6.8 GB of game data from the package before converting the assets.

## Downloading and opening Hatysa

Download the latest zip from [Releases](https://github.com/arithon-f/hatysa/releases), unzip it, and move `Hatysa.app` into your `Applications` folder.

Hatysa is not notarized by Apple, so macOS blocks a downloaded copy the first time you try to open it. That is expected. Try to open Hatysa once and dismiss the warning, then open **System Settings ▸ Privacy & Security**, scroll down to the security section, and click **Open Anyway**. You only have to do this once for each release you download. If you build Hatysa yourself from source, macOS does not block it.

## Running the first-time setup

When you open Hatysa and its data is not ready yet, it opens a "Set up the game" window instead of the main menu. Your original copy of *Master of Orion* is never modified during this process.

### Choosing the game

Hatysa first searches the usual places on its own: `/Applications/Master of Orion.app`, `~/Applications/Master of Orion.app`, and any Steam libraries under `~/Library/Application Support/Steam`. If it finds your copy, it shows the store, version, and path on the first row.

If it does not find the game, or if you want to pick a different copy, click Choose (or Change) next to Master of Orion. You can pick `Master of Orion.app`, the folder that contains it, or the downloaded GOG `.pkg` installer.

The choice between an installed game and the GOG installer affects what you keep afterward. When you pick an installed copy, Hatysa links directly to its files instead of duplicating them, so you need to keep *Master of Orion* installed on your Mac (or on an external drive that is connected when you play). When you pick the GOG `.pkg` installer, Hatysa reads only the game data out of the package into its own `source` folder without running anything inside the installer. Once setup finishes, Hatysa lets you know that you can delete the `.pkg` file. If you later run setup again and switch to an installed copy, Hatysa deletes that unpacked `source` folder automatically.

### Getting the Unofficial Code Patch

On the second row, "Unofficial Code Patch 6.4b", Hatysa checks whether your installed game already includes UCP 6.4b and its `Unofficial Code Patch` folder in `~/Master of Orion/Mods`. If it does, the row says "Already installed in your copy of the game." and you do not need to do anything else.

Otherwise, click Download page to open the ModDB downloads page in your browser, download version 6.4b, and then click Choose in Hatysa to select either the downloaded `.zip` file or the unzipped folder. Hatysa checks the files against version 6.4b and saves a private copy inside its own data folder, so future updates will not ask you for the download again.

### What setup does and how long it takes

Once both rows show a green checkmark, click Set up. Setup runs several conversion jobs in parallel across your Mac's CPU cores, so it takes a few minutes and only happens once. The progress bar moves through checking your copy of the game, unpacking the game (only when you use the GOG `.pkg`), preparing the game's rules, converting images, models and sounds, and finishing.

Behind the scenes, setup builds a private mirror of the game's data folder with UCP layered on top, adapts a private copy of the game's libraries so they can run without Unity, converts the 3D leaders, advisors, planets, interface art, fonts, music, and voices into native formats, and enables UCP in Hatysa's own mod list. The converted files and patched libraries take roughly 1.9 GB on disk, plus about 6.8 GB if Hatysa unpacked a GOG `.pkg`.

You can click Cancel while setup is running. Because each step builds in a temporary folder and swaps in only after it finishes, canceling never leaves half-written files behind. When you run setup again later, it skips the steps that already finished.

When the window says "Ready to play", click Play. Hatysa closes and reopens itself so it loads the new fonts, images, and engine cleanly.

## What error messages mean

If something goes wrong during setup, Hatysa shows a red error message in the setup window. The table below explains each message and what to do.

| Message | What it means and what to do |
|---|---|
| "Master of Orion was not found in '...'." or "Master of Orion was not found. Install the game or choose where it is." | Setup could not find a valid game installation there. Click Choose and select `Master of Orion.app`, the folder holding it, or the Mac GOG `.pkg` installer. |
| "Some files of the game are missing. Reinstall Master of Orion and try again." | Links into your installed game broke, usually because the game was moved, deleted, or sits on a disconnected external drive. Reconnect the drive, click Change to point Hatysa to the new location, or reinstall the game. |
| "This copy of Master of Orion is incomplete or is a version the setup does not know. Reinstall or update the game and try again." | Required game files are missing, or the copy is not the expected Mac Unity 5.2.1p4 build of *Master of Orion* (2016). Reinstall or verify your game files and try again. |
| "The setup could not tell whether this is the GOG or the Steam version of the game." | Hatysa needs to know the store so it can apply the right UCP library. Point it to the original GOG app bundle or a Steam library installation rather than a loose copy of the `Data` folder. |
| "This package does not contain a version of Master of Orion that the setup knows." | The `.pkg` file unpacked, but its contents were not the expected Mac build. Make sure you chose the Mac GOG installer for *Master of Orion* (2016). |
| "The game package could not be read. Download it again and try again." | Unpacking the GOG `.pkg` failed, usually because the download is incomplete or damaged, or because the disk ran out of space. Check free space and download the `.pkg` again. |
| "The Unofficial Code Patch 6.4b is needed. Download it and choose the zip file or its folder." | UCP 6.4b was not found in your game or Hatysa's saved copy. Download version 6.4b from ModDB and choose the zip file or extracted folder. |
| "This is not the Unofficial Code Patch download. Choose the zip file or the unzipped folder." | The selected zip or folder does not contain UCP's expected `Common` folders. Pick the UCP download itself or the folder unzipped from it. |
| "This version of the Unofficial Code Patch is not supported. Download version 6.4b." | The archive is a different version of UCP. Hatysa checks exact file hashes and currently supports version 6.4b. |
| "The setup needs X.X GB of free space and this disk has Y.Y GB." | Your disk does not have enough space for the unpacked or converted files plus a 500 MB working margin. Free up the listed amount and click Set up again. |
| "Another setup is already running." | Another copy of Hatysa is currently running setup. Wait for it to finish or quit the other instance. |
| "The setup was cancelled." | Setup stopped because you clicked Cancel or closed the window. Click Set up when you are ready to resume; finished steps will not repeat. |
| "The setup tool could not start. Reinstall the app and try again." | Hatysa could not launch its bundled Python setup script. Download the release zip again and replace `Hatysa.app`. |
| "The setup stopped before it finished. Try again.", "The game's libraries could not be prepared: ...", "The step '...' failed: ...", or "The setup could not finish: ..." | An internal patching or conversion step failed. Check free disk space and try again. If it keeps failing, report a bug with the exact text of the message. |

After setup finishes, if the rules engine ever fails to start or stops while you are playing, Hatysa shows "The game engine could not start" or "The game engine stopped" with a Try again or Restart button so you can reload from your last save or autosave.

## Where saves, mods, and data live

Hatysa shares your saves and mods folders with the original game so you can move back and forth if you want to, while keeping everything it generates inside its own Application Support folder.

Your saved games and Hall of Fame (`HallOfFame.ucp`) live in `~/Master of Orion/Saves`. Your own mods live in `~/Master of Orion/Mods`. If your original game did not already have UCP installed, Hatysa puts UCP's mod folder inside its own data folder instead of `~/Master of Orion/Mods`, because the original game automatically turns on any mod it finds there.

Everything Hatysa converts or stores for itself lives in `~/Library/Application Support/Hatysa`. Inside that folder, `Data/` holds the private game mirror, patched libraries, converted assets, saved copy of UCP 6.4b, unpacked `source/` folder (if you used the GOG `.pkg`), `install.json`, and the engine's `run/` working directory. Next to `Data/`, Hatysa stores `mods.json` (your enabled mods and load order), `custom_races.json` (your saved custom races), `match_setup.json` (your last new-game choices), `muted_notifications.json` (muted alerts), and `game_nebulas.json` (nebula assignments per game).

Your display, sound, gameplay, and event options are stored in standard macOS preferences at `~/Library/Preferences/io.github.arithon-f.hatysa.plist`.

## Updating Hatysa

From version 0.2.1, Hatysa asks GitHub for the latest version each time it opens. If there is a newer one, a button at the top right of the main menu opens its download page. You can also choose **Hatysa ▸ Check for Updates…** in the menu bar at any time, or turn the automatic check off under Options ▸ Gameplay. Hatysa does not download or install anything by itself. The check is an ordinary web request, so GitHub sees your IP address, but it includes nothing about your games.

To update to a newer release, download the new zip from Releases, unzip it, and replace `Hatysa.app` in your `Applications` folder. Because Hatysa is not notarized by Apple, macOS may block the updated app the first time you open it; allow it in **System Settings ▸ Privacy & Security ▸ Open Anyway** just like before.

When the updated app launches, it checks `install.json` automatically. If nothing in the asset format or library patcher changed, it opens straight to the main menu. If a step changed, Hatysa opens an "Update the game data" window and rebuilds only the steps that need updating. Your saves, mods, custom races, and preferences are left alone, and you will not be asked for the UCP download again.

## Uninstalling completely

To remove Hatysa completely, move `Hatysa.app` from `Applications` to the Trash and delete `~/Library/Application Support/Hatysa`. If you also want to remove its saved preferences, delete `~/Library/Preferences/io.github.arithon-f.hatysa.plist`.

None of those steps touch your copy of *Master of Orion*, your saved games in `~/Master of Orion/Saves`, or your mods in `~/Master of Orion/Mods`. If you also want to clean up the companion files Hatysa wrote in your saves folder without touching your saves, you can delete any `*.save.moomac.json` files and `autosave_*.save` files inside `~/Master of Orion/Saves`.

## Frequent questions

### Does Hatysa change my copy of *Master of Orion*?

No. Setup only reads from your installed copy (or from the GOG `.pkg`). UCP and all patched files live inside Hatysa's own folder in Application Support, so your original installation stays untouched.

### Can I delete *Master of Orion* after setup finishes?

Only if you set up Hatysa from the GOG `.pkg` installer, in which case Hatysa unpacked the data it needs into `source/` and you can delete the `.pkg` file. If you set up Hatysa using an installed copy of the game, keep it installed because Hatysa links directly to its files.

### Can I keep *Master of Orion* on an external drive?

Yes. Symbolic links work across drives as long as the external drive is connected when you play. If you move the game after setup, Hatysa will notice that it is missing the next time you launch and open the setup window so you can click Change and point it to the new location.

### Does the Steam version work?

Hatysa includes Steam path detection and the Steam version's UCP 6.4b file hash, so it is built to work with Steam. Nobody has tested it with Steam yet, so if you try it and run into a problem, please report what happened.

### Why is the Unofficial Code Patch required?

Hatysa relies on UCP 6.4b's fixes and data layout. Without UCP active, games can start, but turns will not finish properly.
