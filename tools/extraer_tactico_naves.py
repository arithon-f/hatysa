#!/usr/bin/env python3
"""
Modelos 3D de la batalla táctica: todos los prefabs de ContentPrefabs/tactical/ships/<raza>/<raza>_<modelo> (cascos y su
variante _b, cazas, baterías, estaciones, naves civiles, piratas, antaranos, guardián de Orion y monstruos).

Cómo elige el juego (StageTacticalView.CreateShip): <raza> es race.filename en minúsculas y <modelo> es blueprint.model, que sale
de shiphullmodels.yaml por casco y variante; si ese prefab no existe usa el de «human». Los mods solo agregan cascos que apuntan a
estos mismos modelos. No se extraen PixelShips (flota retro, opción aparte), Holographic_Ships ni ships/test.

Salida en <datos>/extracted/tactico/naves/:
  - indice.json: por modelo, su archivo y medidas (sin leer el resto); texturas compartidas y cubemaps de reflejo;
  - <raza>.json: por modelo, nodos, mallas y materiales con el formato de extraer_asalto.py (offsets en modelos.bin), más anclajes
    (armas, daño, motores, escudo, cámara) y clips;
  - modelos.bin: uno solo para todas las razas (cada bloque se guarda una vez), pensado para leerse mapeado en memoria;
  - tex/: color, normal, especular, emisiva y datos en JPEG; máscaras de los cuatro diseños en PNG.
De la mano izquierda de Unity a la derecha de SceneKit invirtiendo Z; la proa queda en +X. Solo lectura sobre el juego.

Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_tactico_naves.py [raza …]   (con razas: solo esas, para probar)
"""
import json
import os
import re
import shutil
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from PIL import Image  # noqa: E402
from UnityPy.helpers.MeshHelper import MeshHandler  # noqa: E402
from extraer_asalto import Unico  # noqa: E402
from extraer_colonizacion import pistas  # noqa: E402
from extraer_gnn import Raw, mono  # noqa: E402
from extraer_personajes import (bake_clip, bindings_layout, children, comp, comps, q4, rh_mat, rh_pos, rh_quat,  # noqa: E402
                                transform, v3)
from extraer_victoria import curva, gradiente, reducir, rgba  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "tactico", "naves")
RAIZ = "contentprefabs/tactical/ships/"
FPS = 15.0   # clips de los monstruos (la app interpola)
# Cascos que llenan la pantalla: color y normal a 2048; los demás, a 1024
GRANDES = re.compile(r"titan|doomstar|starbase|battlestation|starfortress|guardian|dragon$|eel|squid|amoeba")
# El juego trae este material sin textura de color y la nave sale blanca; usa las máscaras y normales del Titan B, así que lleva su color
SIN_COLOR = {"Terran_Colony": "Terrans_Titan_B_D"}
ANCLAJES = {"weapon": "weaponpoints", "damage": "damagepoints"}

# Qué hace cada shader (los nombres completos van igual en «shader», que es lo que mira AssaultModel)
TIPOS = {
    "Moo/Marmoset Tactical Ships Optimized": "hull",
    "Moo/Marmoset Tactical Ships Optimized Trilarians Distort": "hullDistort",
    "Moo/Marmoset Tactical Ships Optimized Trilarians": "hullAlpha",
    "Moo/Marmoset Tactical Ships Optimized Transparent": "glass",
    "Standard": "glass",
    "Moo/Tactical Ships Crystal": "crystal",
    "Moo/Tactical Ships Add Lights": "lights",
    "Moo/Tactical Lasers": "laser",
    "Moo/Tactical Ships Additive": "additive",
    "Particles/Additive +": "additive",
    "NGD Antarans FX": "rays",
    "Moo/Characters/ToonShader_Ramp_Rim_SS": "toon",
    "Moo/Character Shader Transparent": "toonAlpha",
}
CASCO = """_Color _Metalness _DesignMasksSelect _ColorDesign _ColorDesign2 _ColorDesign3 _ColorDesign4 _ColorDesignGlobalFactor
 _ColorDesignSpec _ColorDesignGloss _BumpIntensity _SpecColor _SpecInt _Shininess _Fresnel _DetailSize _DetailIntensity
 _DetailNormalIntensity _GlowStrength _EnginesColor _LightsColor _LightsColorStrength _LightsColor2 _EnginesSpeed _LightSpeed
 _IllumDetailSize _EmissionLM _ReflectivityColor _Roughness _RoughnessIntensity _DamageEmissiveColor _DamageSpeed _DamageSize"""
PROPS = {
    "hull": CASCO,
    "hullDistort": CASCO + " _FXFactor _FXSpeed _FXSize",
    "hullAlpha": CASCO + " _FXColor _FXFactor _FXSpeed _FXSize _AlphaShip _TransparentSlider _TransparentColor _Cutoff",
    "glass": "_Color _Glossiness _Metallic _EmissionColor _AlphaShip",
    "crystal": """_DiffuseFactor _Reflectivity _ReflectivityColor _BumpDepth _SpecColor _SpecularIntensity _Glossiness _DistortColor
 _DistortSize _DistortFactor _DistortSpeed _DistortDotsSpeed _EmissiveFactor""",
    "lights": "_TintColor _AddFactor _SpeedX _GradientSize _LightScale _MaxLightScale",
    "laser": "_TintColor _Factor _Speed _Speed2",
    "additive": "_TintColor _AddFactor",
    "rays": "_TintColor _Color _Tile _Tile2 _Speed _Speed2",
    "toon": """_Color _DiffuseFactor _Shading _ShadingSoftness _SpecularColor _SpecularFactor _Glossiness _RimColor _RimFactor
 _RimPower _RimShade _RimSoftness _EmissiveColor _EmissiveFactor _Speed _SubSurfaceColor _SubSurfaceFactor _BumpIntensity""",
    "toonAlpha": "_Color _DiffusePower _SpecularIntensity _Glossiness _RimColor _RimPower _RimFactor _EmissiveFactor",
}


def redondo(v, n=5):
    return [round(float(x), n) for x in v]


# ---------- texturas ----------

class Texturas:
    """Cada textura se escribe una vez, aunque la usen varias razas."""

    def __init__(self):
        self.hechas, self.nombres, self.cubos, self.repuestos = {}, {}, {}, {}
        os.makedirs(os.path.join(OUT, "tex"), exist_ok=True)

    @staticmethod
    def leer(o, lado):
        return reducir(o.read().image.convert("RGBA"), lado)

    def guardar(self, clave, nombre, hacer, calidad=86, muestreo=0):
        """hacer() devuelve la imagen, o None si no aporta nada (negra, plana). muestreo 2 (4:2:0) solo donde los canales son un color."""
        if clave not in self.hechas:
            img = hacer()
            if img is not None:
                nombre = re.sub(r"[^\w.-]+", "_", nombre)
                if self.nombres.setdefault(nombre.lower(), clave) != clave:   # el juego repite nombres; el disco no distingue mayúsculas
                    nombre += f"_{zlib.crc32(repr(clave).encode()):08x}"
                nombre += ".png" if img.mode == "RGBA" else ".jpg"
                ruta = os.path.join(OUT, "tex", nombre)
                img.save(ruta, optimize=True) if img.mode == "RGBA" else img.save(ruta, quality=calidad, subsampling=muestreo, optimize=True)
                img = nombre
            self.hechas[clave] = img
        return self.hechas[clave]

    def color(self, o, lado, calidad=86, muestreo=2):
        return self.guardar((ident(o), "d", lado), o.peek_name(), lambda: self.leer(o, lado).convert("RGB"), calidad, muestreo)

    def emisiva(self, o, lado):
        def hacer():
            img = self.leer(o, lado).convert("RGB")
            return img if max(m for _, m in img.getextrema()) > 8 else None
        return self.guardar((ident(o), "e", lado), o.peek_name(), hacer)

    def aditiva(self, o, lado=512):
        """Color por alfa: estos shaders suman rgb·a."""
        def hacer():
            a = np.asarray(self.leer(o, lado), dtype=np.float32)
            return Image.fromarray((a[..., :3] * a[..., 3:] / 255 + 0.5).astype(np.uint8), "RGB")
        return self.guardar((ident(o), "a", lado), o.peek_name() + "_add", hacer)

    def con_alfa(self, o, lado):
        return self.guardar((ident(o), "p", lado), o.peek_name(), lambda: self.leer(o, lado))

    def normal(self, o, lado):
        def hacer():
            a = np.asarray(self.leer(o, lado), dtype=np.float32) / 255
            x, y = (a[..., 3] if a[..., 3].std() > 0.004 else a[..., 0]) * 2 - 1, a[..., 1] * 2 - 1   # DXT5nm: X en el alfa
            if max(x.std(), y.std()) < 0.004:
                return None
            z = np.sqrt(np.clip(1 - x * x - y * y, 0, 1))
            return Image.fromarray(((np.stack([x, y, z], -1) + 1) / 2 * 255 + 0.5).astype(np.uint8), "RGB")
        return self.guardar((ident(o), "n", lado), o.peek_name() + "_n", hacer, 82)

    def disenos(self, o, lado=1024):
        """Las cuatro máscaras de pintura (una por canal, incluido el alfa)."""
        def hacer():
            img = self.leer(o, lado)
            return img if any(b - a > 8 for a, b in img.getextrema()) else None
        return self.guardar((ident(o), "m", lado), o.peek_name(), hacer)

    def datos(self, nombre, espec, difusa, illum, lado):
        """R: brillo (alfa de la especular); G: exponente metálico (alfa de la difusa); B: dónde va el detalle (alfa de la emisiva)."""
        fuentes = (espec, difusa, illum)

        def hacer():
            canales = [o and o.read().image.convert("RGBA").getchannel("A") for o in fuentes]
            canales = [None if c is None or c.getextrema()[0] == 255 else c for c in canales]
            tam = (min(lado, max((c.width for c in canales if c), default=8)),) * 2
            return Image.merge("RGB", [c.resize(tam, Image.LANCZOS) if c else Image.new("L", tam, 255) for c in canales])
        return self.guardar((*(ident(o) if o else None for o in fuentes), "g", lado), nombre + "_g", hacer, 80)

    def cubo(self, o):
        """Cubemap RGBM como tira vertical (+X, −X, +Y, −Y, +Z, −Z de Unity) ya multiplicada por el alfa."""
        from UnityPy.export.Texture2DConverter import parse_image_data
        c, n = o.read(), o.read_typetree()["m_CompleteImageSize"]
        w, h = c.m_Width, c.m_Height
        tira = np.concatenate([np.asarray(parse_image_data(bytes(c.image_data[i * n:(i + 1) * n]), w, h, c.m_TextureFormat, o.version, o.platform,
                                                           getattr(c, "m_PlatformBlob", None)).convert("RGBA"), dtype=np.float32) for i in range(6)])
        img = Image.fromarray((tira[..., :3] * tira[..., 3:] / 255 + 0.5).astype(np.uint8), "RGB")
        self.cubos[c.m_Name] = self.guardar((ident(o), "cubo"), c.m_Name + "_cube", lambda: reducir(img, 256 * 6), 92)
        return c.m_Name


def ident(o):
    return o.assets_file.name, o.path_id


# ---------- materiales ----------

def leer_shader(mp):
    s = mp.deref().read().m_Shader.deref().read()
    t = getattr(s, "m_Script", "") or ""
    t = t.decode("utf-8", "replace") if isinstance(t, (bytes, bytearray)) else t
    m = re.search(r'Shader\s+"([^"]+)"', t)
    return (m.group(1) if m else s.m_Name), t


def material(mp, tx, grande):
    mo = mp.deref()
    m, sp = mo.read(), mo.read_typetree()["m_SavedProperties"]
    nom = lambda k: k if isinstance(k, str) else k["name"]   # noqa: E731
    val = {nom(k): round(v, 5) for k, v in sp["m_Floats"]} | {nom(k): redondo([v["r"], v["g"], v["b"], v["a"]]) for k, v in sp["m_Colors"]}
    t, st = {}, {}
    for k, v in m.m_SavedProperties.m_TexEnvs:
        k = k if isinstance(k, str) else k.name
        if v.m_Texture.m_PathID:
            o = v.m_Texture.deref()
            if o.type.name in ("Texture2D", "Cubemap"):   # sin las ProceduralTexture (Substance), que no traen imagen
                t[k] = o
                e = redondo([v.m_Scale.x, v.m_Scale.y, v.m_Offset.x, v.m_Offset.y])
                if e != [1, 1, 0, 0]:
                    st[k] = e
    shader, _ = leer_shader(mp)
    tipo = TIPOS[shader]
    d = {"name": m.m_Name, "shader": shader, "kind": tipo, "diffuse": None, "p": {k: val[k] for k in PROPS[tipo].split() if k in val}}
    g = t.get
    if tipo.startswith("hull") or tipo == "glass":
        lado, medio = (2048, 1024) if grande else (1024, 512)
        dif, esp, ilu = g("_MainTex") or tx.repuestos.get(m.m_Name), g("_SpecTex"), g("_Illum")
        d["diffuse"] = tx.color(dif, lado) if dif else None
        d["normal"] = tx.normal(g("_BumpMap"), lado) if g("_BumpMap") else None
        d["illum"] = tx.emisiva(ilu, 1024) if ilu else None
        if tipo != "glass":
            d["spec"] = tx.color(esp, medio, 80) if esp else None
            d["data"] = tx.datos(m.m_Name, esp, dif, ilu, medio)
            d["masks"] = tx.disenos(g("_DesignMasks")) if g("_DesignMasks") else None
            d["detail"] = tx.color(g("_DetailTex"), 512, 88, 0) if g("_DetailTex") else None
            d["detailNormal"] = tx.normal(g("_DetailNormal"), 512) if g("_DetailNormal") else None
        if g("_FXMap"):
            d["fxMap"] = tx.color(g("_FXMap"), 512)
        if tipo == "hullAlpha" and g("_FXSpeedMask"):
            d["fxMask"] = tx.color(g("_FXSpeedMask"), 512)
        if g("_SpecCubeIBL"):
            d["cube"] = tx.cubo(g("_SpecCubeIBL"))
    elif tipo == "crystal":
        d["diffuse"] = tx.color(g("_MainTex"), 2048 if grande else 1024)
        d["normal"] = tx.normal(g("_BumpMap"), 1024) if g("_BumpMap") else None
        d["spec"] = tx.color(g("_SpecularMask"), 512)
        d["data"] = tx.datos(m.m_Name, g("_SpecularMask"), None, None, 512)
        d["fxMap"], d["fxMask"] = tx.color(g("_DistortMap"), 512, 92, 0), tx.color(g("_DistortMask"), 512)
        if g("_Cube"):
            d["cube"] = tx.cubo(g("_Cube"))
    elif tipo in ("toon", "toonAlpha"):
        d["diffuse"] = tx.con_alfa(g("_MainTex"), 1024) if tipo == "toonAlpha" else tx.color(g("_MainTex"), 1024)
        n = g("_NormalMap") or g("_BumpMap")
        d["normal"] = tx.normal(n, 1024) if n else None
        d["illum"] = tx.emisiva(g("_EmissiveMap"), 1024) if g("_EmissiveMap") else None
        d["fxMap"] = tx.color(g("_EmissiveNoise"), 512) if g("_EmissiveNoise") else None
        d["ramp"] = tx.color(g("_ShadingRamp"), 256, 95) if g("_ShadingRamp") else None
    else:
        d["diffuse"] = tx.aditiva(g("_MainTex"))
        if tipo == "lights":
            d["lightsColor"], d["animMask"] = tx.color(g("_LightsColor"), 64, 95), tx.color(g("_AnimMask"), 1024, 95)
    d = {k: v for k, v in d.items() if v is not None or k == "diffuse"}
    if st:
        d["st"] = st
    return d


# ---------- partículas y estelas ----------

def rango(m):
    """[mínimo, máximo] de un MinMaxCurve al empezar."""
    return redondo([float(curva(m, 0.0, 0.0)), float(curva(m, 0.0, 1.0))])


def textura_fx(rend, tx):
    """Textura, mezcla y tinte del primer material de un sistema de partículas o de una estela."""
    mats = [x for x in rend.read().m_Materials if x.m_PathID]
    try:
        mo = mats[0].deref()
    except (IndexError, FileNotFoundError):   # Default-Particle, integrado en Unity
        return None
    t = next((v.m_Texture for k, v in mo.read().m_SavedProperties.m_TexEnvs if (k if isinstance(k, str) else k.name) == "_MainTex"), None)
    if t is None or not t.m_PathID:
        return None
    shader, texto = leer_shader(mats[0])
    suma = re.search(r"Blend\s+\w+\s+One\b", texto) is not None
    tinte = next((v for k, v in mo.read_typetree()["m_SavedProperties"]["m_Colors"] if (k if isinstance(k, str) else k["name"]) == "_TintColor"), None)
    return {"tex": tx.aditiva(t.deref(), 256) if suma else tx.con_alfa(t.deref(), 256), "blend": "add" if suma else "alpha", "shader": shader,
            "tint": redondo([tinte[c] for c in "rgba"]) if tinte else [0.5] * 4}


def particula(go, m, tx):
    ps, rend = comp(go, "ParticleSystem"), comp(go, "ParticleSystemRenderer")
    if ps is None or rend is None or not rend.read_typetree().get("m_Enabled", 1):
        return None
    t = ps.read_typetree()
    ini, emi, forma = t["InitialModule"], t["EmissionModule"], t["ShapeModule"]
    fx = textura_fx(rend, tx)
    if fx is None or not emi["enabled"]:
        return None
    col = ini["startColor"]
    par = {0: ("maxColor",) * 2, 2: ("minColor", "maxColor")}.get(col["minMaxState"])
    color = [rgba(col[k]) for k in par] if par else [gradiente(col[k], [0.0])[0] for k in ("maxGradient" if col["minMaxState"] == 1 else "minGradient", "maxGradient")]
    tl = np.linspace(0, 1, 8)
    d = {"name": go.m_Name, **lugar(m), **fx, "color": [redondo(c, 3) for c in color], "life": rango(ini["startLifetime"]), "speed": rango(ini["startSpeed"]),
         "size": rango(ini["startSize"]), "rate": rango(emi["rate"])[1], "max": ini["maxNumParticles"]}
    if forma["enabled"]:
        d["shape"] = {"type": forma["type"], "radius": round(forma["radius"], 4), "angle": round(forma["angle"], 2)}
    if t["SizeModule"]["enabled"]:
        d["sizeOverLife"] = redondo(curva(t["SizeModule"]["curve"], tl, 1.0), 3)
    if t["ColorModule"]["enabled"]:
        g = t["ColorModule"]["gradient"]
        if g["minMaxState"] in (1, 3):
            d["colorOverLife"] = [redondo(c, 3) for c in gradiente(g["maxGradient"], tl)]
    return d


def estela(go, m, tx):
    tr = comp(go, "TrailRenderer")
    if tr is None:
        return None
    t = tr.read_typetree()
    fx = textura_fx(tr, tx)
    if fx is None or not t["m_Enabled"]:
        return None
    return {"name": go.m_Name, **lugar(m), **fx, "time": round(t["m_Time"], 3), "width": redondo([t["m_StartWidth"], t["m_EndWidth"]]),
            "colors": [redondo(rgba(t["m_Colors"][f"m_Color[{i}]"]), 3) for i in range(5)]}


# ---------- geometría ----------

def trs(go):
    tr = transform(go)
    x, y, z, w = q4(tr.m_LocalRotation)
    r = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                  [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                  [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
    m = np.eye(4)
    m[:3, :3] = r * np.array(v3(tr.m_LocalScale))
    m[:3, 3] = v3(tr.m_LocalPosition)
    return m


def lugar(m):
    """Posición, dirección (+Z de Unity, hacia donde emite o apunta) y escala de un anclaje, en el espacio del modelo."""
    f = m[:3, 2] / max(np.linalg.norm(m[:3, 2]), 1e-9)
    return {"p": redondo([m[0, 3], m[1, 3], -m[2, 3]]), "dir": redondo([f[0], f[1], -f[2]], 4), "scale": round(float(np.linalg.norm(m[:3, 2])), 5)}


def malla(mesh_p, b):
    """Bloques de una malla en modelos.bin y sus posiciones en Unity (None si no se puede leer)."""
    mo = mesh_p.deref()
    h = MeshHandler(mo.read())
    h.process()
    n = h.m_VertexCount
    if not n:
        return None
    arr = lambda k, w: np.array(getattr(h, k), dtype=np.float32).reshape(n, -1)[:, :w] if getattr(h, k, None) else None   # noqa: E731
    pos, nor, uv, uv2 = arr("m_Vertices", 3), arr("m_Normals", 3), arr("m_UV0", 2), arr("m_UV1", 2)
    giro = np.array([1, 1, -1], dtype=np.float32)
    d = {"vertexCount": n, "positions": b.add(pos * giro, "<f4")}
    if nor is not None:
        d["normals"] = b.add(nor * giro, "<f4")
    if uv is not None:
        d["uv"] = b.add(uv, "<f4")
    if uv2 is not None and (uv is None or not np.array_equal(uv, uv2)):
        d["uv2"] = b.add(uv2, "<f4")
    col = arr("m_Colors", 4)
    if col is not None:
        col = col / 255 if col.max() > 1.5 else col
        if col.min() < 0.99:
            d["colors"] = b.add(col, "<f4")
    d["subs"] = [b.add(np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]].ravel(), "<u4") for t in h.get_triangles()]
    d["counts"] = [3 * len(t) for t in h.get_triangles()]
    if h.m_BoneWeights:
        d["boneWeights"] = b.add(np.array(h.m_BoneWeights, dtype=np.float32).reshape(n, 4), "<f4")
        d["boneIndices"] = b.add(np.array(h.m_BoneIndices, dtype=np.uint16).reshape(n, 4), "<u2")
        d["bindPoses"] = b.add([rh_mat(m) for m in mo.read_typetree()["m_BindPose"]], "<f4")
    return d, pos


class Modelo:
    def __init__(self, root, b, tx, grande, mallas_vistas):
        self.b, self.tx, self.grande, self.vistas = b, tx, grande, mallas_vistas
        self.nodos, self.mallas, self.materiales, self.indice = [], [], [], {}
        self.por_go, self.por_tr, self.mundo, self.pieles, self.anims, self.caja = {}, {}, [], [], [], []
        self.d = {"weapon": [], "damage": [], "thrusters": {"idle": [], "on": [], "trails": []}, "glows": []}
        base = np.eye(4)
        base[0, 0], base[1, 1], base[2, 2] = v3(transform(root).m_LocalScale)   # el juego pone la posición y el giro en la batalla
        self.raiz = root
        for ch in [root, *children(root)]:
            if ch is root:
                self.nodo(root, -1, base)
                continue
            m, n = base @ trs(ch), ch.m_Name.lower()
            if n == "shields":
                self.escudo(ch, m)
            elif n in ANCLAJES.values():
                clave = next(k for k, v in ANCLAJES.items() if v == n)
                self.d[clave] = [{"name": x.m_Name, **lugar(m @ trs(x)), "copy": self.sigue(x)} for x in children(ch)]
            elif "thruster" in n:
                self.motores(ch, m, "on" if "_on" in n else "idle", True)
            elif n == "povcam":
                self.d["pov"] = lugar(m) | {"fov": comp(ch, "Camera").read_typetree()["field of view"]}
            elif n == "scposition":
                self.d["stellarConverter"] = lugar(m)
            else:
                self.recorrer(ch, 0, m, ch.m_Name)
        self.pieles_y_huesos()

    def nodo(self, go, padre, m):
        tr, i = transform(go), len(self.nodos)
        t, r = ([0, 0, 0], [0, 0, 0, 1]) if padre < 0 else (rh_pos(v3(tr.m_LocalPosition)), rh_quat(q4(tr.m_LocalRotation)))
        self.nodos.append({"name": go.m_Name, "parent": padre, "t": redondo(t, 6), "r": redondo(r, 7), "s": redondo(v3(tr.m_LocalScale), 6)})
        self.mundo.append(m)
        self.por_go[go.object_reader.path_id] = i
        self.por_tr[tr.object_reader.path_id] = i
        giro = mono(go, "AutoRotate")
        if giro is not None:
            r = Raw(giro)
            r.boolean()   # autoDisableOnInvisible
            v = [r.f32(), r.f32(), r.f32()]
            if any(v):
                self.nodos[i]["rot"] = redondo(v, 3)
        return i

    def recorrer(self, go, padre, m, ruta):
        if not go.m_IsActive or go.m_Name == "DamageSparks":   # chispas de daño: iguales en todas las naves, las pone la app
            return
        i = self.nodo(go, padre, m)
        mr, sk = comp(go, "MeshRenderer"), comp(go, "SkinnedMeshRenderer")
        if mr is not None and comp(go, "MeshFilter") is not None and mr.read_typetree().get("m_Enabled", 1):
            self.poner_malla(go, i, mr.read().m_Materials, comp(go, "MeshFilter").read().m_Mesh)
        if sk is not None and sk.read_typetree().get("m_Enabled", 1):
            self.pieles.append((go, i, sk.read()))
        for c in comps(go):
            if c.type.name in ("Animator", "Animation"):
                self.anims.append((c, go, i, ruta))
        p = particula(go, m, self.tx)
        if p:
            self.d["glows"].append({"node": i, **p})
        for ch in children(go):
            self.recorrer(ch, i, m @ trs(ch), f"{ruta}/{ch.m_Name}")

    def poner_malla(self, go, i, mats, mesh_p):
        if not mesh_p.m_PathID:
            return None
        k = ident(mesh_p.deref())
        if k not in self.vistas:
            self.vistas[k] = malla(mesh_p, self.b)
        if self.vistas[k] is None or not mats:
            return None
        info, pos = self.vistas[k]
        d = {"name": go.m_Name, "node": i, **{x: v for x, v in info.items() if x not in ("subs", "counts")}, "submeshes": []}
        solida = False
        # Unity dibuja una submalla por material; los materiales de más repiten la última y los de menos la dejan sin dibujar
        for j, mp in enumerate(mats):
            if not mp.m_PathID:
                continue
            s, mk = min(j, len(info["subs"]) - 1), ident(mp.deref())
            if mk not in self.indice:
                self.indice[mk] = len(self.materiales)
                self.materiales.append(material(mp, self.tx, self.grande))
            solida |= self.materiales[self.indice[mk]]["kind"] not in ("lights", "laser", "additive", "rays")
            d["submeshes"].append({"indices": info["subs"][s], "count": info["counts"][s], "material": self.indice[mk]})
        self.mallas.append(d)
        if solida and "boneWeights" not in info:
            self.caja.append(pos @ self.mundo[i][:3, :3].T + self.mundo[i][:3, 3])
        return d, pos

    def motores(self, go, m, cual, primero=False):
        if not primero and not go.m_IsActive:   # el grupo Thrusters_On viene apagado: lo enciende el juego
            return
        p, e = particula(go, m, self.tx), estela(go, m, self.tx)
        if p:
            self.d["thrusters"][cual].append(p | {"copy": self.sigue(go)})
        if e:
            self.d["thrusters"]["trails"].append(e | {"copy": self.sigue(go)})
        for ch in children(go):
            self.motores(ch, m @ trs(ch), cual)

    def sigue(self, go):
        """Transform que persigue con CopyPos (armas y motores de los monstruos y del guardián)."""
        c = mono(go, "CopyPos")
        return Raw(c).pptr()[1] if c is not None else None

    def escudo(self, go, m):
        s = next((c for c in children(go) if c.m_Name == "shieldScaled"), None)
        if s is None:
            return
        w = m @ trs(s)
        # Esfera de Unity (diámetro 1) deformada: semiejes sobre X, Y y Z del modelo
        self.d["shield"] = {"center": redondo([w[0, 3], w[1, 3], -w[2, 3]]), "radii": redondo(np.linalg.norm(w[:3, :3], axis=1) / 2)}

    def pieles_y_huesos(self):
        for go, i, sk in self.pieles:
            puesta = self.poner_malla(go, i, sk.m_Materials, sk.m_Mesh)
            d, pos = puesta
            d["bones"] = [self.por_tr[bp.m_PathID] for bp in sk.m_Bones]
            # Caja en la pose del prefab
            h = MeshHandler(sk.m_Mesh.deref().read())
            h.process()
            bw, bi = np.array(h.m_BoneWeights).reshape(-1, 4), np.array(h.m_BoneIndices).reshape(-1, 4)
            bind = [np.array([[x[f"e{r}{c}"] for c in range(4)] for r in range(4)]) for x in sk.m_Mesh.deref().read_typetree()["m_BindPose"]]
            hueso = np.stack([self.mundo[n] @ q for n, q in zip(d["bones"], bind)])
            p4 = np.concatenate([pos, np.ones((len(pos), 1))], 1)
            self.caja.append(np.einsum("vb,vbij,vj->vi", bw, hueso[bi], p4)[:, :3])
        for lista in (self.d["weapon"], self.d["damage"], self.d["thrusters"]["idle"], self.d["thrusters"]["on"], self.d["thrusters"]["trails"]):
            for x in lista:
                n = self.por_tr.get(x.pop("copy", None))
                if n is not None:
                    x["node"] = n

    def clips(self):
        out = {}
        for c, go, i, ruta in self.anims:
            if c.type.name == "Animation":
                pid = {p: (n, r) for p, n, r in self.rutas(go, None)}
                x = pistas(go, i, None, self.nodos, pid, self.b)
                tr = [{"node": t["node"], "kind": t["kind"], "off": t["data"]} for t in x["tracks"]]
                if tr:
                    out["loop"] = {"name": x["name"], "fps": x["fps"], "frames": x["frames"], "duration": round(x["length"], 4), "loop": True, "tracks": tr}
                continue
            ctrl = c.read().m_Controller
            if not ctrl.m_PathID:
                continue
            crc = {zlib.crc32((r or "").encode()): n for _, n, r in self.rutas(go, None)}
            for cp in ctrl.deref().read().m_AnimationClips:
                o = cp.deref()
                nombre, tt = o.peek_name(), o.read_typetree()
                if nombre in out:
                    continue
                mc = tt["m_MuscleClip"]
                ini, fin = mc["m_StartTime"], mc["m_StopTime"]
                nf = max(2, int(round((fin - ini) * FPS)) + 1)
                vals, gbs = bake_clip(tt, np.linspace(ini, fin, nf))
                tr = []
                for bnd, k, n in bindings_layout(gbs):
                    if bnd.get("classID", bnd.get("typeID")) != 4 or bnd["path"] not in crc or bnd["attribute"] not in (1, 2, 3):
                        continue
                    v, t = vals[k:k + n].T, {"node": crc[bnd["path"]], "kind": " trs"[bnd["attribute"]]}
                    if t["kind"] == "t":
                        v = v * [1, 1, -1]
                    elif t["kind"] == "r":
                        v = v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9) * [-1, -1, 1, 1]
                        for q in range(1, nf):   # signo continuo para interpolar
                            if v[q] @ v[q - 1] < 0:
                                v[q] = -v[q]
                    if np.ptp(v, axis=0).max() < 1e-5:
                        t["const"] = redondo(v[0], 6)
                    else:
                        t["off"] = self.b.add(v, "<f4")
                    tr.append(t)
                out[nombre] = {"fps": FPS, "frames": nf, "duration": round(float(fin - ini), 4), "loop": bool(mc.get("m_LoopTime")), "tracks": tr}
        return out

    def rutas(self, go, rel):
        """(path_id del GameObject, nodo, ruta relativa) de go y sus descendientes ya numerados."""
        n = self.por_go.get(go.object_reader.path_id)
        if n is None:
            return
        yield go.object_reader.path_id, n, rel
        for ch in children(go):
            yield from self.rutas(ch, ch.m_Name if rel is None else f"{rel}/{ch.m_Name}")

    def podar(self, clips):
        """Quita los nodos que no llevan mallas, huesos, brillos ni pistas, ni ascendientes de alguno."""
        usados = {m["node"] for m in self.mallas} | {n for m in self.mallas for n in m.get("bones", [])} | {g["node"] for g in self.d["glows"]} | {0}
        usados |= {t["node"] for c in clips.values() for t in c["tracks"]}
        usados |= {x["node"] for x in [*self.d["weapon"], *sum(self.d["thrusters"].values(), [])] if "node" in x}
        for i in range(len(self.nodos) - 1, 0, -1):
            if i in usados:
                usados.add(self.nodos[i]["parent"])
        nuevo = {v: k for k, v in enumerate(sorted(usados))}
        self.nodos = [n | {"parent": nuevo.get(n["parent"], -1)} for i, n in enumerate(self.nodos) if i in usados]
        for x in [*self.mallas, *self.d["glows"], *self.d["weapon"], *sum(self.d["thrusters"].values(), []), *(t for c in clips.values() for t in c["tracks"])]:
            if "node" in x:
                x["node"] = nuevo[x["node"]]
        for m in self.mallas:
            if "bones" in m:
                m["bones"] = [nuevo[n] for n in m["bones"]]

    def salida(self):
        clips = self.clips()
        self.podar(clips)
        p = np.concatenate(self.caja) * [1, 1, -1]
        lo, hi = p.min(0), p.max(0)
        centro = (lo + hi) / 2
        medidas = {"center": redondo(centro), "size": redondo(hi - lo), "radius": round(float(np.linalg.norm(p - centro, axis=1).max()), 5)}
        d = {"nodes": self.nodos, "meshes": self.mallas, "materials": self.materiales, "bounds": medidas, **{k: v for k, v in self.d.items() if v}}
        if clips:
            d["clips"] = clips
        return d, medidas


def main():
    solo = [a for a in sys.argv[1:] if not a.startswith("--")]
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)
    env = UnityPy.load(rutas.DATA_DIR)
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    cont = {}
    for item in rm["m_Container"]:
        path, ptr = (item[0], item[1]) if isinstance(item, (list, tuple)) else (item["first"], item["second"])
        cont[path.lower()] = ptr["m_PathID"]
    res = next(a for a in env.assets if a.name.endswith("resources.assets") and not a.name.startswith("shared"))
    prefabs = sorted(p for p in cont if p.startswith(RAIZ) and p.count("/") == 4 and p.split("/")[3] != "test" and (not solo or p.split("/")[3] in solo))
    b, tx, vistas, razas, indice = Unico(), Texturas(), {}, {}, {}
    for o in env.objects:
        if o.type.name == "Texture2D":
            tx.repuestos |= {m: o for m, t in SIN_COLOR.items() if t == o.peek_name()}
    for i, p in enumerate(prefabs):
        rutas.avance(i, len(prefabs))
        raza, nombre = p.split("/")[3:]
        d, medidas = Modelo(res.objects[cont[p]].read(), b, tx, bool(GRANDES.search(nombre)), vistas).salida()
        razas.setdefault(raza, {})[nombre] = d
        tris = sum(s["count"] for m in d["meshes"] for s in m["submeshes"]) // 3
        indice[nombre] = {"file": raza + ".json", **medidas, "triangles": tris}
        print(f"{nombre}: {len(d['nodes'])} nodos, {len(d['meshes'])} mallas, {tris} triángulos, {', '.join(m['kind'] for m in d['materials'])}"
              + (f", clips {' '.join(d['clips'])}" if "clips" in d else ""), flush=True)
    # Lo que comparten todos: la textura de daño y el cielo que reflejan los cascos en la batalla (Lights_Set_1 de los escenarios)
    comun = {}
    for o in env.objects:
        if o.type.name == "Texture2D" and o.peek_name() == "Damage_Texture_1_D" and "damage" not in comun:
            comun["damage"] = tx.con_alfa(o, 512)
        elif o.type.name == "Cubemap" and o.peek_name() in ("Studio_CubeMap", "Studio_CubeMap_Blur") and o.peek_name() not in tx.cubos:
            tx.cubo(o)
    for raza, modelos in razas.items():
        with open(os.path.join(OUT, raza + ".json"), "w") as f:
            json.dump(modelos, f, separators=(",", ":"))
    with open(os.path.join(OUT, "modelos.bin"), "wb") as f:
        f.write(b.buf)
    with open(os.path.join(OUT, "indice.json"), "w") as f:
        json.dump({"fallback": "human", "common": comun, "cubes": tx.cubos, "sky": "Studio_CubeMap_Blur", "models": indice}, f, separators=(",", ":"))
    rutas.avance(len(prefabs), len(prefabs))
    peso = sum(os.path.getsize(os.path.join(c, f)) for c, _, fs in os.walk(OUT) for f in fs)
    print(f"listo: {len(indice)} modelos de {len(razas)} grupos, {len(b.buf) / 1e6:.0f} MB de mallas, {peso / 1e6:.0f} MB en total")


if __name__ == "__main__":
    main()
