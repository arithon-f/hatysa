#!/usr/bin/env python3
"""
Recursos del bombardeo y la invasión (AssaultStage.swift):
  - modelos de lo que se puede atacar, con sus texturas a tamaño completo: las estaciones por raza de la batalla táctica
    (ContentPrefabs/tactical/ships/<raza>/<raza>_<tipo>) y las estructuras de la vista de colonia (ContentPrefabs/PlanetView/structure_<tipo>);
  - texturas de las explosiones, del escudo planetario y del humo (las de Bombard_*_FX, Shield_Impact_FX_Stg y Moo_Shield2) y del daño de los cascos.
Salida en <datos>/extracted/asalto/: modelos.json, modelos.bin, tex/*.jpg (modelos) y fx/*.png (máscaras grises de 512).
Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_asalto.py
"""
import json
import os
import shutil
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from PIL import Image, ImageOps  # noqa: E402
from extraer_objetos_sistema import autorrotaciones  # noqa: E402  (deja `malla` con el Quad de Unity)
from extraer_colonizacion import recorrer  # noqa: E402
from extraer_personajes import DATA_DIR, Bin  # noqa: E402



class Unico(Bin):
    """Las estaciones de todas las razas son la misma malla con otra textura: cada bloque se guarda una vez."""
    def __init__(self):
        super().__init__()
        self.vistos = {}

    def add(self, arr, dtype):
        k = np.ascontiguousarray(np.asarray(arr, dtype=dtype)).tobytes()
        if k not in self.vistos:
            self.vistos[k] = super().add(arr, dtype)
        return self.vistos[k]


OUT = os.path.join(rutas.EXTRACTED, "asalto")
ESTACIONES = ["starbase", "battlestation", "starfortress"]
ESTRUCTURAS = ["outpost", "jump_gate", "superscalar_gas_harvester"]
FX = ["Explosion_FX_D_1", "Explosion_FX_D_2", "Explosion_Wave_FX_D_1", "Explosion_Flare_FX_D_2",
      "Smoke_B", "Smoke_C", "PlanetShield_pattern_A", "Shield_Impact_Wave_FX_1", "Smoke_Noise_1", "Damage_Texture_1_D"]


def main():
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(os.path.join(OUT, "tex"))
    os.makedirs(os.path.join(OUT, "fx"))
    env = UnityPy.load(DATA_DIR)
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    cont = {}
    for item in rm["m_Container"]:
        path, ptr = (item[0], item[1]) if isinstance(item, (list, tuple)) else (item["first"], item["second"])
        cont[path.lower()] = ptr["m_PathID"]
    res = next(a for a in env.assets if a.name.endswith("resources.assets"))
    b, prefabs, hechas = Unico(), {}, set()
    with tempfile.TemporaryDirectory() as tmp:
        def jpg(rel):
            """El color sin el alfa, que en estos materiales es una máscara de brillo."""
            if not rel:
                return None
            nombre = os.path.basename(rel).removesuffix(".png").removesuffix("_rgb") + ".jpg"
            if nombre not in hechas:
                hechas.add(nombre)
                Image.open(os.path.join(tmp, os.path.basename(rel))).convert("RGB").save(os.path.join(OUT, "tex", nombre), quality=90)
            return nombre

        def exportar(nombre, ruta):
            if ruta not in cont:
                return
            root = res.objects[cont[ruta]].read()
            nodos, mallas, materiales, _ = recorrer(root, b, tmp, max_lado=2048)
            for n, g in zip(nodos, autorrotaciones(root)):
                n["rot"] = g
            nodos[0].update(t=[0, 0, 0], r=[0, 0, 0, 1])
            prefabs[nombre] = {"nodes": nodos, "meshes": mallas, "materials": [
                {"name": m["name"], "shader": m["shaderPath"], "diffuse": jpg((m["tex"].get("_MainTex") or {}).get("path")),
                 "illum": jpg((m["tex"].get("_Illum") or {}).get("path")), "normal": jpg(m.get("normal"))} for m in materiales]}
            print(nombre, len(nodos), "nodos", sum(m["vertexCount"] for m in mallas), "vértices", prefabs[nombre]["materials"])

        razas = sorted({p.split("/")[3] for p in cont if p.startswith("contentprefabs/tactical/ships/") and p.count("/") == 4})
        total = len(razas) * len(ESTACIONES) + len(ESTRUCTURAS)
        for i, (r, t) in enumerate((r, t) for r in razas for t in ESTACIONES):
            exportar(f"{r}_{t}", f"contentprefabs/tactical/ships/{r}/{r}_{t}")
            rutas.avance(i + 1, total)
        for t in ESTRUCTURAS:
            exportar(t.replace("superscalar_", ""), f"contentprefabs/planetview/structure_{t}")
    faltan = set(FX)
    for o in env.objects:
        if o.type.name == "Texture2D" and o.peek_name() in faltan:
            faltan.discard(o.peek_name())
            # Son máscaras: el alfa, o el brillo si no traen. En la de daño lo quemado es lo transparente
            img = o.read().image.convert("RGBA")
            a = img.getchannel("A")
            m = a if a.getextrema()[0] < 250 else img.convert("L")
            if o.peek_name() == "Damage_Texture_1_D":
                m = ImageOps.invert(m)
            m.resize((512, 512), Image.LANCZOS).save(os.path.join(OUT, "fx", o.peek_name() + ".png"))
    if faltan:
        sys.exit(f"faltan texturas: {sorted(faltan)}")
    with open(os.path.join(OUT, "modelos.bin"), "wb") as f:
        f.write(b.buf)
    with open(os.path.join(OUT, "modelos.json"), "w") as f:
        json.dump(prefabs, f)
    rutas.avance(total, total)
    print("listo:", len(prefabs), "modelos,", len(b.buf) // 1024, "KB")


if __name__ == "__main__":
    main()
