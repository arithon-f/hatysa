#!/usr/bin/env python3
"""
Extrae los TextAsset de Resources que lee el motor (Resources.Load de GameplayData/… y DiplomacyView/…) a
<raíz>/extracted/Resources/<ruta del juego>.yaml, con los mismos bytes. Los sirve HeadlessUnityBridge.ResourcesLoad.

Solo lectura sobre el juego. Uso: python -I tools/extraer_recursos.py
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import UnityPy  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "Resources")


def main():
    env = UnityPy.load(os.path.join(rutas.DATA_DIR, "mainData"))
    archivo = next(iter(env.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    abiertos, hechos = {}, set()
    for ruta, ptr in rm["m_Container"]:
        if not ruta.startswith(("gameplaydata/", "diplomacyview/")):
            continue
        origen = externos[ptr["m_FileID"] - 1]
        if origen not in abiertos:
            abiertos[origen] = next(iter(UnityPy.load(os.path.join(rutas.DATA_DIR, origen)).files.values()))
        obj = abiertos[origen].objects[ptr["m_PathID"]]
        if obj.type.name != "TextAsset":
            continue
        destino = os.path.join(OUT, ruta + ".yaml")
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(obj.read().m_Script.encode("utf-8", "surrogateescape"))
        hechos.add(ruta)
    print(f"[recursos] listo: {len(hechos)} archivos en {OUT}")


if __name__ == "__main__":
    main()
