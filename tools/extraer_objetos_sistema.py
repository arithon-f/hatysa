#!/usr/bin/env python3
"""
Modelos 3D de los objetos de la vista de sistema para la capa SceneKit del mapa (GalaxySystemObjects3D.swift):
  - estructuras de la Space Factory por raza (ContentPrefabs/FleetIconsStarSystem/<raza>/<raza>_<tipo>) y la obra en
    curso (fleeticon_build_in_prog), con sus partes FX (anillo de la mina, centro del jump gate);
  - el cúmulo del campo de asteroides (AsteroidRing_Header) y el de las ruinas antaranas (AntaranRelic), de la escena de
    galaxia (sharedassets19), más la roca suelta (asteroid_A) para el anillo de 250 rocas de AsteroidField;
  - el sistema de partículas de obra activa (fleeticon_BuildingActive) y el brillo de las ruinas: solo textura y color.
Cada nodo lleva su AutoRotate (rotationSpeed en grados/s, eje local de Unity) para que la app lo haga girar.
Salida en ~/Builds/MOO2016/extracted/objetos_sistema/: objetos.json, objetos.bin y tex/*.png.
Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_objetos_sistema.py
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
import extraer_colonizacion  # noqa: E402
from extraer_colonizacion import recorrer  # noqa: E402
from extraer_personajes import DATA_DIR, Bin, children, comp, export_texture, material_props  # noqa: E402
from extraer_gnn import Raw, mono  # noqa: E402

_malla = extraer_colonizacion.malla


def _malla_segura(go, mr_o, b, tex_dir, cache, mat_index, materiales, max_lado=None):
    """El Quad integrado de Unity («unity default resources», centro del jump gate) no viene en la instalación:
    se arma igual (1×1 en XY, mirando a -Z) con el material del MeshRenderer."""
    try:
        return _malla(go, mr_o, b, tex_dir, cache, mat_index, materiales, max_lado)
    except FileNotFoundError:
        mp = mr_o.read().m_Materials[0]
        mk = (mp.deref().assets_file.name, mp.deref().path_id)
        if mk not in mat_index:
            info = material_props(mp, tex_dir, cache)
            info["name"] = mp.deref().read().m_Name
            mat_index[mk] = len(materiales)
            materiales.append(info)
        pos = np.array([[-.5, -.5, 0], [.5, -.5, 0], [.5, .5, 0], [-.5, .5, 0]], np.float32)
        nor = np.array([[0, 0, 1]] * 4, np.float32)
        uv = np.array([[0, 0], [1, 0], [1, 1], [0, 1]], np.float32)
        idx = np.array([0, 1, 2, 0, 2, 3], np.uint32)
        return {"name": go.m_Name, "vertexCount": 4, "positions": b.add(pos, "<f4"), "normals": b.add(nor, "<f4"),
                "uv": b.add(uv, "<f4"), "colors": None,
                "submeshes": [{"indices": b.add(idx, "<u4"), "count": 6, "material": mat_index[mk]}]}


extraer_colonizacion.malla = _malla_segura

OUT = os.path.join(rutas.EXTRACTED, "objetos_sistema")
TIPOS = ["mine", "asteroid_lab", "gas_harvester", "starbase", "battlestation", "outpost", "jump_gate"]


def autorrotaciones(root):
    """Velocidad de AutoRotate de cada GameObject activo, en el mismo orden en que recorrer() numera los nodos."""
    out = []

    def walk(go):
        if not go.m_IsActive or go.m_Name in ("UltraWideCanvas", "colision"):
            return
        mb = mono(go, "AutoRotate")
        v = None
        if mb is not None:
            r = Raw(mb)
            r.boolean()   # autoDisableOnInvisible
            v = [r.f32(), r.f32(), r.f32()]
        out.append(v)
        for ch in children(go):
            walk(ch)

    walk(root)
    return out


def particulas(root, tex_dir, cache):
    """Textura y color de cada ParticleSystemRenderer activo del subárbol (sin simular el sistema)."""
    out = []

    def walk(go):
        if not go.m_IsActive:
            return
        pr = comp(go, "ParticleSystemRenderer")
        if pr is not None:
            try:
                mat = pr.read().m_Materials[0]
                mo = mat.deref().read()
                tex, color = None, [1, 1, 1, 1]
                for k, v in mo.m_SavedProperties.m_TexEnvs:
                    if (k if isinstance(k, str) else k.name) == "_MainTex":
                        tex = export_texture(v.m_Texture, tex_dir, cache, alpha=True)
                tt = mat.deref().read_typetree()["m_SavedProperties"]["m_Colors"]
                for k, v in tt:
                    if (k if isinstance(k, str) else k["name"]) in ("_TintColor", "_Color"):
                        color = [v["r"], v["g"], v["b"], v["a"]]
                        break
                if tex:
                    out.append({"name": go.m_Name, "tex": tex, "color": color, "material": mo.m_Name})
            except Exception:
                pass
        for ch in children(go):
            walk(ch)

    walk(root)
    return out


def main():
    os.makedirs(os.path.join(OUT, "tex"), exist_ok=True)
    env = UnityPy.load(DATA_DIR)
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    cont = {}
    for item in rm["m_Container"]:
        path, ptr = (item[0], item[1]) if isinstance(item, (list, tuple)) else (item["first"], item["second"])
        cont[path.lower()] = ptr["m_PathID"]
    res = next(a for a in env.assets if a.name.endswith("resources.assets"))
    escena = next(a for a in env.assets if a.name.endswith("sharedassets19.assets"))
    b = Bin()
    tex_dir = os.path.join(OUT, "tex")
    cache = {}
    prefabs = {}

    def exportar(nombre, root, saltar_raiz=False):
        nodos, mallas, materiales, _ = recorrer(root, b, tex_dir)
        giros = autorrotaciones(root)
        for i, n in enumerate(nodos):
            n["rot"] = giros[i] if i < len(giros) else None
        if saltar_raiz and nodos:   # la raíz del prefab de escena lleva la posición en la galaxia
            nodos[0]["t"], nodos[0]["r"], nodos[0]["s"] = [0, 0, 0], [0, 0, 0, 1], [1, 1, 1]
        mats = [{"name": m.get("name", ""), "shader": m["shaderPath"], "queue": m["queue"],
                 "tex": (m["tex"].get("_MainTex") or {}).get("path"),
                 "color": m["colors"].get("_Color") or m["colors"].get("_TintColor") or [1, 1, 1, 1]} for m in materiales]
        prefabs[nombre] = {"nodes": nodos, "meshes": mallas, "materials": mats, "particles": particulas(root, tex_dir, cache)}
        print(nombre, len(nodos), "nodos", len(mallas), "mallas", [m["shader"] for m in mats])

    razas = sorted({p.split("/")[2] for p in cont if p.startswith("contentprefabs/fleeticonsstarsystem/") and p.count("/") == 3})
    for r in razas:
        for t in TIPOS:
            pid = cont.get(f"contentprefabs/fleeticonsstarsystem/{r}/{r}_{t}")
            if pid is not None:
                exportar(f"{r}_{t}", res.objects[pid].read())
    for extra in ("fleeticon_build_in_prog", "fleeticon_buildingactive"):
        exportar(extra.replace("fleeticon_", ""), res.objects[cont[f"contentprefabs/fleeticonsstarsystem/{extra}"]].read())
    # Cúmulos de la escena de galaxia: AsteroidRing (521) y AntaranRelic (520), sin el anillo (lo arma la app)
    for o in escena.objects.values():
        if o.type.name != "GameObject":
            continue
        nm = o.peek_name()
        if nm in ("AsteroidRing_Header", "AntaranRelic") and nm not in prefabs:
            go = o.read()
            if nm == "AntaranRelic" and not children(go):
                continue
            hijo = next((c for c in children(go) if c.m_Name == "AntaranRelic"), None) if nm == "AntaranRelic" else go
            if hijo is None:
                continue
            exportar(nm, hijo)
        if nm == "asteroid_A" and "asteroid_A" not in prefabs:
            exportar("asteroid_A", o.read(), saltar_raiz=True)
    with open(os.path.join(OUT, "objetos.bin"), "wb") as f:
        f.write(b.buf)
    with open(os.path.join(OUT, "objetos.json"), "w") as f:
        json.dump({"prefabs": prefabs}, f)
    print("listo:", len(prefabs), "prefabs,", len(b.buf) // 1024, "KB")


if __name__ == "__main__":
    main()
