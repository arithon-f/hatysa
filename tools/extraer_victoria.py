#!/usr/bin/env python3
"""
Extrae las cinemáticas de victoria de Master of Orion (2016) a <raíz>/extracted/victoria/ para que MooMac las dibuje con
SceneKit (Screens/VictoryCinematicView.swift).

De dónde sale cada cosa (Unity 5.2, resources.assets):
- Prefab `contentprefabs/cinematics/endgame/<raza>/victory_{economic,military,scientific}_<raza>` (StageCinematicVictoryView):
  escenario (mallas, luces, partículas, RenderSettingsApply), Animation legacy («Take 001», cámara y naves de la militar y
  haz de la científica), cámara con CustomCameraPostFX (duración y curvas de fundido) y el emperador con su Animator. Los de
  `victory_excellence_*` son restos: el juego nunca los muestra (MustShowCinematicVictory).
- level42, componente de la vista (`cinematicGroup`): qué efecto suena a los cuántos segundos.

Salida:
- escenas/<tipo>_<raza>.json y .bin: nodos, cámara, luces, niebla, materiales, pistas de la animación, partículas ya sorteadas
  (nacimiento, vida, velocidad…: así un instante dado siempre se ve igual) y la secuencia de clips del emperador.
- mallas/<id>.bin y tex/*: compartidas entre razas (casi todo el escenario es el mismo).
- lideres/<raza>.json y .bin: los clips del emperador, con las pistas por ruta y nombre como extraer_consejo.py (sirven también
  para un modelo derivado del de otra raza), y su pose de reposo en cada prefab. Las mallas y los materiales del emperador son
  los de la audiencia (extraer_personajes.py), no se repiten.
- Con --voces: audio/victory/<raza>/{excellence,military,scientific,diplomatic,economic,antarans,defeat}.m4a, el narrador.
Sin ondas de distorsión (refractan la pantalla), destellos de lente, LookAtIK ni las partículas colgadas del emperador.
De la mano izquierda de Unity a la derecha de SceneKit invirtiendo Z, como los demás. Solo lectura sobre el juego.

Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_victoria.py escenas | lideres [raza …] | --voces   [--force]
Siempre rehace lo pedido (--force solo cuenta para las voces).
"""
import glob
import json
import os
import re
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from PIL import Image  # noqa: E402
from extraer_personajes import (DATA_DIR, RAZAS, Bin, bake_clip, bindings_layout, children, comp, find_animator,  # noqa: E402
                                qmul, qrot, q4, rh_pos, rh_quat, transform, v3)
from extraer_gnn import Raw, mono  # noqa: E402
from extraer_colonizacion import pistas  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "victoria")
TIPOS = ("economic", "military", "scientific")
RAZAS = [r for r in RAZAS if r != "antaran"]   # la victoria sobre los antaranos no tiene cinemática propia
FPS_LIDER = 15.0   # como los gestos del Consejo (la app interpola)
MAX_PARTICULAS = 5000
# Barras de pantalla y modelos de referencia que el juego no muestra
EXCLUIR = {"blackBar", "blackBorder", "ref_emperor", "ref_machine"}
VOCES = {"02 victories - excellence": "excellence", "03 victories - military": "military", "04 victories - scientific": "scientific",
         "05 victories - diplomatic": "diplomatic", "06 victories - economic": "economic", "06 victories - antaran": "antarans",
         "07 defeat - military": "defeat"}


# ---------- materiales ----------

class Compartido:
    """Mallas y texturas que varias escenas usan: un archivo por recurso."""

    def __init__(self):
        self.mallas, self.texturas, self.materiales, self.nombres = {}, {}, {}, set()
        for d in ("mallas", "tex", "escenas"):
            os.makedirs(os.path.join(OUT, d), exist_ok=True)

    def guardar(self, img, nombre, clave):
        nombre = re.sub(r"[^\w.-]+", "_", nombre)
        if nombre in self.nombres:
            nombre = f"{nombre}_{zlib.crc32(repr(clave).encode()):08x}"
        self.nombres.add(nombre)
        alfa = img.mode == "RGBA" and img.getextrema()[3][0] < 255
        archivo = f"tex/{nombre}" + (".png" if alfa else ".jpg")
        if alfa:
            img.save(os.path.join(OUT, archivo))
        else:
            img.convert("RGB").save(os.path.join(OUT, archivo), quality=92, subsampling=0)
        return archivo

    def textura(self, clave, nombre, hacer):
        if clave not in self.texturas:
            img = hacer()
            self.texturas[clave] = self.guardar(img, nombre, clave) if img is not None else None
        return self.texturas[clave]

    def malla(self, mesh_o):
        """Escribe la malla y devuelve su descripción (None si no se puede leer)."""
        clave = (mesh_o.assets_file.name, mesh_o.path_id)
        if clave in self.mallas:
            return self.mallas[clave]
        from UnityPy.helpers.MeshHelper import MeshHandler
        m = mesh_o.read()
        h = MeshHandler(m)
        h.process()
        n = h.m_VertexCount
        d = None
        if n:
            b = Bin()
            pos = np.array(h.m_Vertices, dtype=np.float32).reshape(n, 3) * [1, 1, -1]
            d = {"file": f"mallas/{zlib.crc32(repr(clave).encode()):08x}.bin", "vertexCount": n, "positions": b.add(pos, "<f4")}
            if h.m_Normals:
                d["normals"] = b.add(np.array(h.m_Normals, dtype=np.float32).reshape(n, -1)[:, :3] * [1, 1, -1], "<f4")
            if h.m_UV0:   # Unity: v hacia arriba; SceneKit, hacia abajo
                d["uv"] = b.add(np.array(h.m_UV0, dtype=np.float32).reshape(n, -1)[:, :2] * [1, -1] + [0, 1], "<f4")
            d["subs"] = []
            for t in h.get_triangles():
                arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
                d["subs"].append({"off": b.add(arr.ravel(), "<u4"), "count": int(arr.size)})
            with open(os.path.join(OUT, d["file"]), "wb") as f:
                f.write(b.buf)
        self.mallas[clave] = d
        return d


def reducir(img, lado):
    """RGB y alfa por separado: Pillow premultiplica al reescalar RGBA y borraría el color donde el alfa es 0."""
    if max(img.size) <= lado:
        return img
    tam = tuple(max(1, int(x * lado / max(img.size))) for x in img.size)
    if img.mode != "RGBA":
        return img.resize(tam, Image.LANCZOS)
    a = img.getchannel("A").resize(tam, Image.LANCZOS)
    img = img.convert("RGB").resize(tam, Image.LANCZOS)
    img.putalpha(a)
    return img


def leer_material(mp, com):
    """Lo que necesita la app de cada shader: tipo de mezcla, colores y texturas ya preparadas. None si no se dibuja."""
    o = mp.deref()
    clave = (o.assets_file.name, o.path_id)
    if clave in com.materiales:
        return com.materiales[clave]
    m = o.read()
    sp = o.read_typetree()["m_SavedProperties"]
    nom = lambda k: k if isinstance(k, str) else k["name"]   # noqa: E731
    f = {nom(k): v for k, v in sp["m_Floats"]}
    c = {nom(k): [v["r"], v["g"], v["b"], v["a"]] for k, v in sp["m_Colors"]}
    texs = {(k if isinstance(k, str) else k.name): v for k, v in m.m_SavedProperties.m_TexEnvs if v.m_Texture and v.m_Texture.m_PathID}
    s = m.m_Shader.deref().read().m_Script
    s = s.decode("utf-8", "replace") if isinstance(s, (bytes, bytearray)) else s
    shader = re.search(r'Shader\s+"([^"]+)"', s).group(1)
    mq = re.search(r'"QUEUE"\s*=\s*"\s*(\w+)\s*([+-]\s*\d+)?', s)
    cola = {"Background": 1000, "Geometry": 2000, "AlphaTest": 2450, "Transparent": 3000, "Overlay": 4000}.get(mq.group(1), 2000) \
        + int((mq.group(2) or "0").replace(" ", "")) if mq else 2000
    propia = o.read_typetree().get("m_CustomRenderQueue", -1)
    cola = propia if propia is not None and propia >= 0 else cola
    d = {"name": m.m_Name, "queue": cola, "fog": "NoFog" not in shader and "Fog Off" not in shader}

    def imagen(k):
        return texs[k].m_Texture.deref().read().image if k in texs else None

    def id_de(k):
        t = texs[k].m_Texture.deref()
        return t.assets_file.name, t.path_id

    def poner(prop, k, lado):
        """Textura tal cual, con su escala y su envoltura."""
        if k not in texs:
            return
        t = texs[k].m_Texture.deref()
        d[prop] = com.textura((*id_de(k), lado), t.read().m_Name, lambda: reducir(imagen(k), lado))
        st = texs[k]
        d[prop + "ST"] = [st.m_Scale.x, st.m_Scale.y, st.m_Offset.x, st.m_Offset.y]
        d[prop + "Clamp"] = t.read_typetree()["m_TextureSettings"]["m_WrapMode"] == 1

    if "Wave Distortion" in shader:
        d = None
    elif shader.startswith("Unlit/"):
        d["kind"] = "alpha" if "Transparent" in shader else "opaque"
        poner("main", "_MainTex", 4096)
    elif shader.startswith(("Particles/", "Galaxy Layer")) or shader == "Moo/Tactical Ships Additive":
        d["kind"] = "alphaTint" if "Alpha Blended" in shader else "additive"
        d["tint"] = c.get("_TintColor", [0.5] * 4)
        poner("main", "_MainTex", 1024)
    elif shader == "Moo/Tactical Long Beams":
        d.update(kind="beam", tint=c["_TintColor"], second=c["_SecondLayerColor"], factor=f["_Factor"],
                 beam=[f["_Speed"], f["_Speed2"], f["_DistortSpeed"], f["_DistortFactor"]])
        poner("main", "_MainTex", 512)
        poner("distort", "_Distort", 512)
    elif shader in ("Standard", "Legacy Shaders/Specular"):
        std = shader == "Standard"
        d.update(kind="lit", color=c.get("_Color", [1] * 4)[:3],
                 spec=[0.04] * 3 if std else c["_SpecColor"][:3], gloss=f.get("_Glossiness", 0.5) if std else f["_Shininess"])
        poner("main", "_MainTex", 1024)
    else:
        nave(d, shader, f, c, texs, imagen, id_de, com)
    com.materiales[clave] = d
    return d


def nave(d, shader, f, c, texs, imagen, id_de, com):
    """Naves (Marmoset Tactical Ships y los cristales Silicoid): se hornean aquí la difusa con los colores de la flota y el
    brillo propio (motores, luces y ventanas), que el shader arma con varias texturas."""
    alas = shader.endswith("Trilarians")   # alas Elerian y vidrio Trilarian: translúcidas
    d.update(kind="shipAlpha" if alas else "ship", gloss=0.35, spec=[0.25] * 3)

    def arr(k, tam):
        img = imagen(k)
        return None if img is None else np.asarray(img.convert("RGBA").resize(tam), dtype=np.float32) / 255

    base = imagen("_MainTex")
    if base is None:
        base = Image.new("RGBA", (8, 8), (128, 128, 128, 255))
    base = reducir(base.convert("RGBA"), 1024)
    tam = base.size

    def difusa():
        x = np.asarray(base, dtype=np.float32)[..., :3] / 255 * np.array(c.get("_Color", [1] * 4)[:3], dtype=np.float32)
        if "Crystal" in shader:
            return Image.fromarray((np.clip(x * max(f.get("_DiffuseFactor", 1), 0.6), 0, 1) * 255).astype(np.uint8), "RGB")
        masc, sel = arr("_DesignMasks", tam), c.get("_DesignMasksSelect", [0] * 4)
        if masc is not None and any(sel):
            color = sum(np.array(c.get(n, [0] * 4)[:3], dtype=np.float32) * s
                        for n, s in zip(("_ColorDesign", "_ColorDesign2", "_ColorDesign3", "_ColorDesign4"), sel))
            peso = np.clip((masc * np.array(sel, dtype=np.float32)).sum(axis=-1, keepdims=True) * f.get("_ColorDesignGlobalFactor", 1), 0, 1)
            x = x * (1 - peso) + color * peso
        return Image.fromarray((np.clip(x, 0, 1) * 255).astype(np.uint8), "RGB")

    def brillo():
        lado = tuple(max(1, t // 2) for t in tam)
        if "Crystal" in shader:
            masc = arr("_DistortMask", lado)
            if masc is None:
                return None
            x = masc[..., :1] * np.array(c["_DistortColor"][:3], dtype=np.float32) * 0.8
        else:
            il = arr("_Illum", lado)
            if il is None:
                if not alas:
                    return None
                x = np.asarray(base.resize(lado), dtype=np.float32)[..., :3] / 255 * np.array(c.get("_FXColor", [0.5] * 4)[:3], dtype=np.float32) * 0.6
            else:
                g = min(f.get("_GlowStrength", 1), 4) / 2
                x = sum(il[..., i:i + 1] * np.array(c.get(n, [0] * 4)[:3], dtype=np.float32) * k for i, (n, k) in enumerate(
                    (("_EnginesColor", g), ("_LightsColor", g * f.get("_LightsColorStrength", 1)), ("_LightsColor2", g * 0.5))))
        return Image.fromarray((np.clip(x, 0, 1) * 255).astype(np.uint8), "RGB") if x.max() > 0.02 else None

    def normal():
        a = np.asarray(reducir(imagen("_BumpMap").convert("RGBA"), 512), dtype=np.float32) / 255
        x, y = (a[..., 3], a[..., 1]) if a[..., 3].std() > 0.02 else (a[..., 0], a[..., 1])
        x, y = (x * 2 - 1), (y * 2 - 1)
        z = np.sqrt(np.clip(1 - x * x - y * y, 0, 1))
        return Image.fromarray(((np.stack([x, y, z], -1) + 1) / 2 * 255 + 0.5).astype(np.uint8), "RGB")

    idm = (d["name"], *(id_de("_MainTex") if "_MainTex" in texs else ()))
    d["main"] = com.textura((*idm, "d"), d["name"] + "_d", difusa)
    d["glow"] = com.textura((*idm, "g"), d["name"] + "_g", brillo)
    if "_BumpMap" in texs:
        d["normal"] = com.textura((*id_de("_BumpMap"), "n"), d["name"] + "_n", normal)
    if alas:
        d["alpha"] = f.get("_AlphaShip", 0.5)


# ---------- partículas ----------

def curva(m, t, azar):
    """MinMaxCurve de Unity 5.2 en t (0…1); azar elige entre las dos cotas (estados 2 y 3)."""
    def ev(k):
        ks = k["m_Curve"]
        return np.interp(t, [q["time"] for q in ks], [q["value"] for q in ks]) if ks else 0 * np.asarray(t, dtype=float)
    est = m["minMaxState"]
    if est == 0:
        return np.zeros_like(np.asarray(t, dtype=float)) + m["scalar"]
    hi = ev(m["maxCurve"])
    return m["scalar"] * (hi if est == 1 else ev(m["minCurve"]) * (1 - azar) + hi * azar)


def rgba(v):
    v = v["rgba"] if isinstance(v, dict) else v
    return np.array([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255], dtype=np.float32) / 255


def gradiente(g, t):
    """Gradient de Unity 5.2: hasta 8 claves de color y 8 de alfa con tiempos de 16 bits."""
    out = np.zeros((len(t), 4))
    for canales, pref, n in (((0, 1, 2), "ctime", g["m_NumColorKeys"]), ((3,), "atime", g["m_NumAlphaKeys"])):
        ts = [g[f"{pref}{i}"] / 65535 for i in range(n)]
        cs = np.array([rgba(g[f"key{i}"]) for i in range(n)])
        for k in canales:
            out[:, k] = np.interp(t, ts, cs[:, k])
    return out


def particulas(go, mundo, b, com, largo, semilla):
    """Todas las partículas que nacen durante la cinemática, en coordenadas del mundo y con su movimiento."""
    p, r = comp(go, "ParticleSystem"), comp(go, "ParticleSystemRenderer")
    if p is None or r is None or not r.read_typetree().get("m_Enabled", 1):
        return None
    t, rt = p.read_typetree(), r.read_typetree()
    e, ini, forma = t["EmissionModule"], t["InitialModule"], t["ShapeModule"]
    mats = r.read().m_Materials
    if not e["enabled"] or not mats or not mats[0].m_PathID:
        return None
    mat = leer_material(mats[0], com)
    if mat is None:
        return None
    rng = np.random.default_rng(semilla)
    dur, retardo = t["lengthInSec"], t["startDelay"]
    vida_max = float(ini["startLifetime"]["scalar"])
    # Emisión continua, paso a paso, y ráfagas; con precalentado el sistema parte ya lleno
    desde = -vida_max if t["prewarm"] and t["looping"] else retardo
    hasta = largo if t["looping"] else min(largo, retardo + dur)
    paso, resto, nac = 1 / 60, 0.0, []
    for x in np.arange(desde, hasta, paso):
        resto += float(curva(e["rate"], ((x - desde) % dur) / dur, rng.random())) * paso if e["m_Type"] == 0 else 0
        while resto >= 1:
            nac.append(x)
            resto -= 1
    ciclo = desde
    while ciclo < hasta:
        for i in range(e["m_BurstCount"]):
            nac += [ciclo + e[f"time{i}"]] * e[f"cnt{i}"]
        ciclo += dur if t["looping"] else 1e9
    nac = np.array([x for x in nac if x + vida_max > 0 and x < largo])
    if len(nac) > MAX_PARTICULAS:
        nac = np.sort(rng.choice(nac, MAX_PARTICULAS, replace=False))
    n = len(nac)
    if n == 0:
        return None
    fase = ((nac - desde) % dur) / dur
    sorteo = lambda m: curva(m, fase, rng.random(n))   # noqa: E731
    vida, rapidez = np.maximum(sorteo(ini["startLifetime"]), 0.01), sorteo(ini["startSpeed"])
    tam, giro = sorteo(ini["startSize"]), sorteo(ini["startRotation"])
    col = ini["startColor"]
    k = rng.random((n, 1))
    color = {0: lambda: np.tile(rgba(col["maxColor"]), (n, 1)), 1: lambda: gradiente(col["maxGradient"], fase),
             2: lambda: rgba(col["minColor"]) * (1 - k) + rgba(col["maxColor"]) * k,
             3: lambda: gradiente(col["minGradient"], fase) * (1 - k) + gradiente(col["maxGradient"], fase) * k}[col["minMaxState"]]()
    # Forma del emisor (la escala del nodo solo cambia dónde nacen, como en Unity 5.2)
    pos, dire = np.zeros((n, 3)), np.tile([0.0, 0.0, 1.0], (n, 1))
    if forma["enabled"]:
        v = rng.normal(size=(n, 3))
        v /= np.linalg.norm(v, axis=1, keepdims=True)
        radio = rng.random((n, 1)) ** (1 / 3) * forma["radius"]
        if forma["type"] in (0, 1, 2, 3):
            if forma["type"] in (2, 3):
                v[:, 2] = abs(v[:, 2])
            pos, dire = v * (radio if forma["type"] in (0, 2) else forma["radius"]), v
        elif forma["type"] == 5:
            pos = (rng.random((n, 3)) - 0.5) * [forma["boxX"], forma["boxY"], forma["boxZ"]]
        else:   # cono: desde el disco de la base, abriéndose hasta su ángulo
            a, q = rng.random(n) * 2 * np.pi, np.sqrt(rng.random(n))
            pos = np.stack([np.cos(a) * q, np.sin(a) * q, 0 * a], 1) * forma["radius"]
            ab = np.tan(np.radians(min(forma["angle"], 89))) * q
            dire = np.stack([np.cos(a) * ab, np.sin(a) * ab, 1 + 0 * a], 1)
            dire /= np.linalg.norm(dire, axis=1, keepdims=True)
    pm, rot, esc = mundo
    gira = lambda vs: np.array([qrot(rot, x) for x in vs]).reshape(-1, 3)   # noqa: E731
    vel, ace = gira(dire * rapidez[:, None]), np.zeros((n, 3))
    for modulo, sumar in (("VelocityModule", vel), ("ForceModule", ace)):
        q = t[modulo]
        if q["enabled"]:
            x = np.stack([curva(q[a], np.full(n, 0.5), rng.random(n)) for a in "xyz"], 1)
            sumar += x if q["inWorldSpace"] else gira(x)
    ace[:, 1] -= 9.81 * float(ini.get("gravityModifier", 0))
    pos = gira(pos * esc) + pm
    rm = t["RotationModule"]
    spin = curva(rm["curve"], np.full(n, 0.5), rng.random(n)) if rm["enabled"] else np.zeros(n)
    # Tamaño y color a lo largo de la vida: 32 muestras que la app usa como textura
    tl = np.linspace(0, 1, 32)
    talla = curva(t["SizeModule"]["curve"], tl, 0.5) if t["SizeModule"]["enabled"] else np.ones(32)
    cm = t["ColorModule"]
    tinte = np.ones((32, 4))
    if cm["enabled"]:
        g = cm["gradient"]
        tinte = {0: lambda: np.tile(rgba(g["maxColor"]), (32, 1)), 1: lambda: gradiente(g["maxGradient"], tl),
                 2: lambda: np.tile((rgba(g["minColor"]) + rgba(g["maxColor"])) / 2, (32, 1)),
                 3: lambda: (gradiente(g["minGradient"], tl) + gradiente(g["maxGradient"], tl)) / 2}[g["minMaxState"]]()
    # Cinco float4 por partícula, a la derecha de SceneKit
    z = np.array([1, 1, -1])
    datos = np.concatenate([pos * z, nac[:, None], vel * z, vida[:, None], ace * z, tam[:, None], color,
                            giro[:, None], spin[:, None], np.zeros((n, 2))], axis=1)
    return {"name": go.m_Name, "mat": mat, "count": n, "off": b.add(datos, "<f4"),
            "life": b.add(np.concatenate([tinte, np.stack([talla] + [0 * talla] * 3, 1)]), "<f4"),
            "maxSize": rt["m_MaxParticleSize"], "order": rt["m_SortingOrder"]}


# ---------- escena ----------

def animador(go):
    """Estado inicial del Animator y su único sucesor: clip, velocidad, bucle, salida y mezcla."""
    ct = comp(go, "Animator").read().m_Controller.deref()
    tt = ct.read_typetree()
    sm = tt["m_Controller"]["m_StateMachineArray"][0]["data"]
    clips = [p.deref().read().m_Name for p in ct.read().m_AnimationClips]
    estados, i, out = sm["m_StateConstantArray"], sm["m_DefaultState"], []
    while i is not None and len(out) < 2:
        s = estados[i]["data"]
        # Los clips del árbol de mezcla: m_ClipID sobre m_AnimationClips (un solo nodo en todos estos estados)
        clip = clips[s["m_BlendTreeConstantArray"][0]["data"]["m_NodeArray"][0]["data"]["m_ClipID"]]
        tr = [z["data"] for z in s["m_TransitionConstantArray"] if not z["data"]["m_ConditionConstantArray"]
              or z["data"].get("m_HasExitTime", True)]
        sig = tr[0] if tr else None
        out.append({"clip": clip, "speed": s["m_Speed"], "loop": bool(s["m_Loop"]),
                    "exit": sig["m_ExitTime"] if sig else None, "blend": sig["m_TransitionDuration"] if sig else 0})
        i = sig["m_DestinationState"] if sig else None
    return out


def curva_fundido(x):
    ks = [[x.f32() for _ in range(4)][:2] for _ in range(x.i32())]
    x.i32(), x.i32()
    return ks


def efectos():
    """cinematicGroup de StageCinematicVictoryView: {tipo: [[clave, segundos], …]}."""
    out = {t: [] for t in TIPOS}
    for ruta in sorted(glob.glob(os.path.join(DATA_DIR, "level*"))):
        with open(ruta, "rb") as f:
            datos = f.read()
        hallados = list(re.finditer(rb"VICTORY_(MILITARY|SCIENTIFIC|ECONOMIC)_\d{3}", datos))
        for m in hallados:
            fin = m.start() + (len(m.group()) + 3) // 4 * 4
            out[m.group(1).decode().lower()].append([m.group().decode(), round(struct.unpack_from("<f", datos, fin)[0], 3)])
        if hallados:
            return out
    return out


def escena(root, tipo, raza, com, sfx):
    b = Bin()
    nodos, mallas, mats, indice, por_go, luces, sistemas, anims = [], [], [], {}, {}, [], [], []
    camara = None
    post = None
    lider = find_animator(root)

    def con_camara(go):
        return bool(go.m_IsActive) and (comp(go, "Camera") is not None or any(con_camara(c) for c in children(go)))

    def agregar(m):
        if m is None:
            return None
        if id(m) not in indice:
            indice[id(m)] = len(mats)
            mats.append(m)
        return indice[id(m)]

    def walk(go, padre, ruta, mundo, rama):
        nonlocal camara, post
        if not go.m_IsActive or go.m_Name in EXCLUIR:
            return
        tr = transform(go)
        t, q, s = v3(tr.m_LocalPosition), q4(tr.m_LocalRotation), v3(tr.m_LocalScale)
        pm, qm, sm = mundo
        aqui = (np.array(pm) + qrot(qm, tuple(np.array(t) * sm)), qmul(qm, q), np.array(s) * sm)
        idx = len(nodos)
        nodos.append({"name": go.m_Name, "parent": padre, "t": rh_pos(t), "r": rh_quat(q), "s": list(s)})
        por_go[go.object_reader.path_id] = (idx, ruta)
        mr = comp(go, "MeshRenderer")
        if mr is not None and mr.read_typetree().get("m_Enabled", 1):
            mf = comp(go, "MeshFilter").read().m_Mesh
            m = com.malla(mf.deref()) if mf.m_PathID else None
            if m is None and mf.m_PathID:
                print(f"  {tipo} {raza}: malla ilegible en {go.m_Name}")
            elif m is not None:   # algunos nodos vienen sin malla desde el original
                ms = mr.read().m_Materials
                usa = [agregar(leer_material(ms[min(i, len(ms) - 1)], com)) if ms and ms[min(i, len(ms) - 1)].m_PathID else None for i in range(len(m["subs"]))]
                if any(u is not None for u in usa):
                    mallas.append({"node": idx, "mesh": m, "mats": usa})
        c = comp(go, "Camera")
        if c is not None:
            ct = c.read_typetree()
            bg = ct["m_BackGroundColor"]
            camara = {"node": idx, "fov": ct["field of view"], "near": ct["near clip plane"], "far": ct["far clip plane"],
                      "background": [bg["r"], bg["g"], bg["b"]]}
            x = Raw(mono(go, "CustomCameraPostFX"))
            x.pptr(), x.pptr()
            post = {"duration": x.f32()}
            x.f32()
            post["fadeIn"] = curva_fundido(x)
            x.boolean()
            post["fadeOut"] = curva_fundido(x)
            # Efectos de imagen de Unity: viñeta (oscurece según intensidad · 0,1 · distancia²) y brillo [intensidad, umbral]
            x = Raw(mono(go, "Vignetting"))
            x.i32()
            post["vignette"] = x.f32()
            brillo = mono(go, "BloomAndLensFlares")
            post["bloom"] = None
            if brillo is not None and brillo.get_raw_data()[12]:   # m_Enabled
                x = Raw(brillo)
                x.i32(), x.i32(), x.i32(), x.f32(), x.f32()
                post["bloom"] = [x.f32(), x.f32()]
        lo = comp(go, "Light")
        if lo is not None and lo.read_typetree().get("m_Enabled", 1):
            lt = lo.read_typetree()
            cc = lt["m_Color"]
            luces.append({"type": {0: "spot", 1: "directional"}.get(lt["m_Type"], "point"), "color": [cc["r"], cc["g"], cc["b"]],
                          "intensity": lt["m_Intensity"], "range": lt["m_Range"], "spotAngle": lt["m_SpotAngle"],
                          "mask": lt["m_CullingMask"]["m_Bits"], "t": rh_pos(aqui[0]), "r": rh_quat(aqui[1])})
        if comp(go, "Animation") is not None:
            anims.append((go, idx, ruta))
        ps = particulas(go, aqui, b, com, post_largo, zlib.crc32(f"{tipo}{len(sistemas)}{go.m_Name}".encode()))
        if ps is not None:
            ps["mat"] = agregar(ps["mat"])
            sistemas.append(ps)
        es_lider = lider is not None and go.object_reader.path_id == lider.object_reader.path_id
        if es_lider:
            cadena["animator"] = idx
        for ch in children(go):
            # Del emperador solo la rama de la cámara: el esqueleto y las mallas son los de su modelo de la audiencia
            r = rama
            if es_lider or rama:
                r = "camara" if rama == "camara" or comp(ch, "Camera") is not None else "lider" if con_camara(ch) else None
                if r is None:
                    continue
            walk(ch, idx, ch.m_Name if ruta is None else f"{ruta}/{ch.m_Name}", aqui, r)

    cadena = {}
    post_largo = {"economic": 20.5, "military": 20.1, "scientific": 23.0}[tipo]
    walk(root, -1, None, ((0, 0, 0), (0, 0, 0, 1), np.ones(3)), None)

    x = Raw(mono(root, "RenderSettingsApply"))
    x.i32()
    niebla, fc, modo, dens, ini, fin = x.boolean(), x.color(), x.i32(), x.f32(), x.f32(), x.f32()
    x.color()
    amb = [x.color()[:3] for _ in range(3)]   # cielo, horizonte y suelo (AmbientMode Trilight en todos)
    datos = {"name": root.m_Name, **post, "nodes": nodos, "meshes": mallas, "materials": mats, "camera": camara, "lights": luces,
             "ambient": amb, "particles": sistemas, "sfx": sfx[tipo],
             "fog": {"mode": modo, "color": fc[:3], "density": dens, "start": ini, "end": fin} if niebla else None,
             "clips": [pistas(go, i, r, nodos, por_go, b) for go, i, r in anims],
             "leader": {"node": cadena["animator"], "states": animador(lider)}}
    base = os.path.join(OUT, "escenas", f"{tipo}_{raza}")
    with open(base + ".bin", "wb") as f:
        f.write(b.buf)
    with open(base + ".json", "w") as f:
        json.dump(datos, f, default=float)
    print(f"{tipo} {raza}: {len(nodos)} nodos, {len(mallas)} mallas, {len(mats)} materiales, {len(sistemas)} sistemas "
          f"({sum(s['count'] for s in sistemas)} partículas), {len(luces)} luces, clips {[s['clip'] for s in datos['leader']['states']]}")


# ---------- clips del emperador ----------

def clips_lider(raza, prefabs):
    b, clips, reposo, visibles = Bin(), {}, {}, {}
    for tipo in TIPOS:
        go = find_animator(prefabs(tipo, raza))
        nodos, morphs = {}, {}

        def walk(g, rel):
            nodos[zlib.crc32(rel.encode())] = rel
            tr = transform(g)
            pose[rel] = rh_pos(v3(tr.m_LocalPosition)) + rh_quat(q4(tr.m_LocalRotation)) + list(v3(tr.m_LocalScale))
            smr = comp(g, "SkinnedMeshRenderer")
            if smr is not None and smr.read().m_Mesh.m_PathID:
                malla = smr.read().m_Mesh.deref()
                vis[malla.read().m_Name] = bool(g.m_IsActive) and bool(smr.read_typetree().get("m_Enabled", 1))
                for ch in malla.read_typetree()["m_Shapes"]["channels"]:
                    morphs[(zlib.crc32(rel.encode()), ch["nameHash"])] = (malla.read().m_Name, ch["name"])
            for ch in children(g):
                walk(ch, ch.m_Name if rel == "" else f"{rel}/{ch.m_Name}")

        pose, vis = {}, {}
        walk(go, "")
        rutas_ = list(pose)
        reposo[tipo] = {"paths": rutas_, "off": b.add(np.array([pose[r] for r in rutas_]), "<f4")}
        visibles[tipo] = vis
        usados = {s["clip"] for s in animador(go)}
        for p in comp(go, "Animator").read().m_Controller.deref().read().m_AnimationClips:
            o = p.deref()
            nombre = o.read().m_Name
            if nombre not in usados or nombre in clips:
                continue
            tt = o.read_typetree()
            ini, fin = tt["m_MuscleClip"]["m_StartTime"], tt["m_MuscleClip"]["m_StopTime"]
            nf = max(2, int(round((fin - ini) * FPS_LIDER)) + 1)
            vals, gbs = bake_clip(tt, np.linspace(ini, fin, nf))
            pistas_ = []
            for bnd, i, n in bindings_layout(gbs):
                v = vals[i:i + n].T
                tid = bnd.get("classID", bnd.get("typeID"))
                if tid == 4 and bnd["path"] in nodos and bnd["attribute"] in (1, 2, 3):
                    pista = {"node": nodos[bnd["path"]], "kind": " trs"[bnd["attribute"]]}
                    if pista["kind"] == "t":
                        v = v * [1, 1, -1]
                    elif pista["kind"] == "r":
                        v = v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9) * [-1, -1, 1, 1]
                elif tid == 137 and (bnd["path"], bnd["attribute"]) in morphs:
                    malla, morph = morphs[(bnd["path"], bnd["attribute"])]
                    pista, v = {"mesh": malla, "morph": morph, "kind": "w"}, v / 100.0
                else:
                    continue
                if np.ptp(v, axis=0).max() < 1e-6:
                    pista["const"] = [round(float(x), 6) for x in v[0]]
                else:
                    pista["off"] = b.add(v, "<f4")
                pistas_.append(pista)
            clips[nombre] = {"name": nombre, "frames": nf, "duration": float(fin - ini), "tracks": pistas_}
        assert usados <= set(clips), f"{raza} {tipo}: faltan clips {usados - set(clips)}"
    os.makedirs(os.path.join(OUT, "lideres"), exist_ok=True)
    base = os.path.join(OUT, "lideres", raza)
    with open(base + ".bin", "wb") as f:
        f.write(b.buf)
    with open(base + ".json", "w") as f:
        json.dump({"clips": clips, "rest": reposo, "visible": visibles}, f)
    print(f"{raza}: {len(b.buf) / 1e6:.1f} MB, " + ", ".join(f"{k} {c['duration']:.1f} s" for k, c in clips.items()))


def voces(force):
    from extraer_audio import OUT_ROOT, contenedor_audio, extraer_clips
    lista = [(f"{ruta.split('/')[-2]}/{VOCES[ruta.split('/')[-1]]}", arch, pid) for ruta, arch, pid in contenedor_audio("audio/narrator/")
             if ruta.split("/")[-1] in VOCES]
    clips = extraer_clips(lista, force, "voces", os.path.join(OUT_ROOT, "victory"))
    print(f"[voces] listo: {len(clips)} clips")


def main():
    pedido = [a for a in sys.argv[1:] if not a.startswith("--")]
    if "--voces" in sys.argv:
        return voces("--force" in sys.argv)
    if not pedido or pedido[0] not in ("escenas", "lideres"):
        sys.exit(__doc__)
    env_main = UnityPy.load(os.path.join(DATA_DIR, "mainData"))
    rm = next(o for o in env_main.objects if o.type.name == "ResourceManager").read_typetree()
    pids = {r: p["m_PathID"] for r, p in rm["m_Container"] if r.startswith("contentprefabs/cinematics/endgame/")}
    env = UnityPy.load(os.path.join(DATA_DIR, "resources.assets"), rutas.RECURSOS_UNITY)
    af = next(iter(env.files.values()))

    def prefabs(tipo, raza):
        return af.objects[pids[f"contentprefabs/cinematics/endgame/{raza}/victory_{tipo}_{raza}"]].read()

    if pedido[0] == "lideres":
        razas = pedido[1:] or RAZAS
        for i, raza in enumerate(razas):
            rutas.avance(i, len(razas))
            clips_lider(raza, prefabs)
        return
    com, sfx = Compartido(), efectos()
    if not sfx["scientific"]:
        sys.exit("no se encontró cinematicGroup en los niveles")
    todas = [(t, r) for t in TIPOS for r in RAZAS if not pedido[1:] or r in pedido[1:]]
    for i, (tipo, raza) in enumerate(todas):
        rutas.avance(i, len(todas))
        escena(prefabs(tipo, raza), tipo, raza, com, sfx)


if __name__ == "__main__":
    main()
