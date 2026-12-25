# Playing Hatysa

Hatysa runs the rules and simulation from your copy of *Master of Orion* (2016) behind a native Mac interface. It tries to stay faithful to how the game plays while making late-game turns much faster and adding a few conveniences that fit naturally on a Mac.

## What differs from the original game

Two parts of the original game are not here. There is no multiplayer. And the interface is in English only, even if the original game's `config.cfg` is set to another language.

On the other side, Hatysa adds a handful of quality-of-life improvements while keeping the core rules intact. By default, the look stays close to the original, but Display options let you switch map colony labels to Plates and switch the rest of the interface to Plates or Glass. Colony production queues hold up to 10 items instead of the original engine's 5, with items 6 through 10 waiting in Hatysa and sliding into the engine as slots open. In Research, clicking a technology researches it right away, while Shift-clicking adds another goal to a multi-step research plan that you can reorder or trim.

On the galaxy map, pressing `⌘F` opens a search palette that jumps to stars, colonies, planets, fleets, races, and technologies. You can mark a colony as your rally point with `⌃`-click on the map (or with the rally button on the colony screen) and send any selected fleet there with `⌃Y`. Under Options, you can tune how each kind of turn event interrupts you and keep up to 5 rotating autosaves plus a start-of-turn checkpoint.

Hatysa also patches a few bugs in the original game's libraries and mod data as it runs. Leader bonuses against Antarans and monsters now apply; a typo in the original kept them from working. A random event that a mod defines incompletely can no longer stall a turn. With the 5X mod, the Hyperspace Flux event works and Advanced Resource Extraction is connected to the rest of the tech tree.

## Battles

When one of your fleets attacks, or an enemy attacks you, choose Take command to fight the battle yourself or Auto-resolve to see only the result. If your fleet can escape an attack, you can also retreat. To skip the question, set Space battles to Auto-resolve in the Gameplay options. Battles where one side has no armed ships always resolve automatically.

The battle starts paused, so you can give your first orders before anything moves. The rules, damage and enemy AI are the game's own.

Auto-battle starts turned on: your captains choose targets, moves and formations for every ship you haven't given an order to. Your orders always come first. Turn it off to give every order yourself. To leave a battle early, open its menu and choose Let the captains finish, or order a retreat once it becomes available.

You can't save during a battle. If you quit in the middle of one, you go back to your last save. You also can't place your ships before a battle starts: the game chooses their positions.

| Key | Action |
|---|---|
| `Space` | Start, pause or resume |
| `,` and `.` | Slower and faster |
| `J` | Turn Auto-battle on or off |
| `1` to `9` | Select a group (`⌘` plus the number stores the selection as a group) |
| `Tab` | Select the next squadron |
| `⌘A` | Select every ship |
| `X`, `Z`, `H`, `N` | Move, attack, hold position, cease fire |
| `O` | Retreat |
| `Q` `W` `E` `R` `T` `Y` | Use a special |
| `A` `S` `D` `F` `G` | Circle, square, wedge, line and automatic formation |
| `V` | Center the view |
| `C` | View from above |
| `B` | Change which ships show health bars |
| `Esc` | Step back, or open the game menu |

## Options

Open Options from the main menu, from the pause menu (`Esc`), or at any time during a game with `⌘,`. You can switch tabs with the Left and Right arrow keys. Every tab except Shortcuts has a Defaults button at the bottom left that resets only that tab.

### Display

| Option | Default | What it does |
|---|---|---|
| Display mode | Windowed | Switches between Windowed, Fullscreen (opens its own macOS Space), and Borderless (covers the current Space while auto-hiding the menu bar and Dock). Press `⌘⏎` to toggle between windowed and fullscreen, or to return to windowed from borderless. |
| Monitor | Current display | Chooses which display Fullscreen and Borderless use. Disabled in Windowed mode. |
| Anti-aliasing | 2× | Off, 2×, or 4×. Smooths the edges of 3D objects. 4× uses about 200 MB more video memory and is capped at 2× outside Windowed mode. |
| Frame rate limit | 60 | 30, 60, or 120 frames per second for the map and 3D planets. 120 requires a ProMotion display. |
| Map background brightness | 60% | Adjusts nebula brightness on the galaxy map from 20% to 120%. |
| Planet labels | Original | Switches map colony labels between Original and Plates (population, growth progress, name, and production progress on one compact plate). |
| Interface style | Original | Switches icons, colors, and panel shapes across all other screens between Original, Plates (rounded controls, two-tone resource icons, hexagonal badges), and Glass (adds translucent glass panels, a split top bar, and a blurred map behind screens). Locked while a ship design has unsaved changes, an audience is open, or a post-turn report is showing. |
| 3D characters and GNN studio | On | Turns 3D leaders, advisors, and the GNN studio on or off. Turn it off for better performance; takes effect after restarting Hatysa. |

### Sound

| Option | Default | What it does |
|---|---|---|
| Sound | On | Mutes or unmutes all audio. You can toggle it anytime with `⌘⇧M`. |
| Overall volume | 80% | Master volume slider from 0% to 100%. |
| Music | 55% | Music volume slider from 0% to 100%. |
| Effects | 80% | Sound effects volume from 0% to 100%, with a Test button to preview the level. |
| Voices | 85% | Volume for your advisor and the GNN anchors, from 0% to 100%. |

### Gameplay

| Option | Default | What it does |
|---|---|---|
| Auto-turn | Off | Ends turns automatically until something needs your attention, such as a mandatory decision, an idle fleet, a battle, or a turn popup. You can also toggle it with the dot next to the turn number on the map, and press `Space` while it runs to stop it. |
| Space battles | Ask each time | Asks before each battle whether you want to command it, or always resolves it automatically. |
| Autosaves to keep | 3 | Off, 1, 3, or 5. Written at the end of each turn. |
| Save at the start of the turn | Off | Writes an extra checkpoint (`autosave_turnstart.save`) right before your first order of each turn. |
| Advisor voice | On | Enables or disables spoken advisor lines. |
| Animate your fleets | On | Shows or skips movement animations for your own fleets. |
| Animate other empires' fleets | On | Shows or skips movement animations for other empires' fleets. |
| Fleet travel speed | 1.75× | Adjusts fleet movement animation speed from 0.50× to 3.00×. |
| Reduce animations | Off | Turns off screen transitions, planet spin, and turn animations. Also available in the app's menu bar. |
| Keep planets orbiting | Off | Keeps planets orbiting when Reduce animations is on. Restart Hatysa to apply. |
| Keep planets spinning | Off | Keeps planets spinning when Reduce animations is on. Restart Hatysa to apply. |
| Camera speed | 1.00× | Adjusts how fast the camera flies to a system, fleet, or notice, from 0.50× to 2.50×. |
| Move the map from the screen edges | On | Enables edge panning in Fullscreen and Borderless modes. |
| Keep the zoom level | Off | Keeps your current zoom when the map moves to a system, fleet, or notice. |
| Check for new versions | On | Asks GitHub for the latest version each time Hatysa opens. If there is a newer one, a button in the main menu opens its download page. |

### Events

The Events tab controls how each event at the end of a turn appears: Full screen, Panel (a window floating over the map), or Notice (a single clickable row in the news strip).

Three Pace presets at the top configure all eleven event kinds at once. Cinematic uses full-screen scenes for everything except Leaders, which do not have a full-screen scene and use Panel. Balanced uses Full screen for major events (Lost colonies, Galactic Council, Colonization, War declared on you, and Antaran messages), Notice for GNN rankings, and Panel for everything else. Fast is the default and stops only for battles, decisions, and losses: Full screen for Lost colonies, Galactic Council, and Antaran messages; Panel for Battles, Bombardment, War declared on you, and Leaders; and Notice for Research, GNN stories, GNN rankings, and Colonization.

Below the presets, you can adjust each event individually: Battles, Lost colonies, Bombardment, Research, Galactic Council, GNN stories, GNN rankings, Leaders, Colonization, War declared on you, and Antaran messages. Lost colonies, Galactic Council, and War declared on you cannot be reduced to Notice because they require your attention, and completed research that requires choosing a branch always opens regardless of your Research setting.

### Shortcuts

The Shortcuts tab displays a read-only reference of the main bindings. On the galaxy map, you can also hold `?` at any time to pop up the shortcut overlay.

## Keyboard shortcuts

### Global and menu shortcuts

| Key | Action |
|---|---|
| `⌘O` | Load game |
| `⌘S` | Save game |
| `⌘T` | Research |
| `⌘F` | Search galaxy |
| `⌘,` | Options |
| `⌘⇧M` | Sound on or off |
| `⌘⏎` | Toggle full screen |
| Hold `?` | Show shortcut overlay on the map |

### Turn and map controls

| Key | Action |
|---|---|
| `⏎` | Next action (pending decision, next idle fleet, or end turn) |
| `⇧⏎` | End turn even with idle fleets (still stops for mandatory decisions) |
| `Space` | Stop auto-turn while it is running |
| `N` | Next alert |
| `V` | Show or hide the news strip |
| `Tab` | Toggle between zoomed-in view and full galaxy view |
| `H` or `Home` | Center on capital |
| `←` `↑` `↓` `→` | Move the map |
| `+`, `=`, or `Page Up` | Zoom in |
| `-` or `Page Down` | Zoom out |
| `M` | Move the selected fleet with a left click |
| `⌃`-click | Set or clear your rally point on a colony |
| `Esc` | Step back (cancel move, close panel, deselect fleet, or open pause menu) |

### Opening screens

`⌘1` through `⌘9` follow the top bar from left to right, while `F1` through `F6` keep the original game's function keys.

| Screen | Command key | Function key |
|---|---|---|
| Empire | `⌘1` | `F1` |
| Research | `⌘2` | `F3` |
| Races | `⌘3` | `F4` |
| Espionage | `⌘4` | |
| Leaders | `⌘5` | |
| Design | `⌘6` | |
| Planets | `⌘7` | `F5` |
| Fleets | `⌘8` | `F2` |
| Victory | `⌘9` | `F6` |

### Inside a colony

These follow UCP's colony bindings using Control plus a letter or number. They pause while you are typing in a search or rename field.

| Key | Action |
|---|---|
| `⌃P` | Focus on production |
| `⌃F` | Focus on food |
| `⌃R` | Focus on research |
| `⌃B` | Balanced focus |
| `⌃C` | Clean focus |
| `⌃G` | Focus on growth |
| `⌃0` to `⌃9` | Select autobuild template |
| `⌃A` | Toggle autobuild |
| `⌃U` | Toggle automatic pollution cleanup |
| `⌃T` | Add Trade Goods to the queue |
| `⌃I` | Remove Trade Goods from the queue |

### Selected fleet orders

When one of your fleets is selected on the map, each order currently available on its fleet bar responds to a single key.

| Key | Order |
|---|---|
| `A` | Attack |
| `U` | Unload colonists |
| `C` | Colonize |
| `B` | Build outpost or structure |
| `E` | Explore or stop exploring |
| `T` | Travel through wormhole or Antaran portal |
| `G` | Guard, block, blockade, stop guarding, or disengage |
| `Y` | Rally to your last fleet destination |
| `⌃Y` | Send fleet to your marked rally point |
| `S` | Skip this turn |
| `Z` | Sleep until given new orders |
| `R` | Refit ships to newest design |
| `X` | Scrap ships |

### Inside galaxy search (`⌘F`)

Use `↑` and `↓` to move through results, `Tab` or `⇧Tab` to switch categories (All, Stars, Colonies, Planets, Fleets, Races, Technologies), `⏎` to open the selected item, `⌘⏎` to show it on the map instead, and `Esc` to close the search overlay.

## Saves and compatibility with the original game

Hatysa reads and writes `.save` files in `~/Master of Orion/Saves` using the exact same format as the original game. You can pick up an existing save from the original game in Hatysa, and you can open a Hatysa save back in the original game as long as the same mods are enabled. Hatysa also reads and updates `HallOfFame.ucp` in that folder.

For extras that the original `.save` format cannot represent, Hatysa writes a companion file named `<save>.moomac.json` next to the `.save`. It holds slots 6 through 10 of extended colony queues, multi-goal research plans, and Adaptive Autobuild tracking. The original game ignores `.moomac.json` files. Each companion file stores a SHA-256 hash of its matching `.save`, so if you overwrite that save in the original game, Hatysa sees that the hash changed and ignores the stale companion file.

Rotating autosaves are saved as `autosave_1.save` (newest) through `autosave_5.save`, plus `autosave_turnstart.save` when start-of-turn checkpoints are enabled. Hatysa never writes `default.save`, leaving that name for the original game's autosave, and you cannot manually name a save `default` or anything starting with `autosave`. If you start or load a different game, Hatysa preserves the previous game's last autosave as `<Race>-<YYYYMMDD>-<turn> (last autosave).save` before rotating over it, unless that game already has a newer manual save.

You cannot save while a turn is paused waiting for a Galactic Council vote, an AI diplomacy proposal, a retreat decision, or an unresolved endgame screen. Answer the pending decision first, then save.

## Mods and load order

Install mods the same way as in the original game: copy each mod's folder into `~/Master of Orion/Mods`.

Open Mods from the main menu to turn mods on or off and set their load order. Use the up and down arrow buttons on each row (or the Up and Down arrow keys plus Space) to reorder and toggle them. Mods load from top to bottom, so a later mod overrides an earlier one. Keep Unofficial Code Patch turned on. If you turn it off, you can't apply the list and Hatysa shows the message "Unofficial Code Patch is required."

Click Apply to save your list to `~/Library/Application Support/Hatysa/mods.json` and restart the game engine with the new mod set. Hatysa never edits the original game's `config.cfg`.

When you load a save made with different mods or a different load order, Hatysa warns you ("This save was made with other mods") and lists which mods are inactive or newly active. You can cancel to adjust your mod list, or click Load anyway. Races added by a mod can only be chosen for a new game while that mod is turned on.

## Custom races

In the New Game race selection screen, click Customize to build a custom race, or pick a saved one from the Custom races dropdown.

On the left side of the Custom race screen, pick an appearance under Looks like (which sets your leader model, ship style, and visuals), give the preset a name under Save as, and set a Leader name. On the right, pick traits within the point budget shown on the screen. Negative traits give points back, and traits that exclude each other are marked "Not with" and the name of the other one. You can search traits by name or switch to Chosen to review what you picked.

Click Save to store the race in `~/Library/Application Support/Hatysa/custom_races.json`, or Use this race to take it straight into match setup. If you previously saved a custom race in the original game (stored in `config.cfg`), Hatysa also lists it under Saved races with a Built-in badge as read-only; selecting it and clicking Save creates an editable copy. Once a game starts, the custom race definition travels inside the `.save` file, so editing or deleting the preset later does not change existing games.

## Adaptive Autobuild

Hatysa includes an optional mod in the repository at `mods/Adaptive Autobuild`. It is not bundled inside `Hatysa.app`, so to add it, copy the `Adaptive Autobuild` folder into `~/Master of Orion/Mods`. Then open Mods from the main menu, turn on Adaptive Autobuild, and click Apply.

The mod adds an Adaptive template to every colony's autobuild menu. Instead of following a fixed list, it compares every building and terraforming project available on that planet with what your empire needs at the moment.

- **Emergencies come first.** Hunger, strikes and pollution that is about to degrade the planet are dealt with before anything else.
- **Each colony gets an early Star Base.** A food building goes first if the colony is starving, or a factory if the Star Base would take more than 10 turns.
- **The state of the empire matters.** Credits count for more when income is negative or the treasury is low, research when known rivals are ahead, orbital bases when command points run short, and defenses during a war or with enemies one or two jumps away.
- **The rest is ordered by how soon it pays back.** When nothing pays back soon, it builds missing defenses. It falls back to Trade Goods last, unless the treasury is nearly empty.

If something clearly better becomes available halfway through a building, Adaptive switches to it and keeps the progress already made. It never touches what you queued yourself. Ships, victory structures and the Antaran Portal are left to you.

Automatic pollution cleanup starts turned on in your colonies while the mod is active, and stays off in any colony where you turn it off.

The colony queue and the Empire screen show a short note on why Adaptive chose the current build. The Autobuild template popup shows what it would build next, what it left out and why. Its Use in all colonies button sets the template everywhere, but it doesn't turn autobuild on where it is off.

Adaptive applies only to the human player, and newly founded colonies adopt Adaptive automatically if your capital uses it. If you disable the mod later, colonies using Adaptive revert cleanly to Default when you load the save. If you open the save in the original game with the mod active, `AutoBuildQueue.yaml` provides a static fallback build order so the original game can still use the template.
