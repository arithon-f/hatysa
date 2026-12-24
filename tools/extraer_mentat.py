#!/usr/bin/env python3
"""
Extrae el asesor de investigación (el «Mentat» de cada raza) y el proyector holográfico de la pantalla de Investigación de
Master of Orion (2016) a ~/Builds/MOO2016/extracted/mentats/<raza>/ para que MooMac los dibuje con SceneKit
(Screens/ResearchMentat3D.swift, que reutiliza DiplomacyCharacter3D).

De dónde sale cada cosa:
- El Mentat: prefab `contentprefabs/mentats/<raza>_mentat` (StageResearchView.InstantiateMentat lo cuelga de «Container»
  con rotación local nula). Su Animator (MentatVisual) tiene los idles 54_Research_Idle (Investigación) y 53_Discover_Idle
  (Investigación completada) y un clip por evento de MentatResearchEvent (11 New Tech Added…, 42 Possitive 1…): el número
  del clip es el del nombre del sonido del evento («05 filler dialogue/42 possitive 1»). La cámara del plano es la del
  propio prefab (Shot_CAM_CTRL/CameraUsing): el escenario le cuelga su cámara.
  Se arma con tools/extraer_personajes.py (extraer), con el mismo formato personaje.json / personaje.bin / tex.
- El proyector («tubo»): la escena level19 («StageD - Research View»): Container/Holoproyector (pedestal Holographic_Proj,
  los planos animados de Holographic_Proj_Anim, dos luces y tres sistemas de partículas) y ResearchView_background.
  Las mallas se agregan como `props` del mismo personaje.json, en el espacio de Container (el del Mentat). Las partículas y
  el clip del proyector van en proyector.json (la app los emula).
- mentat.json: por clip, el instante del evento de animación que da la voz (Speak / PlayVoice / PlayVO), para sincronizar.

Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_mentat.py [raza …] [--force]
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
import extraer_personajes as ep  # noqa: E402

OUT_ROOT = os.path.join(rutas.EXTRACTED, "mentats")
RAZAS = ["alkari", "bulrathi", "darlok", "elerian", "gnolam", "human", "klackon", "meklar", "mrrshan", "psilon",
         "sakkra", "silicoid", "terran", "trilarian"]
# Idles del MentatVisual: en Investigación y en Investigación completada (DiscoverPos)
IDLES = {"research": "54_Research_Idle", "discover": "53_Discover_Idle"}
NIVEL = "level19"
EVENTOS_VOZ = {"Speak", "PlayVoice", "PlayVO"}


def eventos_voz(env_res, pid):
    """Instante (s) del primer evento de voz de cada clip del Animator del Mentat."""
    af = next(iter(env_res.files.values()))
    root = af.objects[pid].read()
    anim = ep.find_animator(root)
    ctrl = ep.comp(anim, "Animator").read().m_Controller.deref().read()
    out = {}
    for p in ctrl.m_AnimationClips:
        tt = p.deref().read_typetree()
        ts = [e["time"] for e in tt.get("m_Events", []) if e["functionName"] in EVENTOS_VOZ]
        out[tt["m_Name"].lower()] = {"speak": min(ts) if ts else None,
                                     "duration": tt["m_MuscleClip"]["m_StopTime"] - tt["m_MuscleClip"]["m_StartTime"]}
    return out


def cargar_nivel():
    D = ep.DATA_DIR
    env = UnityPy.load(*[os.path.join(D, f) for f in
                         [NIVEL, "sharedassets19.assets", "sharedassets0.assets", "sharedassets2.assets",
                          "sharedassets3.assets", "sharedassets20.assets"]],
                       rutas.RECURSOS_UNITY)
    f = next(v for k, v in env.files.items() if k.endswith(NIVEL))
    por_nombre = {}
    for o in f.objects.values():
        if o.type.name == "GameObject":
            go = o.read()
            por_nombre.setdefault(go.m_Name, go)
    return por_nombre


def agregar_proyector(out_dir, nivel):
    """Agrega a personaje.json las mallas del proyector y el fondo de level19 (en el espacio de Container)."""
    pj_path = os.path.join(out_dir, "personaje.json")
    pj = json.load(open(pj_path))
    b = ep.Bin()
    b.buf = bytearray(open(os.path.join(out_dir, "personaje.bin"), "rb").read())
    nodes, props, materiales = pj["nodes"], pj["props"], pj["materials"]
    tex_dir = os.path.join(out_dir, "tex")
    cache, mat_index = {}, {}
    from UnityPy.helpers.MeshHelper import MeshHandler

    container = nivel["Container"]
    ct = ep.transform(container)
    # Inversa de Container (rotación pura en el origen): el fondo cuelga de la raíz del escenario, no de Container
    cq = ep.q4(ct.m_LocalRotation)
    inv = {"name": "ContainerInv", "parent": -1, "t": [0, 0, 0],
           "r": ep.rh_quat((-cq[0], -cq[1], -cq[2], cq[3])), "s": [1, 1, 1], "active": True}
    nodes.append(inv)
    inv_idx = len(nodes) - 1
    luces, particulas = [], []
    nombres = {}

    def walk(go, parent):
        if not go.m_IsActive:
            return
        tr = ep.transform(go)
        idx = len(nodes)
        nodes.append({"name": go.m_Name, "parent": parent, "t": ep.rh_pos(ep.v3(tr.m_LocalPosition)),
                      "r": ep.rh_quat(ep.q4(tr.m_LocalRotation)), "s": list(ep.v3(tr.m_LocalScale)), "active": True})
        nombres[go.m_Name] = idx
        mr = ep.comp(go, "MeshRenderer")
        if mr is not None and go.m_Name != "black-FADER":
            prop = malla(go, mr, idx)
            if prop:
                props.append(prop)
        lo = ep.comp(go, "Light")
        if lo is not None:
            lt = lo.read_typetree()
            col = lt["m_Color"]
            luces.append({"name": go.m_Name, "node": idx, "type": {0: "spot", 1: "directional", 2: "point"}.get(lt["m_Type"], "point"),
                          "color": [col["r"], col["g"], col["b"]], "intensity": lt["m_Intensity"], "range": lt["m_Range"]})
        ps = ep.comp(go, "ParticleSystemRenderer")
        if ps is not None:
            mats = ps.read().m_Materials
            info = ep.material_props(mats[0], tex_dir, cache) if mats and mats[0].m_PathID else {}
            particulas.append({"name": go.m_Name, "node": idx, "shader": info.get("shaderPath"),
                               "tex": {k: v["path"] for k, v in info.get("tex", {}).items()},
                               "colors": info.get("colors", {})})
        for ch in ep.children(go):
            walk(ch, idx)

    def malla(go, mr_o, node_idx):
        if not mr_o.read_typetree().get("m_Enabled", 1):
            return None
        mf = ep.comp(go, "MeshFilter")
        if mf is None or mf.read().m_Mesh.m_PathID == 0:
            return None
        h = MeshHandler(mf.read().m_Mesh.deref().read())
        h.process()
        n = h.m_VertexCount
        if n == 0:
            return None
        pos = np.array(h.m_Vertices, dtype=np.float32).reshape(n, 3)
        nor = np.array(h.m_Normals, dtype=np.float32).reshape(n, 3) if h.m_Normals else None
        uv = np.array(h.m_UV0, dtype=np.float32).reshape(n, 2) if h.m_UV0 else None
        col = None
        if getattr(h, "m_Colors", None):
            col = np.array(h.m_Colors, dtype=np.float32).reshape(n, -1)[:, :4]
            if col.max() > 1.5:
                col = col / 255.0
        pos[:, 2] *= -1
        if nor is not None:
            nor[:, 2] *= -1
        subs = []
        mats = mr_o.read().m_Materials
        for si, t in enumerate(h.get_triangles()):
            if not mats:
                break
            mp = mats[min(si, len(mats) - 1)]
            if mp.m_PathID == 0:
                continue
            mo = mp.deref()
            mk = (mo.assets_file.name, mo.path_id)
            if mk not in mat_index:
                info = ep.material_props(mp, tex_dir, cache, max_lado=ep.TEX_SALA)
                mt = mo.read_typetree()
                info.update({"name": mt["m_Name"], "shader": info["shaderPath"], "diffuse": None, "normal": None,
                             "emissive": None, "specular": None, "color": info["colors"].get("_Color", [1, 1, 1, 1]),
                             "emissiveFactor": 0.0, "rimColor": [0, 0, 0, 1], "rimFactor": 0.0, "rimPower": 1.0,
                             "specularColor": [1, 1, 1, 1], "specularFactor": 0.0, "diffuseFactor": 1.0,
                             "subSurfaceColor": [0, 0, 0, 1], "subSurfaceFactor": 0.0, "transparent": False,
                             "floats": {(k if isinstance(k, str) else k["name"]): v
                                        for k, v in mt["m_SavedProperties"]["m_Floats"]}})
                mat_index[mk] = len(materiales)
                materiales.append(info)
            arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
            subs.append({"indices": b.add(arr.ravel(), "<u4"), "count": int(arr.size), "material": mat_index[mk]})
        if not subs:
            return None
        return {"name": go.m_Name, "node": node_idx, "vertexCount": n, "positions": b.add(pos, "<f4"),
                "normals": b.add(nor, "<f4") if nor is not None else None,
                "uv": b.add(uv, "<f4") if uv is not None else None, "uv3": None, "tangents": None,
                "colors": b.add(col, "<f4") if col is not None else None, "submeshes": subs}

    for ch in ep.children(container):
        if ch.m_Name in ("Holoproyector",):
            walk(ch, -1)
    walk(nivel["ResearchView_background"], inv_idx)

    # Clip del proyector (Holographic_Proj_Anim): pistas por nombre de nodo, muestreadas a 30 fps
    anim_go = nivel["Holographic_Proj_Anim"]
    clip_info = None
    an = ep.comp(anim_go, "Animator").read()
    ctrl = an.m_Controller.deref().read()
    if ctrl.m_AnimationClips:
        import zlib
        o = ctrl.m_AnimationClips[0].deref()
        tt = o.read_typetree()
        dur = tt["m_MuscleClip"]["m_StopTime"] - tt["m_MuscleClip"]["m_StartTime"]
        nf = max(2, int(round(dur * ep.FPS)) + 1)
        times = np.linspace(tt["m_MuscleClip"]["m_StartTime"], tt["m_MuscleClip"]["m_StopTime"], nf)
        vals, gbs = ep.bake_clip(tt, times)
        hijos = {zlib.crc32(c.m_Name.encode()): c.m_Name for c in ep.children(anim_go)}
        hijos[zlib.crc32(b"")] = anim_go.m_Name
        pistas = []
        for bnd, k, ncurv in ep.bindings_layout(gbs):
            tid = bnd.get("classID", bnd.get("typeID"))
            v = vals[k:k + ncurv].T
            nombre = hijos.get(bnd["path"])
            if tid == 4 and nombre in nombres and bnd["attribute"] in (1, 2, 3):
                attr = bnd["attribute"]
                if attr == 1:
                    data, kind = v * [1, 1, -1], "t"
                elif attr == 2:
                    data, kind = (v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9)) * [-1, -1, 1, 1], "r"
                else:
                    data, kind = v, "s"
                if np.ptp(data, axis=0).max() > 1e-6:
                    pistas.append({"node": nombres[nombre], "kind": kind, "data": np.round(data, 5).tolist()})
            else:
                pistas.append({"path": nombre, "classID": tid, "attribute": bnd["attribute"],
                               "data": np.round(v, 4).tolist()})
        clip_info = {"name": tt["m_Name"], "frames": nf, "duration": float(dur), "tracks": pistas}

    with open(os.path.join(out_dir, "personaje.bin"), "wb") as f:
        f.write(b.buf)
    with open(pj_path, "w") as f:
        json.dump(pj, f, indent=1)
    with open(os.path.join(out_dir, "proyector.json"), "w") as f:
        json.dump({"lights": luces, "particles": particulas, "clip": clip_info, "nodes": nombres}, f, indent=1)
    print(f"  proyector: {len(props)} mallas rígidas en total, {len(luces)} luces, {len(particulas)} partículas, "
          f"clip {clip_info and clip_info['name']}")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    force = "--force" in sys.argv
    env_main = UnityPy.load(os.path.join(ep.DATA_DIR, "mainData"))
    archivo = next(iter(env_main.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env_main.objects if o.type.name == "ResourceManager").read_typetree()
    prefabs = {}
    for ruta, ptr in rm["m_Container"]:
        if ruta.startswith("contentprefabs/mentats/") and externos[ptr["m_FileID"] - 1] == "resources.assets":
            prefabs[ruta.split("/")[-1].replace("_mentat", "")] = ptr["m_PathID"]
    env_res = UnityPy.load(os.path.join(ep.DATA_DIR, "resources.assets"),
                           rutas.RECURSOS_UNITY)
    # extraer_personajes.extraer lee el prefab de la audiencia: se le pasa el del Mentat con esa clave, su carpeta
    # de salida y los clips del Mentat (los idles y, como «estados de habla», todos los demás)
    ep.OUT_ROOT = OUT_ROOT
    ep.IDLES = IDLES
    nivel = cargar_nivel()
    for i, raza in enumerate(args or RAZAS):
        rutas.avance(i, len(args or RAZAS))
        if raza not in prefabs:
            print(f"{raza}: sin prefab de Mentat")
            continue
        ev = eventos_voz(env_res, prefabs[raza])
        ep.ESTADOS_HABLA.clear()
        ep.ESTADOS_HABLA.update(n for n in ev if n not in {v.lower() for v in IDLES.values()})
        container = {f"contentprefabs/audiences/race_{raza}_audience": prefabs[raza]}
        out_dir = os.path.join(OUT_ROOT, raza)
        if os.path.exists(os.path.join(out_dir, "proyector.json")) and not force:
            print(f"{raza}: ya existe (usa --force)")
            continue
        if not ep.extraer(env_res, container, raza, True):
            continue
        agregar_proyector(out_dir, nivel)
        with open(os.path.join(out_dir, "mentat.json"), "w") as f:
            json.dump({"race": raza, "clips": ev}, f, indent=1)


if __name__ == "__main__":
    main()
