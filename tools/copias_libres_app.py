"""Genera las copias a tamaño de app de las imágenes libres elegidas (seleccion-final.json).

  ~/Builds/MOO2016/venv/bin/python -I tools/copias_libres_app.py

Salida en ~/Builds/MOO2016/libres/app/:
  nebulas/<nombre>.jpg  (las 12 favoritas, lado mayor ≤ 4096)
  nebulas/brillo.json   (brillo medio de cada nebulosa, 0…1: la app lo lee en vez de reabrir la imagen)
  mapas/<bioma>.jpg     (textura equirectangular 2048×1024 (4096×2048 si seleccion-final.json trae "ancho") de cada bioma, con huecos rellenados y costura 0/360
                         suavizada por tools/reparar_mapas_libres.py; los originales de libres/ no se tocan). Casi todos los biomas, los
                        gigantes gaseosos, los mundos de 5X y el Sol salen de tools/mundos_nasa.py, que se corre al final
  reparacion_mapas.json (qué se reparó en cada bioma)
SOLO_MAPAS=1 antepuesto al comando regenera solo los mapas.
Además deja la copia sin reparar en ~/Builds/MOO2016/capturas/mapas_reparados/_antes/ para comparar.
"""
import importlib.util
import json
import os
import shutil

import numpy as np
from PIL import Image

_spec = importlib.util.spec_from_file_location("reparar_mapas_libres", os.path.join(os.path.dirname(os.path.abspath(__file__)), "reparar_mapas_libres.py"))
reparar_mod = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(reparar_mod)
_spec_m = importlib.util.spec_from_file_location("mundos_nasa", os.path.join(os.path.dirname(os.path.abspath(__file__)), "mundos_nasa.py"))
mundos_mod = importlib.util.module_from_spec(_spec_m)
_spec_m.loader.exec_module(mundos_mod)
ANTES = os.path.expanduser("~/Builds/MOO2016/capturas/mapas_reparados/_antes")

Image.MAX_IMAGE_PIXELS = None
LIBRES = os.path.expanduser("~/Builds/MOO2016/libres")
SALIDA = os.path.join(LIBRES, "app")

sel = json.load(open(os.path.join(LIBRES, "seleccion-final.json")))
os.makedirs(os.path.join(SALIDA, "nebulas"), exist_ok=True)
os.makedirs(os.path.join(SALIDA, "mapas"), exist_ok=True)

SOLO_MAPAS = bool(os.environ.get("SOLO_MAPAS"))  # SOLO_MAPAS=1 salta las nebulosas (no se reescriben)
if not SOLO_MAPAS:
    brillo = {}
    for rel in sel["nebulas"]["favoritas"]:
        im = Image.open(os.path.join(LIBRES, rel)).convert("RGB")
        im.thumbnail((4096, 4096), Image.LANCZOS)
        nombre = os.path.splitext(os.path.basename(rel))[0]
        dst = os.path.join(SALIDA, "nebulas", nombre + ".jpg")
        im.save(dst, quality=90)
        # Luminancia media de la copia reducida a 32×32, como la calculaba GalaxyMetalView
        px = list(im.resize((32, 32), Image.BOX).getdata())
        brillo[nombre] = round(max(sum(0.299 * r + 0.587 * g + 0.114 * b for r, g, b in px) / (32 * 32 * 255), 0.02), 4)
        print(dst, im.size, brillo[nombre])
    json.dump(brillo, open(os.path.join(SALIDA, "nebulas", "brillo.json"), "w"), indent=1, sort_keys=True)


os.makedirs(ANTES, exist_ok=True)
informe = {}
for bioma, d in sorted(sel["biomas"].items()):
    if bioma in mundos_mod.MAPAS:
        continue   # los hace tools/mundos_nasa.py, al final
    ancho = d.get("ancho", 2048)  # el Terran sale a 4096×2048: el planeta de la pantalla de título mide 1080 pt
    im = Image.open(os.path.join(LIBRES, d["mapa"])).convert("RGB").resize((ancho, ancho // 2), Image.LANCZOS)
    im.save(os.path.join(ANTES, bioma + ".jpg"), quality=90)
    # JPEG ida y vuelta para reparar sobre lo mismo que se veía antes (mismas máscaras y umbrales)
    base = np.array(Image.open(os.path.join(ANTES, bioma + ".jpg")).convert("RGB"))
    rep, inf = reparar_mod.reparar(bioma, base)
    informe[bioma] = inf
    dst = os.path.join(SALIDA, "mapas", bioma + ".jpg")
    if not inf["mascara_px"] and not inf["costura"] and not inf.get("textura_borrosa"):
        shutil.copyfile(os.path.join(ANTES, bioma + ".jpg"), dst)  # sin cambios: no se recomprime
    else:
        Image.fromarray(rep).save(dst, quality=95)
    print(dst, im.size, inf)
json.dump(informe, open(os.path.join(SALIDA, "reparacion_mapas.json"), "w"), indent=1, sort_keys=True)
mundos_mod.generar()
