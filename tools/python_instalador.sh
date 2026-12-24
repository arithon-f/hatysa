#!/bin/bash
# Arma el Python que va dentro de la app: CPython portable con las bibliotecas de instalar/requisitos.txt. Escribe su carpeta en la salida.
# Se rehace solo si cambia esa lista o este archivo. MOO_BUILD_DIR: carpeta de compilación (por defecto ~/Builds/MOO2016).
set -euo pipefail
REQ="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/instalar/requisitos.txt"
D="${MOO_BUILD_DIR:-$HOME/Builds/MOO2016}/setup-python"
PY="$D/$(cat "$REQ" "${BASH_SOURCE[0]}" | shasum | cut -c1-12)"
if [ ! -x "$PY/bin/python3" ]; then
  rm -rf "$PY.nuevo"
  mkdir -p "$D"
  uv python install -q 3.13 >&2
  cp -Rc "$(cd "$(dirname "$(readlink -f "$(uv python find --managed-python 3.13)")")/.." && pwd)" "$PY.nuevo"
  uv pip install -q --python "$PY.nuevo/bin/python3" --break-system-packages --no-deps -r "$REQ" >&2
  (cd "$PY.nuevo" && rm -rf include share lib/tcl* lib/tk* lib/itcl* lib/thread* lib/libtcl* lib/pkgconfig \
    lib/python3.13/{idlelib,tkinter,test,turtledemo,ensurepip,config-*} lib/python3.13/site-packages/pip*)
  # Sin las rutas de este Mac: los comandos sueltos (no se usan), la configuración de compilación y el nombre de la biblioteca
  find "$PY.nuevo/bin" ! -type d ! -name python3 ! -name python3.13 -delete
  find "$PY.nuevo" \( -name '_sysconfigdata*.py' -o -name '_sysconfig_vars*.json' -o -name RECORD -o -name direct_url.json \) -exec sed -i '' "s#$HOME[^'\" ,]*#/python#g" {} +
  install_name_tool -id @rpath/libpython3.13.dylib "$PY.nuevo/lib/libpython3.13.dylib" 2>/dev/null
  codesign --force --sign - "$PY.nuevo/lib/libpython3.13.dylib" 2>/dev/null
  find "$PY.nuevo" -name __pycache__ -prune -exec rm -rf {} +
  mv "$PY.nuevo" "$PY"
fi
echo "$PY"
