#!/usr/bin/env python3
"""
Extrae el estudio 3D de la GNN (Galactic News Network) de Master of Orion (2016) a
~/Builds/MOO2016/extracted/gnn/ para que MooMac lo dibuje con SceneKit detrás de la interfaz.

De dónde sale cada cosa (Unity 5.2, todo en resources.assets):
- Prefab `contentprefabs/gnn/gnn` (ResourceManager de mainData), el que carga StageGNNView:
  - space_deco: fondo espacial (nebulosas, estrellas, planeta, cielo animado) y su luz;
  - Robots/RobH y Robots/RobM: los dos presentadores (GNNRobotController, Animator, SkinnedMeshRenderer);
  - Stage/GNN_Background: el estudio (escritorio, piso, estructura, vidrios) con sus luces;
  - GNNCams: Animator de la cámara (GNNCameraController) y Camera, cuyo GNNCameraSwitch copia en cada cuadro la
    pose de uno de los planos de `Cameras` (índice que fija el director con cameraNumber).
  - RenderSettingsApply: luz ambiente del nivel.
- Los AnimatorController de los robots y de la cámara: triggers → estados → clips (Mecanim genérico; las curvas se
  muestrean a 30 fps con las funciones de extraer_personajes.py). Los clips de los robots traen eventos
  (PlayVoice, PlayMusic, ActionEnded) y un hueso `cutAnimation` cuya Y > 0 marca dónde el director puede cortar.
- GameplayData/GNNEvent y GNNEventDLC (TextAsset YAML): por evento y tipo, los pasos que usa GNNDirectorController
  (trigger del robot activo y del inactivo, plano de cámara, presentador, sonidos).
- Voces (opcional, --voces): audio/gnn/anchor1|2/… y el narrador de apertura, en AAC como tools/extraer_audio.py,
  a ~/Builds/MOO2016/extracted/audio/gnn/… (mismo índice de rutas que el juego, en minúsculas).

Salida: gnn.json (nodos, mallas, materiales, luces, cámara, animadores, eventos), gnn.bin y tex/*.png.
Se pasa de la mano izquierda de Unity a la derecha de SceneKit invirtiendo Z, como los personajes.

Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_gnn.py [--force] [--voces]
  --force: vuelve a extraer aunque gnn.json ya exista (hace falta tras cambiar este script o
  extraer_personajes.material_props, que agrega shaderPath, floats, colors y tex con su wrap a cada material).
"""
import json
import math
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from extraer_personajes import (DATA_DIR, FPS, Bin, bake_clip, bindings_layout, children, comp, comps,  # noqa: E402
                                export_texture, material_info, material_props, q4, qmul, qrot, rh_mat, rh_pos, rh_quat,
                                transform, v3)

OUT = os.path.join(rutas.EXTRACTED, "gnn")
AUDIO_OUT = os.path.join(rutas.EXTRACTED, "audio")
PREFAB = "contentprefabs/gnn/gnn"
# Nodos que no forman parte de la escena visible: el fundido a negro y el logo del video de apertura (lo hace la UI)
EXCLUIR = {"black-FADER", "GNNLogo", "Globals"}
CRC_FOV = zlib.crc32(b"field of view")
MAX_CLIP = 60.0   # segundos


# ---------- YAML mínimo (bloques de mapas y listas, como los de GameplayData) ----------

def parse_yaml(texto):
    lineas = []
    for raw in texto.splitlines():
        s = raw.split(" #")[0].rstrip() if not raw.lstrip().startswith("#") else ""
        if not s.strip() or s.strip() == "---":
            continue
        lineas.append((len(s) - len(s.lstrip(" ")), s.strip()))
    pos = 0

    def escalar(v):
        v = v.strip()
        if v.startswith("&"):
            return None
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
            return v[1:-1]
        return v

    def bloque(ind):
        nonlocal pos
        if pos >= len(lineas):
            return None
        if lineas[pos][1].startswith("- "):
            lista = []
            while pos < len(lineas) and lineas[pos][0] == ind and lineas[pos][1].startswith("- "):
                resto = lineas[pos][1][2:]
                sub_ind = ind + 2 + (len(resto) - len(resto.lstrip()))
                if ":" in resto and not resto.startswith(("\"", "'")):
                    # Elemento mapa: la primera clave va en la línea del guion
                    lineas[pos] = (sub_ind, resto.strip())
                    lista.append(mapa(sub_ind))
                else:
                    lista.append(escalar(resto))
                    pos += 1
            return lista
        return mapa(ind)

    def mapa(ind):
        nonlocal pos
        d = {}
        while pos < len(lineas) and lineas[pos][0] == ind and not lineas[pos][1].startswith("- "):
            clave, _, valor = lineas[pos][1].partition(":")
            pos += 1
            valor = valor.strip()
            if valor and not valor.startswith("&"):
                d[clave.strip()] = escalar(valor)
            elif pos < len(lineas) and (lineas[pos][0] > ind or (lineas[pos][0] == ind and lineas[pos][1].startswith("- "))):
                d[clave.strip()] = bloque(lineas[pos][0])
            else:
                d[clave.strip()] = None
        return d

    return bloque(lineas[0][0]) if lineas else None


def eventos_gnn(textos):
    """{'groups': {grupo: [triggers]}, 'events': {clave: {headLine, types: {tipo: {intro, steps}}}}}."""
    grupos, eventos = {}, {}
    for t in textos:
        doc = parse_yaml(t)
        for col in doc or []:
            for it in (col.get("collection") or {}).get("items") or []:
                if it.get("key") == "gnn_trigger_group":
                    for g in it.get("groups") or []:
                        grupos[g["group"]] = [x.strip() for x in (g.get("triggers") or "").split(",") if x.strip()]
                    continue
                tipos = {}
                for ty in it.get("types") or []:
                    pasos = []
                    for st in ty.get("steps") or []:
                        pasos.append({
                            "active": st.get("activeAnchorTrigger") or "",
                            "inactive": st.get("inactiveAnchorTrigger") or "",
                            "camera": st.get("cameraTrigger") or "",
                            "cameraNumber": int(st.get("cameraNumber") or -1),
                            "anchor": st.get("anchor") or "Any",
                            "sounds": [s.get("sound") if isinstance(s, dict) else s for s in (st.get("sounds") or [])],
                            "delay": float(st.get("delay") or 0),
                            "imageLabel": st.get("imageLabel") or "",
                            "textKey": st.get("textKey") or "",
                            "rankingType": st.get("rankingType") or "",
                            "music": st.get("backGroundMusicPath") or "",
                        })
                    intro = ty.get("introduction") or {}
                    tipos[ty.get("type")] = {"steps": pasos,
                                             "intro": {"camera": intro.get("cameraTrigger") or "",
                                                       "male": intro.get("maleRobotTrigger") or "",
                                                       "female": intro.get("femaleRobotTrigger") or "",
                                                       "cameraNumber": int(intro.get("cameraNumber") or 5)}}
                if it.get("key"):
                    eventos[it["key"].lower()] = {"headLine": it.get("headLine") or "", "types": tipos}
    return {"groups": grupos, "events": eventos}


# ---------- MonoBehaviour sin typetree: se leen con el orden de campos del decompilado ----------

class Raw:
    """Lector de los bytes de un MonoBehaviour de Unity 5.2 (little-endian, alineado a 4)."""

    def __init__(self, obj):
        self.d = obj.get_raw_data()
        self.p = 0
        # Cabecera de MonoBehaviour: m_GameObject (PPtr 12), m_Enabled (1 + 3), m_Script (PPtr 12), m_Name (string)
        self.pptr(); self.i32(); self.pptr(); self.string()

    def i32(self):
        v = struct.unpack_from("<i", self.d, self.p)[0]; self.p += 4; return v

    def f32(self):
        v = struct.unpack_from("<f", self.d, self.p)[0]; self.p += 4; return v

    def boolean(self):
        v = self.d[self.p] != 0; self.p += 4; return v

    def pptr(self):
        fid, pid = struct.unpack_from("<iq", self.d, self.p); self.p += 12; return fid, pid

    def color(self):
        v = struct.unpack_from("<4f", self.d, self.p); self.p += 16; return list(v)

    def string(self):
        n = self.i32(); s = self.d[self.p:self.p + n].decode("utf-8", "replace"); self.p += (n + 3) & ~3; return s


def mono(go, script):
    """MonoBehaviour del GameObject cuyo MonoScript se llama `script` (la PPtr m_Script va en los bytes 16–27)."""
    for c in comps(go):
        if c.type.name != "MonoBehaviour":
            continue
        fid, pid = struct.unpack_from("<iq", c.get_raw_data(), 16)
        af = c.assets_file
        try:
            dest = af if fid == 0 else af.environment.find_file(os.path.basename(af.externals[fid - 1].path))
            if dest.objects[pid].read().m_Name == script:
                return c
        except Exception:
            pass
    return None


# ---------- extracción ----------

def main():
    force = "--force" in sys.argv
    if os.path.exists(os.path.join(OUT, "gnn.json")) and not force:
        print("gnn: ya existe (usa --force)")
    else:
        extraer()
    if "--voces" in sys.argv:
        extraer_voces(force)


def extraer():
    env_main = UnityPy.load(os.path.join(DATA_DIR, "mainData"))
    archivo = next(iter(env_main.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env_main.objects if o.type.name == "ResourceManager").read_typetree()
    cont = {r: (externos[p["m_FileID"] - 1], p["m_PathID"]) for r, p in rm["m_Container"]
            if r in (PREFAB, "gameplaydata/gnnevent", "gameplaydata/gnneventdlc")}
    # Las estrellas y los planos usan mallas integradas de Unity (Quad…): se carga también su archivo de recursos
    env = UnityPy.load(os.path.join(DATA_DIR, "resources.assets"),
                       rutas.RECURSOS_UNITY,
                       os.path.join(DATA_DIR, "Resources", "unity_builtin_extra"))
    env.path = DATA_DIR   # los sharedassets que referencian los materiales se buscan aquí
    af = next(f for k, f in env.files.items() if k.endswith("resources.assets"))
    root = af.objects[cont[PREFAB][1]].read()

    nodes, by_tr = [], {}
    gos = []   # (go, índice)

    def tr_key(o):
        return (o.assets_file.name, o.path_id)

    def walk(go, parent, activo):
        if go.m_Name in EXCLUIR:
            return
        t = transform(go)
        idx = len(nodes)
        act = activo and bool(go.m_IsActive)
        nodes.append({"name": go.m_Name, "parent": parent,
                      "t": rh_pos(v3(t.m_LocalPosition)), "r": rh_quat(q4(t.m_LocalRotation)),
                      "s": list(v3(t.m_LocalScale)), "active": act, "layer": go.m_Layer})
        by_tr[tr_key(comp(go, "Transform") or comp(go, "RectTransform"))] = idx
        gos.append((go, idx))
        for ch in children(go):
            walk(ch, idx, act)

    walk(root, -1, True)

    def ruta_rel(idx, base):
        partes = []
        while idx != base and idx >= 0:
            partes.append(nodes[idx]["name"])
            idx = nodes[idx]["parent"]
        return "/".join(reversed(partes)) if idx == base else None

    b = Bin()
    tex_dir = os.path.join(OUT, "tex")
    cache, materiales, mat_index, mallas = {}, [], {}, []
    from UnityPy.helpers.MeshHelper import MeshHandler

    def material(mp):
        mo = mp.deref()
        mk = (mo.assets_file.name, mo.path_id)
        if mk not in mat_index:
            info = material_info(mp, tex_dir, cache)
            mt = mo.read_typetree()
            sp = mt["m_SavedProperties"]
            colors = {(k if isinstance(k, str) else k["name"]): [v["r"], v["g"], v["b"], v["a"]] for k, v in sp["m_Colors"]}
            floats = {(k if isinstance(k, str) else k["name"]): v for k, v in sp["m_Floats"]}
            envs = {(k if isinstance(k, str) else k["name"]): v for k, v in sp["m_TexEnvs"]}
            st = envs.get("_MainTex")
            info["tint"] = colors.get("_TintColor")
            info["mainScale"] = [st["m_Scale"]["x"], st["m_Scale"]["y"]] if st else [1, 1]
            info["mainOffset"] = [st["m_Offset"]["x"], st["m_Offset"]["y"]] if st else [0, 0]
            info["floats"] = {k: v for k, v in floats.items() if isinstance(v, (int, float))}
            info.update(material_props(mp, tex_dir, cache))   # shaderPath, colors, tex (UnityShading.swift)
            # Los shaders de partículas y de capa usan el alfa de la textura (material_info la deja opaca)
            if any(x in info["shader"] for x in ("Particle", "Layer")):
                texenvs = {(k if isinstance(k, str) else k.name): v.m_Texture
                           for k, v in mo.read().m_SavedProperties.m_TexEnvs}
                info["diffuse"] = export_texture(texenvs.get("_MainTex"), tex_dir, cache, alpha=True)
            mat_index[mk] = len(materiales)
            materiales.append(info)
        return mat_index[mk]

    def geometria(mesh_o):
        mesh = mesh_o.read()
        h = MeshHandler(mesh)
        h.process()
        n = h.m_VertexCount
        pos = np.array(h.m_Vertices, dtype=np.float32).reshape(n, 3)
        nor = np.array(h.m_Normals, dtype=np.float32).reshape(n, 3) if h.m_Normals else None
        uv = np.array(h.m_UV0, dtype=np.float32).reshape(n, 2) if h.m_UV0 else None
        tan = np.array(h.m_Tangents, dtype=np.float32).reshape(n, 4) if h.m_Tangents else None
        col = None
        if getattr(h, "m_Colors", None):
            col = np.array(h.m_Colors, dtype=np.float32).reshape(n, -1)[:, :4]
            if col.max() > 1.5:
                col = col / 255.0
        pos[:, 2] *= -1
        if nor is not None:
            nor[:, 2] *= -1
        if tan is not None:
            tan[:, 2] *= -1
            tan[:, 3] *= -1
        return mesh, h, n, pos, nor, uv, tan, col

    def submallas(h, mats):
        subs = []
        for si, t in enumerate(h.get_triangles()):
            if not mats:
                break
            arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
            subs.append({"indices": b.add(arr.ravel(), "<u4"), "count": int(arr.size),
                         "material": material(mats[min(si, len(mats) - 1)])})
        return subs

    for go, idx in gos:
        if not nodes[idx]["active"]:
            continue
        smr_o = comp(go, "SkinnedMeshRenderer")
        mr_o = comp(go, "MeshRenderer")
        if smr_o is not None:
            smr = smr_o.read()
            if not smr_o.read_typetree().get("m_Enabled", 1):
                continue
            mesh, h, n, pos, nor, uv, tan, col = geometria(smr.m_Mesh.deref())
            bones = [by_tr.get(tr_key(bp.deref()), idx) for bp in smr.m_Bones]
            bw = np.array(h.m_BoneWeights, dtype=np.float32).reshape(n, 4)
            bi = np.array(h.m_BoneIndices, dtype=np.uint16).reshape(n, 4)
            bind = [rh_mat(m) for m in smr.m_Mesh.deref().read_typetree()["m_BindPose"]]
            mallas.append({"name": mesh.m_Name, "node": idx, "vertexCount": n,
                           "positions": b.add(pos, "<f4"),
                           "normals": b.add(nor, "<f4") if nor is not None else None,
                           "uv": b.add(uv, "<f4") if uv is not None else None,
                           "tangents": b.add(tan, "<f4") if tan is not None else None,
                           "colors": None,
                           "boneWeights": b.add(bw, "<f4"), "boneIndices": b.add(bi, "<u2"),
                           "bones": bones, "bindPoses": b.add(bind, "<f4"),
                           "submeshes": submallas(h, smr.m_Materials)})
        elif mr_o is not None:
            mf = comp(go, "MeshFilter")
            if mf is None or not mr_o.read_typetree().get("m_Enabled", 1):
                continue
            mp = mf.read().m_Mesh
            if mp.m_PathID == 0:
                continue
            mesh, h, n, pos, nor, uv, tan, col = geometria(mp.deref())
            mallas.append({"name": mesh.m_Name, "node": idx, "vertexCount": n,
                           "positions": b.add(pos, "<f4"),
                           "normals": b.add(nor, "<f4") if nor is not None else None,
                           "uv": b.add(uv, "<f4") if uv is not None else None,
                           "tangents": b.add(tan, "<f4") if tan is not None else None,
                           "colors": b.add(col, "<f4") if col is not None else None,
                           "boneWeights": None, "boneIndices": None, "bones": [], "bindPoses": None,
                           "submeshes": submallas(h, mr_o.read().m_Materials)})

    # Luces activas, en coordenadas del mundo del prefab (todas: el estudio y los robots comparten nivel)
    luces = []

    def walk_lights(go, wpos, wrot, wscale):
        if go.m_Name in EXCLUIR or not go.m_IsActive:
            return
        t = transform(go)
        lp, lr, ls = v3(t.m_LocalPosition), q4(t.m_LocalRotation), v3(t.m_LocalScale)
        p = qrot(wrot, (lp[0] * wscale[0], lp[1] * wscale[1], lp[2] * wscale[2]))
        npos = (wpos[0] + p[0], wpos[1] + p[1], wpos[2] + p[2])
        nrot = qmul(wrot, lr)
        nscale = (wscale[0] * ls[0], wscale[1] * ls[1], wscale[2] * ls[2])
        lo = comp(go, "Light")
        if lo is not None:
            lt = lo.read_typetree()
            if lt.get("m_Enabled", 1):
                col = lt["m_Color"]
                luces.append({"name": go.m_Name, "type": {0: "spot", 1: "directional", 2: "point"}.get(lt["m_Type"], "point"),
                              "color": [col["r"], col["g"], col["b"]], "intensity": lt["m_Intensity"],
                              "range": lt["m_Range"], "spotAngle": lt["m_SpotAngle"],
                              "cullingMask": lt["m_CullingMask"]["m_Bits"],
                              "t": rh_pos(npos), "r": rh_quat(nrot)})
        for ch in children(go):
            walk_lights(ch, npos, nrot, nscale)

    walk_lights(root, (0, 0, 0), (0, 0, 0, 1), (1, 1, 1))

    def buscar(nombre):
        return next(((go, i) for go, i in gos if go.m_Name == nombre), (None, None))

    # Ambiente del nivel (RenderSettingsApply: ambientMode, fog, fogColor, fogMode, fogDensity, start, end, ambientLight…)
    ambiente = None
    rs_go, _ = buscar("RenderSettingsApply")
    if rs_go is not None and mono(rs_go, "RenderSettingsApply") is not None:
        r = Raw(mono(rs_go, "RenderSettingsApply"))
        modo = r.i32(); fog = r.boolean(); fog_col = r.color(); r.i32(); dens = r.f32(); r.f32(); r.f32()
        amb = r.color(); sky = r.color(); eq = r.color(); ground = r.color()
        ambiente = {"mode": modo, "fog": fog, "fogColor": fog_col, "fogDensity": dens,
                    "ambient": amb, "sky": sky, "equator": eq, "ground": ground}

    # Cámara: Camera (fov, planos) y GNNCameraSwitch.Cameras (los planos que elige el director)
    cam_go, cam_idx = buscar("Camera")
    ct = comp(cam_go, "Camera").read_typetree()
    sw = Raw(mono(cam_go, "GNNCameraSwitch"))
    sw.pptr(); switch_ini = sw.i32(); sw.f32()
    planos = []
    for _ in range(sw.i32()):
        _, pid = sw.pptr()
        planos.append(by_tr.get((cam_go.assets_file.name, pid)))
    camara = {"node": cam_idx, "fov": ct["field of view"], "near": ct["near clip plane"], "far": ct["far clip plane"],
              "shots": planos, "initialShot": switch_ini,
              "shotNames": [nodes[p]["name"] if p is not None else None for p in planos]}

    # Animadores: robots, cámara y cielo
    animadores = {}
    for nombre in ("RobH", "RobM", "GNNCams", "GNN_Background_Sky", "GNN_Background_Sky_Nebula"):
        go, idx = buscar(nombre)
        if go is None or comp(go, "Animator") is None or comp(go, "Animator").read().m_Controller.m_PathID == 0:
            continue   # el cielo trae Animator sin controller: queda quieto, como en el juego
        animadores[nombre] = animador(go, idx, nodes, gos, ruta_rel, b, mallas, cam_idx)

    # Mandíbula de cada robot (GNNRobotController: debugTestScene, jawBone, closeJawRotZ, fullOpenJawRotZ, speechSettings).
    # El juego la gira en LateUpdate con la amplitud de la voz: Euler(0, close + amp·(open − close), zInicial).
    for nombre in ("RobH", "RobM"):
        go, _ = buscar(nombre)
        mb = mono(go, "GNNRobotController") if go is not None else None
        if mb is None or nombre not in animadores:
            continue
        r = Raw(mb)
        r.boolean(); _, jaw_pid = r.pptr(); cerrada = r.f32(); abierta = r.f32()
        ajustes = {"smoothTimes": r.i32(), "smoothNeighbours": r.i32(), "jawSpeed": r.f32(),
                   "minTolerance": r.f32(), "promedyNeighbours": r.i32(), "ampFactor": r.f32()}
        jaw = by_tr.get((go.assets_file.name, jaw_pid))
        if jaw is not None:
            x, y, z, w = (-nodes[jaw]["r"][0], -nodes[jaw]["r"][1], nodes[jaw]["r"][2], nodes[jaw]["r"][3])  # de vuelta a Unity
            # eulerAngles de Unity (orden ZXY): z = atan2(R10, R11)
            r10 = 2 * (x * y + w * z); r11 = 1 - 2 * (x * x + z * z)
            animadores[nombre]["jaw"] = {"node": jaw, "close": cerrada, "open": abierta,
                                         "zInit": math.degrees(math.atan2(r10, r11)), "speech": ajustes}

    textos = []
    for clave in ("gameplaydata/gnnevent", "gameplaydata/gnneventdlc"):
        if clave in cont:
            ta = af.objects[cont[clave][1]].read()
            s = ta.m_Script
            textos.append(s if isinstance(s, str) else bytes(s).decode("utf-8", "replace"))

    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, "gnn.bin.tmp"), "wb") as f:
        f.write(b.buf)
    manifest = {"source": f"resources.assets#{cont[PREFAB][1]} ({PREFAB})", "nodes": nodes, "meshes": mallas,
                "materials": materiales, "lights": luces, "ambient": ambiente, "camera": camara,
                "animators": animadores, "robots": {"male": "RobH", "female": "RobM"},
                "gnn": eventos_gnn(textos)}
    with open(os.path.join(OUT, "gnn.json.tmp"), "w") as f:
        json.dump(manifest, f, indent=1)
    os.replace(os.path.join(OUT, "gnn.bin.tmp"), os.path.join(OUT, "gnn.bin"))
    os.replace(os.path.join(OUT, "gnn.json.tmp"), os.path.join(OUT, "gnn.json"))
    tam = sum(os.path.getsize(os.path.join(dp, fn)) for dp, _, fns in os.walk(OUT) for fn in fns)
    nclips = sum(len(a["clips"]) for a in animadores.values())
    print(f"gnn: {len(nodes)} nodos, {len(mallas)} mallas, {len(materiales)} materiales, {len(luces)} luces, "
          f"{len(animadores)} animadores, {nclips} clips, {len(manifest['gnn']['events'])} eventos, {tam / 1e6:.1f} MB")


def animador(go, idx, nodes, gos, ruta_rel, b, mallas, cam_idx):
    """AnimatorController (triggers → estados → clips) y sus clips muestreados, con pistas sobre los nodos globales."""
    ctrl_o = comp(go, "Animator").read().m_Controller.deref()
    tt = ctrl_o.read_typetree()
    tos = {int(k): v for k, v in tt["m_TOS"]}
    sm = tt["m_Controller"]["m_StateMachineArray"][0]["data"]
    clip_ptrs = tt["m_AnimationClips"]
    estados = []
    for s in sm["m_StateConstantArray"]:
        s = s["data"]
        clip = None
        if s["m_BlendTreeConstantArray"]:
            ids = [n["data"]["m_ClipID"] for n in s["m_BlendTreeConstantArray"][0]["data"]["m_NodeArray"]]
            if ids and 0 <= ids[0] < len(clip_ptrs):
                clip = ids[0]
        salida = None
        for t in s["m_TransitionConstantArray"]:
            t = t["data"]
            if not t["m_ConditionConstantArray"] and t["m_HasExitTime"]:
                salida = {"to": t["m_DestinationState"], "exitTime": t["m_ExitTime"], "duration": t["m_TransitionDuration"]}
        estados.append({"name": tos.get(s["m_NameID"], "?"), "clip": clip, "loop": bool(s["m_Loop"]),
                        "speed": s["m_Speed"], "exit": salida})
    triggers = {}
    for t in sm["m_AnyStateTransitionConstantArray"]:
        t = t["data"]
        for c in t["m_ConditionConstantArray"]:
            nombre = tos.get(c["data"]["m_EventID"])
            if nombre:
                triggers[nombre] = {"state": t["m_DestinationState"], "duration": t["m_TransitionDuration"]}

    # Ruta relativa al Animator (CRC32) → nodo, para ligar las curvas
    by_hash = {}
    for _, i in gos:
        rel = ruta_rel(i, idx)
        if rel is not None:
            by_hash[zlib.crc32(rel.encode())] = i
    clips = []
    for p in clip_ptrs:
        obj = ctrl_o.assets_file.objects.get(p["m_PathID"]) if p["m_FileID"] == 0 else None
        if obj is None:
            clips.append(None)
            continue
        ctt = obj.read_typetree()
        nombre = ctt["m_Name"]
        mc = ctt["m_MuscleClip"]
        dur = mc["m_StopTime"] - mc["m_StartTime"]
        if dur > MAX_CLIP:
            # roboH_singing (193 s, un solo evento especial): pesaría más que todo el resto junto
            print(f"  {go.m_Name} {nombre}: {dur:.0f} s, se omite")
            clips.append(None)
            continue
        nf = max(2, int(round(dur * FPS)) + 1)
        times = np.linspace(mc["m_StartTime"], mc["m_StopTime"], nf)
        vals, gbs = bake_clip(ctt, times)
        pistas, sin_destino, cortes = [], 0, []
        for bnd, k0, ncurv in bindings_layout(gbs):
            tid = bnd.get("classID", bnd.get("typeID"))
            v = vals[k0:k0 + ncurv].T
            node = by_hash.get(bnd["path"])
            if tid == 4 and node is not None:
                attr = bnd["attribute"]
                if attr == 1:
                    data, kind = v * [1, 1, -1], "t"
                    if nodes[node]["name"] == "cutAnimation":
                        # El director corta el paso cuando la Y local de cutAnimation es > 0: ventanas [inicio, fin]
                        y = v[:, 1] > 0
                        t0 = None
                        for i in range(len(y) + 1):
                            on = i < len(y) and y[i]
                            if on and t0 is None:
                                t0 = float(times[i] - times[0])
                            elif not on and t0 is not None:
                                cortes.append([t0, float(times[i - 1] - times[0])])
                                t0 = None
                elif attr == 2:
                    q = v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9)
                    data, kind = q * [-1, -1, 1, 1], "r"
                elif attr == 3:
                    data, kind = v, "s"
                else:
                    sin_destino += 1
                    continue
            elif tid == 20 and node is not None and bnd["attribute"] == CRC_FOV:
                data, kind = v[:, :1], "fov"
            else:
                sin_destino += 1
                continue
            if np.ptp(data, axis=0).max() < 1e-6:
                pistas.append({"node": node, "kind": kind, "const": [float(x) for x in data[0]]})
            else:
                pistas.append({"node": node, "kind": kind, "off": b.add(data, "<f4")})
        eventos = [{"time": float(e["time"] - mc["m_StartTime"]), "fn": e["functionName"], "param": e.get("data", "")}
                   for e in ctt.get("m_Events", [])]
        clips.append({"name": nombre, "frames": nf, "fps": FPS, "duration": float(dur), "tracks": pistas,
                      "events": eventos, "cuts": cortes, "unbound": sin_destino})
        print(f"  {go.m_Name} {nombre}: {nf} cuadros, {len(pistas)} pistas, {sin_destino} sin destino, "
              f"eventos {[e['fn'] for e in eventos]}, cortes {[f"{a:.2f}-{z:.2f}" for a, z in cortes]}")
    defecto = sm["m_DefaultState"]
    return {"node": idx, "defaultState": defecto, "states": estados, "triggers": triggers, "clips": clips}


# ---------- voces (opcional) ----------

def extraer_voces(force):
    from extraer_audio import contenedor_audio, extraer_clips
    clips = extraer_clips(contenedor_audio("audio/gnn/", "audio/narrator/other dialogs/01 gnn/"), force, "voces")
    envolventes([{"clip": ruta, "duration": datos["duration"]} for ruta, datos in clips.items()])
    print(f"[voces] listo: {len(clips)} clips en {AUDIO_OUT}/gnn")


def envolventes(indice):
    """voces.json (clip → duración y rango en voces.bin) y voces.bin: la amplitud de cada voz a 30 fps (uint16 / 65535),
    calculada como GNNRobotController.GetAverage (media de |muestra| en promedyNeighbours vecinos, cero bajo minTolerance)
    sin el ampFactor, que es distinto en cada robot y lo aplica la app. Así la mandíbula se mueve igual con el audio
    silenciado (⌘⇧M o MOO_MUTE=1)."""
    import subprocess
    import tempfile
    import wave
    manifest = json.load(open(os.path.join(OUT, "gnn.json")))
    sp = next((a["jaw"]["speech"] for a in manifest["animators"].values() if "jaw" in a),
              {"promedyNeighbours": 2056, "minTolerance": 0.1, "ampFactor": 3.0})
    vecinos, tol = sp["promedyNeighbours"], sp["minTolerance"]
    datos, salida = bytearray(), {}
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "v.wav")
        for k, c in enumerate(indice):
            subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16",
                            os.path.join(AUDIO_OUT, c["clip"] + ".m4a"), wav], check=True, capture_output=True)
            with wave.open(wav) as w:
                ch, sr = w.getnchannels(), w.getframerate()
                x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0
            a = np.where(np.abs(x) < tol, 0.0, np.abs(x))
            acum = np.concatenate([[0.0], np.cumsum(a)])
            n = int(len(x) / ch / sr * FPS) + 1
            env = np.zeros(n, dtype=np.float32)
            for i in range(n):
                centro = int(i / FPS * sr) * ch
                lo, hi = max(0, centro - vecinos // 2), min(len(a), centro + vecinos // 2)
                env[i] = (acum[hi] - acum[lo]) / (hi - lo + 1) if hi > lo else 0
            salida[c["clip"]] = {"duration": c["duration"], "env": len(datos), "frames": n}
            datos += (np.clip(env, 0, 1) * 65535 + 0.5).astype("<u2").tobytes()
            if (k + 1) % 200 == 0:
                print(f"[voces] envolventes {k + 1}/{len(indice)}")
    with open(os.path.join(OUT, "voces.bin"), "wb") as f:
        f.write(datos)
    with open(os.path.join(OUT, "voces.json"), "w") as f:
        json.dump({"fps": FPS, "clips": salida}, f, indent=0, ensure_ascii=False)
    print(f"[voces] envolventes: {len(salida)} clips, {len(datos) / 1e3:.0f} KB")


if __name__ == "__main__":
    main()
