# Hatysa

![The opening screen of Hatysa](docs/images/opening-screen.jpg)

<sub>Space images: NASA and ESO/Igor Chekalin. See the [credits](CREDITS.md).</sub>

Do you feel like your copy of *Master of Orion* (2016) is way too slow? Even though you're using the official Mac version of the game? Did you try using Crossover/Wine to play the Windows version and realised it worked even worse? Well, this project is for you.

I really like this version of Master of Orion. It's the closest to MOO2. But the game is showing its age, uses SWF for every screen, and works increasingly slower the more you play and the bigger the galaxy you play in. After suffering with one more game with a 15 minute turn wait in the endgame, I decided to try and do this.

This program is an unofficial, free and open-source Mac client for *Master of Orion* (2016), for Apple silicon, which replaces the frontend of the game (interface, graphics and sound system) with native ones (SwiftUI, Metal, SceneKit), and it runs the rules from your copy without Unity.

You need your own copy of the game (GOG or Steam), and it uses most of the assets from it. Hatysa contains no files from the game.

The client is not a carbon copy of the original. I tried to make it the closest I could with some improvements, but the objective of the project is not creating a mirror, but an improved version of the game, without changing how it fundamentally works.

> This work includes trademarks and/or copyrighted works that are the exclusive property of Wargaming. All rights reserved by Wargaming. This work is unofficial and is not endorsed by Wargaming.

> This project was vibe-coded, using a series of agents (Opus, Neon, Astra in some places), and the maintainer is not a programmer, so there's no warranty. Please let me know if you find anything that behaves weirdly, so I can make the game as satisfying as possible.

## What you need

- A Mac with Apple silicon and macOS 26 or later.
- *Master of Orion* (2016) for Mac, from GOG or Steam. Keep it installed, because Hatysa reads its files. You can also use the GOG installer (the `.pkg` file) without installing the game. The Steam version should work too, but it hasn't been tested yet.
- The [Unofficial Code Patch 6.4b](https://www.moddb.com/mods/ucp/downloads) (UCP), a free mod. You don't need the download if your copy already has it installed.
- About 3 GB of free space, or 10 GB if you use the GOG installer.

## First launch

Download the zip from [Releases](https://github.com/arithon-f/hatysa/releases), open it and move Hatysa to your Applications folder. You can also [build it yourself](#build-it).

Hatysa finds the game, or lets you choose the GOG installer. It asks for the UCP download and converts what it needs. This takes a few minutes and happens once. Your copy of the game is not changed. Saved games are in `~/Master of Orion/Saves`, the same folder the original uses.

Hatysa is not notarized by Apple, so macOS blocks a downloaded copy the first time. Try to open it, then go to **System Settings ▸ Privacy & Security** and click **Open Anyway**. An app you build yourself is not blocked.

[Installing Hatysa](docs/installing.md) covers each step in more detail, along with error messages, updates and how to uninstall.

## What is different from the original

- You can command your battles or let them resolve automatically, but you can't place your ships before one starts.
- There is no multiplayer.
- The interface is in English only.
- There are a series of options to modernize the UI of the game, that are off by default.

[Playing Hatysa](docs/playing.md) explains the options, keyboard shortcuts, saves, mods and custom races.

## Build it

You need Xcode 26 or later (tested with 27.3), the .NET 11 SDK and [uv](https://docs.astral.sh/uv/). Then run:

    ./build.sh --ucp ~/Downloads/UnofficialCodePatch-Release.zip

Leave out `--ucp` if your copy of the game already has it. Use `--game <path>` if the game is not in the usual place, or to give it the GOG installer. The app is saved to `build/publica/Hatysa.app`.

The build needs the game too, because the engine compiles against the game's own libraries.

## How it works

| Folder | What it is |
|---|---|
| `MooMac/` | The app: every screen, the map, the 3D scenes and the sound |
| `HeadlessPrototype/MooServer/` | The engine: loads the game's rules and answers the app over JSON-RPC |
| `HeadlessPrototype/UnityPatcher/` | Adapts a private copy of the game's libraries, on your Mac, so they run without Unity. It also fixes a few bugs in them |
| `HeadlessPrototype/UnityBridge/` | The small part of Unity that the rules need |
| `tools/` | The setup and the scripts that convert images, models and sounds |
| `mods/Adaptive Autobuild/` | An optional mod with a smarter autobuild. To use it, copy its folder to `~/Master of Orion/Mods` |
| `free/` | Planet, nebula and asteroid images made from public NASA, ESA and ESO material |

[docs/architecture.md](docs/architecture.md) explains how the parts work together, and [docs/installer.md](docs/installer.md) explains the setup in detail. If you want to help, read [CONTRIBUTING.md](CONTRIBUTING.md) first. Most code comments are in Spanish. Issues and pull requests in English or Spanish are welcome.

Please don't add files from the game or from UCP to this repository, or code copied from them.

## License

The code is under the [MIT License](LICENSE). The images in `free/` keep the terms of their sources, listed in [CREDITS.md](CREDITS.md). The license does not cover *Master of Orion* or UCP, which belong to their owners.
