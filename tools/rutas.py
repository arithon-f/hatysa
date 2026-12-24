"""
Carpetas de entrada y salida de los scripts de extracción (docs/installer.md):
- MOO_GAME_DATA: la carpeta Data del juego (el espejo game/Data que arma tools/instalar/instalar.py).
- MOO_DATA_DIR: la raíz de los datos; cada script escribe en <raíz>/extracted/…
Sin variables: ~/Builds/MOO2016 y su espejo o, si todavía no existe, el juego instalado (solo lectura).

Importarlo antes que UnityPy: deja un módulo vacío en lugar de fmod_toolkit, que UnityPy importa siempre y que trae la
librería propietaria de FMOD. El audio lo lee tools/fsb5.py.
"""
import os
import sys
import types

sys.dont_write_bytecode = True   # sin tools/__pycache__: la carpeta sincroniza con Drive y en la app va firmada
sys.modules["fmod_toolkit"] = types.ModuleType("fmod_toolkit")

RAIZ = os.environ.get("MOO_DATA_DIR") or os.path.expanduser("~/Builds/MOO2016")
JUEGO_INSTALADO = "/Applications/Master of Orion.app/Contents/Resources/game/MasterOfOrion.app/Contents/Resources/Data"
_espejo = os.path.join(RAIZ, "game/Data")
DATA_DIR = os.environ.get("MOO_GAME_DATA") or (_espejo if os.path.isdir(_espejo) else JUEGO_INSTALADO)
STREAMING = os.path.join(DATA_DIR, "StreamingAssets")
RECURSOS_UNITY = os.path.join(os.path.dirname(DATA_DIR), "unity default resources")
EXTRACTED = os.path.join(RAIZ, "extracted")


def avance(hechos, total):
    """Avance para el instalador (MOO_AVANCE=1): una línea «@avance hechos total» en stdout."""
    if os.environ.get("MOO_AVANCE"):
        print(f"@avance {hechos} {total}", flush=True)
