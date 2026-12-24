#!/usr/bin/env python3
"""
Extrae los bitmaps de los SWF de la interfaz a <raíz>/extracted/swf/<película>/<id>.png|jpg (AssetCatalog.swf y
ColonySwfAssets.swf los piden por película e id).

- Solo las películas que lee MooMac, con todos sus bitmaps: varios ids se calculan o los manda el servidor.
- DefineBitsLossless/2 (20 y 36) → PNG con el RGB tal como viene, ya multiplicado por el alfa (HUD.premultipliedIcon
  cuenta con eso); DefineBitsJPEG2 (21) → el JPG embebido.
- EmpireTopBar/trim: los íconos de la barra superior recortados a su parte visible (alfa > 8).

Solo lectura sobre el juego. Uso: python -I tools/extraer_swf.py
"""
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402
from swf_fuentes_a_ttf import leer_swf  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "swf")
PELICULAS = ["AutoTurn", "Colonization", "EmpireBottomBar", "EmpireManagement", "EmpireTopBar", "Espionage", "FleetCompare",
             "FleetControl", "FleetManagement", "GNN", "GalaxyEvents", "LeaderPopup", "LoadingScreen", "MainMenu",
             "MatchSetup", "OverPlanetInfo", "PathToVictory", "PlanetView/Planet", "PlanetView/PlanetBasis",
             "ResearchView/ResearchComplete", "ResearchView/ResearchManagement", "ResearchView/TechTree",
             "ShipBlueprintManagement", "ShipUpgradePopup", "ShipsIcons"]
# Íconos de la barra superior (HUD.swift): normal, encima y apretado de cada botón, y los de los recursos
RECORTES = [121, 125, 131, 136, 140, 146, 151, 155, 161, 166, 170, 176, 181, 185, 191, 196, 200, 206, 211, 215, 221, 226,
            230, 236, 241, 245, 251, 256, 260, 266, 400, 406, 412, 418, 423]


def bitmap(tag, d):
    """(id, imagen PIL o bytes de un JPG) de una etiqueta DefineBits*, o None."""
    if tag == 21:
        # Algunos JPEG2 de Flash anteponen un par EOI+SOI de más
        jpg = d[2:]
        return struct.unpack_from("<H", d)[0], jpg[4:] if jpg.startswith(b"\xff\xd9\xff\xd8") else jpg
    if tag not in (20, 36):
        return None
    num, formato, ancho, alto = struct.unpack_from("<HBHH", d)
    if formato != 5:
        raise ValueError(f"bitmap {num}: formato {formato} sin soporte")
    a = np.frombuffer(zlib.decompress(d[7:]), np.uint8, ancho * alto * 4).reshape(alto, ancho, 4)
    # Viene como ARGB; en DefineBitsLossless el primer byte no se usa
    return num, Image.fromarray(a[..., [1, 2, 3, 0]] if tag == 36 else a[..., 1:].copy())


def main():
    total = 0
    for i, pelicula in enumerate(PELICULAS):
        carpeta = os.path.join(OUT, os.path.basename(pelicula))
        os.makedirs(carpeta, exist_ok=True)
        for tag, d in leer_swf(os.path.join(rutas.STREAMING, pelicula + ".swf")):
            b = bitmap(tag, d)
            if b is None:
                continue
            num, img = b
            if isinstance(img, bytes):
                with open(os.path.join(carpeta, f"{num}.jpg"), "wb") as f:
                    f.write(img)
            else:
                img.save(os.path.join(carpeta, f"{num}.png"))
            total += 1
        rutas.avance(i + 1, len(PELICULAS))
    barra = os.path.join(OUT, "EmpireTopBar")
    os.makedirs(os.path.join(barra, "trim"), exist_ok=True)
    for num in RECORTES:
        im = Image.open(os.path.join(barra, f"{num}.png"))
        im.crop(im.getchannel("A").point(lambda v: 255 if v > 8 else 0).getbbox()).save(os.path.join(barra, "trim", f"{num}.png"))
    print(f"[swf] listo: {total} bitmaps de {len(PELICULAS)} películas en {OUT}")


if __name__ == "__main__":
    main()
