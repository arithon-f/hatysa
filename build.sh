#!/bin/bash
# Builds Hatysa.app from source, into build/publica.
#   ./build.sh [--game <app or folder>] [--ucp <zip or folder>]
# It needs your own copy of Master of Orion (2016) for Mac: the engine compiles against its libraries. Nothing in it is changed.
set -euo pipefail
cd "$(dirname "$0")"
for c in swift dotnet uv vtool; do
  command -v "$c" >/dev/null || { echo "Missing: $c. The README lists what you need."; exit 1; }
done
export MOO_BUILD_DIR="$PWD/build" MOO_OUT="$PWD/build" MOO_DATA_DIR="$PWD/build/game"
mkdir -p "$MOO_BUILD_DIR"

echo "1/3 Preparing Python"
PY="$(bash tools/python_instalador.sh)"

echo "2/3 Preparing the game's libraries"
dotnet publish HeadlessPrototype/UnityPatcher/UnityPatcher.csproj -c Release -r osx-arm64 --self-contained -v quiet -nologo -o build/patcher
"$PY/bin/python3" -I -B tools/instalar/instalar.py --data "$MOO_DATA_DIR" --patcher "'$PWD/build/patcher/UnityPatcher'" --only patched "$@"

echo "3/3 Building the app"
bash MooMac/construir.sh --publica
