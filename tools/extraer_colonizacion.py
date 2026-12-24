#!/usr/bin/env python3
"""
Extrae las cinemáticas de colonización de Master of Orion (2016) a ~/Builds/MOO2016/extracted/colonizacion/
para que MooMac las dibuje con SceneKit (Screens/ColonizationView.swift).

De dónde sale cada cosa (Unity 5.2, todo en resources.assets):
- Prefab `contentprefabs/cinematics/colonizationcinematic_<bioma>` (PlanetBiomeType.cinematic; StageColonizationView.LoadResources):
  pintura mate en capas (back_*, fore_*, background_*, landing_*: Quads o mallas con shaders sin luz), nubes de polvo,
  el planeta o la luna de fondo (MoonContainer, ColonizationControl.moonGameobject: solo si el planeta tiene luna),
  la cámara (Main Camera) y una Animation legacy («Take 001», 20 s a 30 fps) que mueve cámara, capas y el
  contenedor de la nave (ColonizationControl.shipContainer, «ShipOffset»).
  Sin partículas, destellos de lente, el océano procedural (Ocean) ni los efectos de cámara (bloom, viñeta, grano).
- Prefab `contentprefabs/cinematics/ships/<raza>_colonyship`: la nave colonia de la raza del jugador, que el juego
  cuelga de shipContainer con posición, rotación y escala identidad. Sin los cubos de colisión ni los Quads de destello.

Salida:
- <cine>/escena.json + escena.bin + tex/*.png: nodos (jerarquía con TRS local), mallas (offsets en escena.bin),
  materiales (extraer_personajes.material_props: shaderPath, colors, tex, queue), cámara, luces, pistas de la animación
  muestreadas a 30 fps (t: xyz, r: xyzw, s: xyz por cuadro), nodo de la nave y nodo de la luna.
- naves/<raza>/nave.json + nave.bin + tex/*.png: nodos y mallas de la nave (materiales con difusa, normal, emisiva).
- Con --voces (y nada más): audio/cutscenes/<raza>.m4a, lo que dice el narrador al colonizar Orion (AudioClip
  `audio/narrator/<raza>/08 cutscenes - orion`; clave CINEMATIC_ORION de SoundsRace.csv). Los tiempos los da el motor (CinematicSubtitles).
Se pasa de la mano izquierda de Unity a la derecha de SceneKit invirtiendo Z, como los personajes.

Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_colonizacion.py [--force] [--voces]
"""
import json
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from extraer_personajes import (DATA_DIR, Bin, children, comp, material_info, material_props, q4, rh_pos,  # noqa: E402
                                rh_quat, transform, v3)
from extraer_gnn import Raw, mono  # noqa: E402
import extraer_personajes  # noqa: E402

# Las naves Alkari y Sakkra usan una ProceduralTexture (Substance) sin imagen: se omite esa textura
_export_texture = extraer_personajes.export_texture


def _export_texture_segura(*a, **k):
    try:
        return _export_texture(*a, **k)
    except AttributeError:
        return None


extraer_personajes.export_texture = _export_texture_segura

# MOO_COLONIZACION_OUT: otra carpeta de salida (para comparar sin tocar la vigente)
OUT = os.environ.get("MOO_COLONIZACION_OUT") or os.path.join(rutas.EXTRACTED, "colonizacion")
FPS = 30.0
# Nodos que no se dibujan: barras de pantalla ultra ancha, colisiones y destellos de la nave
EXCLUIR = {"UltraWideCanvas", "colision"}
# Mallas de referencia que el juego no muestra (ship_ref: el bloque gris que marca dónde va la nave)
SIN_MALLA = {"ship_ref"}
SHADERS_INVISIBLES = {"Transparent Shadow"}


def malla(go, mr_o, b, tex_dir, cache, mat_index, materiales, max_lado=None):
    """Geometría de un MeshRenderer en el espacio de su nodo, con submallas y materiales."""
    from UnityPy.helpers.MeshHelper import MeshHandler
    if not mr_o.read_typetree().get("m_Enabled", 1):
        return None
    mf = comp(go, "MeshFilter")
    if mf is None or mf.read().m_Mesh.m_PathID == 0:
        return None
    mesh = mf.read().m_Mesh.deref().read()
    h = MeshHandler(mesh)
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
            info = material_props(mp, tex_dir, cache, max_lado=max_lado)
            if info["shaderPath"] in SHADERS_INVISIBLES:
                mat_index[mk] = None
                continue
            try:   # difusa, normal y emisiva como los personajes (la nave usa los shaders de naves del juego)
                base = material_info(mp, tex_dir, cache)
                info.update({k: base[k] for k in ("diffuse", "normal", "emissive", "specular", "emissiveColor",
                                                  "emissiveFactor")})
            except Exception:
                pass
            info["name"] = mo.read().m_Name
            mat_index[mk] = len(materiales)
            materiales.append(info)
        if mat_index[mk] is None:
            continue
        arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
        subs.append({"indices": b.add(arr.ravel(), "<u4"), "count": int(arr.size), "material": mat_index[mk]})
    if not subs:
        return None
    return {"name": go.m_Name, "vertexCount": n,
            "positions": b.add(pos, "<f4"),
            "normals": b.add(nor, "<f4") if nor is not None else None,
            "uv": b.add(uv, "<f4") if uv is not None else None,
            "colors": b.add(col, "<f4") if col is not None else None,
            "submeshes": subs}


def recorrer(root, b, tex_dir, max_lado=None):
    """Nodos activos y sus mallas, cámaras y luces. Devuelve (nodos, mallas, materiales, extras)."""
    nodos, mallas, materiales, cache, mat_index = [], [], [], {}, {}
    por_go, camaras, luces, anims, derivas = {}, [], [], [], []

    def walk(go, parent, ruta):
        if not go.m_IsActive or go.m_Name in EXCLUIR:
            return
        tr = transform(go)
        idx = len(nodos)
        nodos.append({"name": go.m_Name, "parent": parent,
                      "t": rh_pos(v3(tr.m_LocalPosition)), "r": rh_quat(q4(tr.m_LocalRotation)),
                      "s": list(v3(tr.m_LocalScale))})
        por_go[go.object_reader.path_id] = (idx, ruta)
        mr = comp(go, "MeshRenderer")
        if mr is not None and go.m_Name not in SIN_MALLA:
            m = malla(go, mr, b, tex_dir, cache, mat_index, materiales, max_lado)
            if m is not None:
                m["node"] = idx
                mallas.append(m)
        c = comp(go, "Camera")
        if c is not None:
            ct = c.read_typetree()
            bg = ct["m_BackGroundColor"]
            camaras.append({"node": idx, "fov": ct["field of view"], "near": ct["near clip plane"],
                            "far": ct["far clip plane"], "background": [bg["r"], bg["g"], bg["b"]]})
            # FOVToCamera (desert, tundra): fieldOfView = FOVObject.localPosition.z · FOVFactor en cada cuadro
            f = mono(go, "FOVToCamera")
            if f is not None:
                r = Raw(f)
                _, tr_pid = r.pptr()
                camaras[-1]["fovFactor"] = r.f32()
                camaras[-1]["fovObjectGo"] = go.assets_file.objects[tr_pid].read().m_GameObject.path_id
        lo = comp(go, "Light")
        if lo is not None:
            lt = lo.read_typetree()
            if lt.get("m_Enabled", 1):
                cc = lt["m_Color"]
                luces.append({"node": idx, "type": lt["m_Type"], "color": [cc["r"], cc["g"], cc["b"]],
                              "intensity": lt["m_Intensity"], "range": lt.get("m_Range", 10)})
        a = comp(go, "Animation")
        if a is not None:
            anims.append((go, idx, ruta))
        # AutoTranslate (nubes de arid y gaia): transform.position += velocity · Time.deltaTime, en coordenadas de mundo
        at = mono(go, "AutoTranslate")
        if at is not None:
            r = Raw(at)
            vx, vy, vz = r.f32(), r.f32(), r.f32()
            derivas.append({"node": idx, "velocity": [vx, vy, -vz]})
        for ch in children(go):
            walk(ch, idx, ch.m_Name if ruta is None else f"{ruta}/{ch.m_Name}")

    walk(root, -1, None)
    return nodos, mallas, materiales, {"por_go": por_go, "camaras": camaras, "luces": luces, "anims": anims, "derivas": derivas}


def muestrear(curva, ancho, frames):
    """Curva legacy (claves con valor) muestreada por interpolación lineal en los instantes de cada cuadro."""
    keys = curva["curve"]["m_Curve"]
    ts = np.array([k["time"] for k in keys], dtype=np.float64)
    comps_ = "xyzw"[:ancho]
    vs = np.array([[k["value"][c] for c in comps_] for k in keys], dtype=np.float64)
    tq = np.arange(frames) / FPS
    out = np.stack([np.interp(tq, ts, vs[:, i]) for i in range(ancho)], axis=1)
    if ancho == 4:   # cuaterniones con signo continuo, para que la interpolación de la app no dé la vuelta larga
        for i in range(1, len(out)):
            if np.dot(out[i], out[i - 1]) < 0:
                out[i] = -out[i]
        out /= np.linalg.norm(out, axis=1, keepdims=True)
    return out


def pistas(anim_go, anim_idx, ruta_anim, nodos, por_go, b):
    """Pistas de la Animation legacy: por ruta relativa al GameObject de la Animation → nodo."""
    a = comp(anim_go, "Animation").read()
    clip_p = a.m_Animation if a.m_Animation.m_PathID else next(x for x in a.m_Animations if x.m_PathID)
    tt = clip_p.deref().read_typetree()
    largo = 0.0
    for key in ("m_PositionCurves", "m_RotationCurves", "m_ScaleCurves"):
        for c in tt.get(key, []):
            ks = c["curve"]["m_Curve"]
            if ks:
                largo = max(largo, ks[-1]["time"])
    frames = int(round(largo * FPS)) + 1
    por_ruta = {}
    for pid, (idx, ruta) in por_go.items():
        if ruta_anim is None:
            rel = ruta
        elif ruta == ruta_anim:
            rel = ""
        elif ruta is not None and ruta.startswith(ruta_anim + "/"):
            rel = ruta[len(ruta_anim) + 1:]
        else:
            continue
        por_ruta[rel] = idx
    out = []
    for key, kind, ancho in (("m_PositionCurves", "t", 3), ("m_RotationCurves", "r", 4), ("m_ScaleCurves", "s", 3)):
        for c in tt.get(key, []):
            n = por_ruta.get(c["path"])
            if n is None or not c["curve"]["m_Curve"]:
                continue
            d = muestrear(c, ancho, frames)
            if kind == "t":
                d[:, 2] *= -1
            elif kind == "r":
                d[:, 0] *= -1
                d[:, 1] *= -1
            out.append({"node": n, "kind": kind, "data": b.add(d.astype(np.float32), "<f4")})
    return {"name": tt["m_Name"], "frames": frames, "fps": FPS, "length": largo, "tracks": out}


def publicar_par(out_dir, bin_name, bin_data, json_name, json_obj):
    """Escribe binario y JSON en temporales del mismo directorio y los publica con os.replace (binario primero)."""
    os.makedirs(out_dir, exist_ok=True)
    tmp_bin = tmp_json = None
    try:
        with tempfile.NamedTemporaryFile(dir=out_dir, prefix=f".{bin_name}.", suffix=".tmp", delete=False) as fb:
            tmp_bin = fb.name
            fb.write(bin_data)
            fb.flush()
            os.fsync(fb.fileno())
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=out_dir,
                                         prefix=f".{json_name}.", suffix=".tmp", delete=False) as fj:
            tmp_json = fj.name
            json.dump(json_obj, fj)
            fj.flush()
            os.fsync(fj.fileno())
        os.replace(tmp_bin, os.path.join(out_dir, bin_name))
        tmp_bin = None
        os.replace(tmp_json, os.path.join(out_dir, json_name))
        tmp_json = None
    finally:
        for p in (tmp_bin, tmp_json):
            if p and os.path.exists(p):
                try:
                    os.unlink(p)
                except OSError:
                    pass


def extraer_cine(env, af, ruta, pid, force):
    nombre = ruta.rsplit("_", 1)[-1]
    out_dir = os.path.join(OUT, nombre)
    if os.path.exists(os.path.join(out_dir, "escena.json")) and not force:
        print(f"{nombre}: ya existe (usa --force)")
        return
    root = af.objects[pid].read()
    b = Bin()
    nodos, mallas, materiales, ex = recorrer(root, b, os.path.join(out_dir, "tex"), max_lado=2048)
    # ColonizationControl: anim (PPtr Animation), moonGameobject (PPtr GameObject), shipContainer (PPtr GameObject)
    nave = luna = None
    m = mono(root, "ColonizationControl")
    if m is not None:
        r = Raw(m)
        r.pptr()
        _, luna_pid = r.pptr()
        _, nave_pid = r.pptr()
        luna = ex["por_go"].get(luna_pid, (None,))[0]
        nave = ex["por_go"].get(nave_pid, (None,))[0]
    if nave is None:
        nave = next((i for i, n in enumerate(nodos) if n["name"] == "ShipOffset"), None)
    clips = [pistas(go, idx, ruta_a, nodos, ex["por_go"], b) for go, idx, ruta_a in ex["anims"]]
    for cam in ex["camaras"]:
        if "fovObjectGo" in cam:
            cam["fovNode"] = ex["por_go"].get(cam.pop("fovObjectGo"), (None,))[0]
    escena = {"name": root.m_Name, "nodes": nodos, "meshes": mallas, "materials": materiales,
              "camera": ex["camaras"][0] if ex["camaras"] else None, "lights": ex["luces"],
              "clips": clips, "shipNode": nave, "moonNode": luna, "drift": ex["derivas"]}
    publicar_par(out_dir, "escena.bin", b.buf, "escena.json", escena)
    print(f"{nombre}: {len(nodos)} nodos, {len(mallas)} mallas, {len(materiales)} materiales, "
          f"{sum(len(c['tracks']) for c in clips)} pistas, nave={nave}, luna={luna}")


def extraer_nave(env, af, ruta, pid, force):
    raza = ruta.rsplit("/", 1)[-1].replace("_colonyship", "")
    out_dir = os.path.join(OUT, "naves", raza)
    if os.path.exists(os.path.join(out_dir, "nave.json")) and not force:
        print(f"nave {raza}: ya existe (usa --force)")
        return
    root = af.objects[pid].read()
    b = Bin()
    nodos, mallas, materiales, _ = recorrer(root, b, os.path.join(out_dir, "tex"), max_lado=1024)
    # Los Quads de destello (flareSet) son sprites aditivos que miran a la cámara: fuera
    mallas = [m for m in mallas if not m["name"].startswith("Quad")]
    publicar_par(out_dir, "nave.bin", b.buf, "nave.json",
                 {"name": root.m_Name, "nodes": nodos, "meshes": mallas, "materials": materiales})
    print(f"nave {raza}: {len(nodos)} nodos, {len(mallas)} mallas, {len(materiales)} materiales")


def extraer_voces(force):
    from extraer_audio import OUT_ROOT, contenedor_audio, extraer_clips
    clips = extraer_clips([(ruta.split("/")[1], arch, pid) for ruta, arch, pid in contenedor_audio("audio/narrator/")
                           if ruta.endswith("/08 cutscenes - orion")], force, "voces", os.path.join(OUT_ROOT, "cutscenes"))
    print(f"[voces] listo: {len(clips)} clips")


def main():
    force = "--force" in sys.argv
    if "--voces" in sys.argv:
        return extraer_voces(force)
    solo = [a for a in sys.argv[1:] if not a.startswith("--")]
    env_main = UnityPy.load(os.path.join(DATA_DIR, "mainData"))
    archivo = next(iter(env_main.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env_main.objects if o.type.name == "ResourceManager").read_typetree()
    env = UnityPy.load(os.path.join(DATA_DIR, "resources.assets"),
                       rutas.RECURSOS_UNITY)
    af = next(iter(env.files.values()))
    fallaron = []
    prefabs = [(ruta, ptr) for ruta, ptr in rm["m_Container"]
               if ruta.startswith(("contentprefabs/cinematics/colonizationcinematic_", "contentprefabs/cinematics/ships/"))
               and externos[ptr["m_FileID"] - 1] == "resources.assets" and (not solo or any(s in ruta for s in solo))]
    for i, (ruta, ptr) in enumerate(prefabs):
        rutas.avance(i, len(prefabs))
        try:
            if ruta.startswith("contentprefabs/cinematics/colonizationcinematic_"):
                extraer_cine(env, af, ruta, ptr["m_PathID"], force)
            else:
                extraer_nave(env, af, ruta, ptr["m_PathID"], force)
        except Exception as e:
            import traceback
            traceback.print_exc()
            print(f"{ruta}: error {e}")
            fallaron.append(ruta)
    if fallaron:
        print(f"fallaron {len(fallaron)}:", " ".join(fallaron))
        sys.exit(1)


if __name__ == "__main__":
    main()
