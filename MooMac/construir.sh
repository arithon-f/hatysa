#!/bin/bash
# Compila MooServer (.NET 11 arm64) y MooMac (SwiftUI + Metal) fuera de ~/Projects,
# arma «~/Applications/Hatysa.app» con su motor, su Python y las imágenes libres (docs/installer.md),
# estampa SDK real con vtool y firma ad hoc.
#   ./construir.sh            compila y abre (datos en ~/Builds/MOO2016)
#   ./construir.sh --sin-abrir
#   ./construir.sh --publica  la versión para otros: datos en Application Support, queda en ~/Builds/MOO2016/publica/ y no se abre (build.sh la usa)
#   ./construir.sh --prueba   queda en ~/Builds/MOO2016/comprobar/nueva/ y no se abre: es la que revisa tools/comprobar.sh
set -euo pipefail
cd "$(dirname "$0")"

B="${MOO_BUILD_DIR:-$HOME/Builds/MOO2016}"
APP="$HOME/Applications/Hatysa.app"
[ "${1:-}" = "--publica" ] && APP="$B/publica/Hatysa.app"
[ "${1:-}" = "--prueba" ] && APP="$B/comprobar/nueva/Hatysa.app"
# Una copia de trabajo (worktree) compila en sus propias carpetas
COPIA="$(basename "$(cd .. && pwd)")"
SCRATCH="$B/swift-build"
if [ "$COPIA" != MOO2016 ]; then
  export MOO_OUT="${MOO_OUT:-$B/copias/$COPIA}"
  SCRATCH="$MOO_OUT/swift-build"
fi
OUT="${MOO_OUT:-$B}"
mkdir -p "$(dirname "$APP")" "$SCRATCH"

# 1. Motor y parcheador, los dos con el mismo .NET adentro
# El motor manda: su System.Runtime.Serialization.Formatters (la que sabe leer las galaxias del juego) no es la de .NET
ENGINE="$OUT/engine"
rm -rf "$ENGINE" "$OUT/patcher"
(publicar() { dotnet publish ../HeadlessPrototype/$1/$1.csproj -c Release -r osx-arm64 --self-contained -v quiet -nologo -o "$2"; }
publicar MooServer "$ENGINE" && publicar UnityPatcher "$OUT/patcher" && { cp -Rn "$OUT/patcher/" "$ENGINE/" || true; }) &
MOTOR=$!   # a la vez que Swift

# Python del instalador
PY="$(bash ../tools/python_instalador.sh)"

# 2. Compilar MooMac en Release fuera de Google Drive
# Sin las rutas de este Mac en el binario
swift build -c release --scratch-path "$SCRATCH" -Xswiftc -file-prefix-map -Xswiftc "$PWD=/src"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)/MooMac"
wait $MOTOR || { echo "No compiló el motor"; exit 1; }
[ -x "$BIN" ] || { echo "No se encontró el binario compilado en $BIN"; exit 1; }

# 3. Armar bundle atómicamente
NUEVA="$APP.nueva"
rm -rf "$NUEVA"
mkdir -p "$NUEVA/Contents/MacOS" "$NUEVA/Contents/Resources"
cp Recursos/Info.plist "$NUEVA/Contents/Info.plist"
cp "$BIN" "$NUEVA/Contents/MacOS/Hatysa"
[ "${1:-}" = "--publica" ] || /usr/libexec/PlistBuddy -c "Add :MOODataDir string $B" "$NUEVA/Contents/Info.plist"

RES="$NUEVA/Contents/Resources"
cp -Rc "$ENGINE" "$RES/engine"
mkdir -p "$RES/setup" "$RES/free"
LIBRES=../free   # en el repositorio público vienen adentro
[ -d "$LIBRES" ] || LIBRES="$B/libres/app"
MAPAS="${MOO_MAPAS:-$LIBRES/mapas}"   # MOO_MAPAS: mapas en prueba, sin tocar los de la app instalada
[ -f "$MAPAS/sun.jpg" ] && [ -f "$MAPAS/gas_giant_4.jpg" ] && [ -f "$MAPAS/gaia_4.jpg" ] && [ -f "$MAPAS/nazin_2.jpg" ] && [ -f "$LIBRES/rocas/rocas.bin" ] || { echo "Faltan mapas: corre tools/mundos_nasa.py y tools/rocas_nasa.py"; exit 1; }
cp -Rc "$PY" "$RES/setup/python"
cp -R ../tools/instalar "$RES/setup/instalar"
cp ../tools/{ext*,rutas,fsb5,swf_fuentes_a_ttf}.py ../tools/fsb5_vorbis.json.xz "$RES/setup/"
# Copias a 1024 px para los globos de las listas: leer ahí los mapas completos trababa la pantalla
mkdir -p "$MAPAS/1024"
for m in "$MAPAS"/*.jpg; do
  c="$MAPAS/1024/$(basename "$m")"
  [ "$c" -nt "$m" ] || sips -Z 1024 -s formatOptions 92 "$m" --out "$c" >/dev/null || exit 1
done
cp -Rc "$MAPAS" "$RES/free/mapas"
cp -Rc "$LIBRES/nebulas" "$LIBRES/rocas" "$RES/free/"
cp ../CREDITS.md ../LICENSE "$RES/"
# Licencias de lo que va compilado adentro; las de .NET, de la misma versión que lleva el motor
cp -R Recursos/licenses "$RES/licenses"
NET="${NUGET_PACKAGES:-$HOME/.nuget/packages}/microsoft.netcore.app.runtime.osx-arm64/$(sed -n 's/.*"version": "\(.*\)".*/\1/p' "$ENGINE/MooServer.runtimeconfig.json" | head -1)"
cp "$NET/LICENSE.TXT" "$RES/licenses/dotnet.txt"
cp "$NET/THIRD-PARTY-NOTICES.TXT" "$RES/licenses/dotnet-third-party.txt"
find "$RES/setup" -name __pycache__ -prune -exec rm -rf {} +

cp Recursos/AppIcon.icns "$RES/AppIcon.icns"   # tools/generar_icono.py

MINOS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Recursos/Info.plist)
SDKVER=$(xcrun --show-sdk-version)
vtool -set-build-version macos "$MINOS" "$SDKVER" -replace \
  -output "$NUEVA/Contents/MacOS/Hatysa.sdk" "$NUEVA/Contents/MacOS/Hatysa"
mv "$NUEVA/Contents/MacOS/Hatysa.sdk" "$NUEVA/Contents/MacOS/Hatysa"
strip -S "$NUEVA/Contents/MacOS/Hatysa" 2>/dev/null
chmod +x "$NUEVA/Contents/MacOS/Hatysa"

codesign --force --deep --sign - "$NUEVA" >/dev/null 2>&1

rm -rf "$APP"
mv "$NUEVA" "$APP"
echo "Compilado y empaquetado en: $APP"

if [ -z "${1:-}" ]; then
  open "$APP"
fi
