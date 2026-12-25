#!/usr/bin/env python3
"""
Todo lo de la batalla táctica que no es una nave: armas, explosiones, escudos, campo de batalla, íconos y números.
Salida en <datos>/extracted/tactico/:
  - fx.json: el manifiesto que guía al que dibuja (armas, efectos, materiales, escenarios, cámara, posproceso, audio…).
  - fx/: texturas de los efectos, y modelos.json + modelos.bin con sus mallas;
  - escena/: modelos.json + modelos.bin + tex/ de cada escenario (estrella), los asteroides, y cielo.jpg;
  - hud/: marcas del suelo, íconos de naves del zoom lejano, cursores y los mapas de bits útiles de los SWF tácticos;
  - audio/: las frases del narrador para el fin de la batalla (lo demás ya lo saca extraer_audio.py).
De Unity 5.2 (mano izquierda) a la derecha de SceneKit invirtiendo Z, como los demás. Las partículas no se simulan aquí: van
los pocos valores que definen su aspecto. Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_tactico_fx.py
"""
import json
import math
import os
import re
import shutil
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from PIL import Image  # noqa: E402
import extraer_objetos_sistema  # noqa: E402  (deja `malla` con el Quad de Unity)
import extraer_colonizacion  # noqa: E402
from extraer_asalto import Unico  # noqa: E402
from extraer_audio import contenedor_audio, extraer_clips, tablas_de_claves  # noqa: E402
from extraer_gnn import Raw, mono, parse_yaml  # noqa: E402
from extraer_personajes import children, comp, comps, q4, qmul, qrot, rh_pos, rh_quat, transform, v3  # noqa: E402
from extraer_swf import bitmap, leer_swf  # noqa: E402
from extraer_victoria import reducir, rgba  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "tactico")
TACTICO = "contentprefabs/tactical/"
QUAD, ESFERA = 10210, 10207   # mallas de «unity default resources», que no viene en la instalación: se arman iguales
LADO_FX, LADO_ESCENA = 512, 1024
MUESTRAS = 12   # puntos de cada curva


# ---------- lectura ----------

class Datos:
    def __init__(self):
        self.env = UnityPy.load(rutas.DATA_DIR)
        self.assets = {a.name: a for a in self.env.assets}
        self.scripts = {(a.name, o.path_id): o.read().m_ClassName for a in self.env.assets for o in a.objects.values()
                        if o.type.name == "MonoScript"}
        rm = next(o for o in self.env.objects if o.type.name == "ResourceManager")
        self.cont = {r: self.seguir(rm, (p["m_FileID"], p["m_PathID"])) for r, p in rm.read_typetree()["m_Container"]}

    def seguir(self, o, ptr):
        """Objeto al que apunta un PPtr (archivo, id) guardado en `o`; None si es nulo."""
        if not ptr[1]:
            return None
        a = o.assets_file
        nombre = a.name if ptr[0] == 0 else os.path.basename(a.externals[ptr[0] - 1].path)
        return self.assets[nombre].objects[ptr[1]] if nombre in self.assets else None

    def clase(self, o):
        s = struct.unpack_from("<iq", o.get_raw_data(), 16)
        a = o.assets_file
        return self.scripts.get((a.name if s[0] == 0 else os.path.basename(a.externals[s[0] - 1].path), s[1]))

    def go(self, o):
        """El GameObject de un puntero, sea directo o a uno de sus componentes."""
        if o is None or o.type.name == "GameObject":
            return o
        return self.seguir(o, struct.unpack_from("<iq", o.get_raw_data(), 0))

    def prefab(self, ruta):
        return self.cont[ruta].read()

    def buscar(self, archivo, clase):
        return next(o for o in self.assets[archivo].objects.values() if o.type.name == "MonoBehaviour" and self.clase(o) == clase)

    def componente(self, go, sufijo):
        """El MonoBehaviour cuya clase termina en `sufijo`."""
        return next((c for c in comps(go) if c.type.name == "MonoBehaviour" and (self.clase(c) or "").endswith(sufijo)), None)


def r4(x):
    """Cuatro cifras significativas: basta para dibujar y deja chico el JSON."""
    x = float(f"{x:.4g}")
    return int(x) if x == int(x) and abs(x) < 1e9 else x


def leer(o, esquema):
    """MonoBehaviour sin typetree según «campo:tipo …»: f i b s p(untero) c(olor) v2…v6 k(curva) [lista] {a=f;b=v3}."""
    x = Raw(o)

    def uno(t):
        if t[0] == "[":
            return [uno(t[1:-1]) for _ in range(x.i32())]
        if t[0] == "{":
            return {k.split("=")[0]: uno(k.split("=")[1]) for k in t[1:-1].split(";")}
        if t[0] == "v":
            return [r4(x.f32()) for _ in range(int(t[1]))]
        if t == "c":
            return [r4(v) for v in x.color()]
        if t == "k":
            claves = [[x.f32() for _ in range(4)] for _ in range(x.i32())]
            x.i32(), x.i32()
            return claves
        return r4(x.f32()) if t == "f" else {"i": x.i32, "b": x.boolean, "s": x.string, "p": x.pptr}[t]()
    d = {}
    for campo in esquema.split():
        nombre, tipo = campo.split(":", 1)
        d[nombre] = uno(tipo)
    return d


# ---------- curvas ----------

def hermite(claves, t):
    """AnimationCurve de Unity (tiempo, valor, pendiente de entrada y de salida) en los tiempos t."""
    out = np.empty(len(t))
    for i, x in enumerate(t):
        j = next((n for n, c in enumerate(claves) if c[0] > x), len(claves))
        if j == 0 or j == len(claves):
            out[i] = claves[0 if j == 0 else -1][1]
            continue
        a, b = claves[j - 1], claves[j]
        d = b[0] - a[0]
        u = (x - a[0]) / d
        if not math.isfinite(a[3]) or not math.isfinite(b[2]):   # tangente infinita: escalón
            out[i] = a[1]
            continue
        out[i] = ((2 * u**3 - 3 * u**2 + 1) * a[1] + (u**3 - 2 * u**2 + u) * d * a[3]
                  + (3 * u**2 - 2 * u**3) * b[1] + (u**3 - u**2) * d * b[2])
    return out


def muestras(claves, k=1.0, hasta=1.0):
    v = [r4(x * k) for x in hermite(claves, np.linspace(0, hasta, MUESTRAS))] if claves else [0]
    return v[0] if max(v) == min(v) else v


def mm(m, k=1.0):
    """MinMaxCurve: un número, {"r":[mín,máx]} al azar, {"c":[…]} a lo largo del tiempo o {"c":…,"d":…} al azar entre dos curvas."""
    est, k = m["minMaxState"], k * m["scalar"]
    if est == 0:
        return r4(k)
    a, b = (muestras([(q["time"], q["value"], q["inSlope"], q["outSlope"]) for q in m[n]["m_Curve"]], k) for n in ("maxCurve", "minCurve"))
    if est == 1:
        return {"c": a} if isinstance(a, list) else a
    if a == b:
        return {"c": a} if isinstance(a, list) else a
    if isinstance(a, list) or isinstance(b, list):
        return {"c": a if isinstance(a, list) else [a] * MUESTRAS, "d": b if isinstance(b, list) else [b] * MUESTRAS}
    return {"r": sorted([b, a])}


def color(v):
    return [r4(x) for x in rgba(v)]


def degradado(g):
    """Gradient: claves de color [t,r,g,b] y de alfa [t,a]."""
    return {"rgb": [[r4(g[f"ctime{i}"] / 65535)] + color(g[f"key{i}"])[:3] for i in range(g["m_NumColorKeys"])],
            "a": [[r4(g[f"atime{i}"] / 65535), color(g[f"key{i}"])[3]] for i in range(g["m_NumAlphaKeys"])]}


def mm_color(g):
    """MinMaxGradient: [r,g,b,a], un degradado, o {"r":[uno,otro]} al azar entre los dos."""
    est = g["minMaxState"]
    if est == 0:
        return color(g["maxColor"])
    if est == 1:
        return degradado(g["maxGradient"])
    return {"r": [color(g["minColor"]), color(g["maxColor"])] if est == 2 else [degradado(g["minGradient"]), degradado(g["maxGradient"])]}


# ---------- texturas y materiales ----------

class Materiales:
    """Materiales de una carpeta de salida: qué mezcla usa cada shader, su color y sus texturas ya preparadas."""

    def __init__(self, sub, lado):
        self.sub, self.lado, self.vistos, self.nombres, self.por_nombre, self.tex = sub, lado, {}, {}, {}, {}
        os.makedirs(os.path.join(OUT, sub), exist_ok=True)

    def textura(self, o, modo, lado=None):
        """modo: rgba (PNG tal cual), add (color ya multiplicado por el alfa, JPG), rgb (sin alfa), n (normal)."""
        k = (o.assets_file.name, o.path_id, modo)
        if k in self.tex:
            return self.tex[k]
        t = o.read()
        img = reducir(t.image.convert("RGBA"), lado or self.lado)
        a = np.asarray(img, dtype=np.float32) / 255
        if modo == "rgba" and a[..., 3].min() > 0.995:
            modo = "rgb"
        if modo == "add":
            a = a[..., :3] * a[..., 3:]
        elif modo == "n":   # DXT5nm: X en el alfa e Y en el verde
            x, y = (a[..., 3], a[..., 1]) if a[..., 3].std() > 0.02 else (a[..., 0], a[..., 1])
            x, y = x * 2 - 1, y * 2 - 1
            a = (np.stack([x, y, np.sqrt(np.clip(1 - x * x - y * y, 0, 1))], -1) + 1) / 2
        elif modo == "rgb":
            a = a[..., :3]
        nombre = re.sub(r"[^\w.-]+", "_", t.m_Name) + {"add": "", "rgba": "", "rgb": "_rgb", "n": "_n"}[modo]
        png = modo == "rgba" or max(img.size) <= 128   # en las chicas el ruido del JPG se nota y no se ahorra nada
        nombre += ".png" if png else ".jpg"
        if self.nombres.setdefault(nombre, k) != k:
            nombre = f"{o.path_id & 0xFFFFFF:x}_{nombre}"
            self.nombres[nombre] = k
        img = Image.fromarray((a * 255 + 0.5).astype(np.uint8), "RGBA" if modo == "rgba" else "RGB")
        destino = os.path.join(OUT, self.sub, nombre)
        if png:
            img.save(destino, optimize=True)
        else:
            img.save(destino, quality=90, subsampling=0)
        self.tex[k] = nombre
        return nombre

    def leer(self, mp):
        """Nombre del material en self.por_nombre, o None si no se dibuja."""
        o = mp.deref()
        k = (o.assets_file.name, o.path_id)
        if k not in self.vistos:
            d = self._leer(o)
            nombre = d["name"]
            if nombre in self.por_nombre:   # el juego repite nombres
                nombre = f"{nombre}#{o.path_id & 0xFFFFFF:x}"
            d["name"] = nombre
            self.por_nombre[nombre] = d
            self.vistos[k] = nombre
        return self.vistos[k]

    def _leer(self, o):
        m, tt = o.read(), o.read_typetree()
        nom = lambda x: x if isinstance(x, str) else getattr(x, "name", None) or x["name"]   # noqa: E731
        f = {nom(a): b for a, b in tt["m_SavedProperties"]["m_Floats"]}
        c = {nom(a): [b["r"], b["g"], b["b"], b["a"]] for a, b in tt["m_SavedProperties"]["m_Colors"]}
        tex = {nom(a): b for a, b in m.m_SavedProperties.m_TexEnvs if b.m_Texture and b.m_Texture.m_PathID}
        s = m.m_Shader.deref().read().m_Script
        s = s.decode("utf-8", "replace") if isinstance(s, (bytes, bytearray)) else s
        shader = re.search(r'Shader\s+"([^"]+)"', s).group(1)
        q = re.search(r'"QUEUE"\s*=\s*"\s*(\w+)\s*([+-]\s*\d+)?', s)
        cola = {"Background": 1000, "Geometry": 2000, "AlphaTest": 2450, "Transparent": 3000, "Overlay": 4000}[q.group(1)] \
            + int((q.group(2) or "0").replace(" ", "")) if q else 2000
        cola = tt["m_CustomRenderQueue"] if tt.get("m_CustomRenderQueue", -1) >= 0 else cola
        d = {"name": m.m_Name, "shader": shader, "queue": cola}

        def poner(clave, prop, modo, lado=None):
            if prop not in tex:
                return
            t = tex[prop].m_Texture.deref()
            d[clave] = self.textura(t, modo, lado)
            e = tex[prop]
            st = [r4(v) for v in (e.m_Scale.x, e.m_Scale.y, e.m_Offset.x, e.m_Offset.y)]
            if st != [1, 1, 0, 0]:
                d[clave + "ST"] = st
            if t.read_typetree()["m_TextureSettings"]["m_WrapMode"] == 1:
                d[clave + "Clamp"] = 1

        tinte = [r4(2 * v) for v in c.get("_TintColor", [0.5] * 4)]   # el shader siempre hace 2 · vértice · tinte · textura
        mezcla = re.search(r"Blend (\w+) (\w+)", s)
        mezcla = mezcla.groups() if mezcla else None
        if "Wave Distortion" in shader:
            d.update(kind="distort", bump=r4(f["_BumpAmt"]))
            poner("normal", "_BumpMap", "n", 256)
            poner("diffuse", "_MainTex", "rgba", 256)
        elif shader == "Moo/Tactical Lasers":
            d.update(kind="laser", tint=[r4(v) for v in c["_TintColor"]], factor=r4(f["_Factor"]), speed=[r4(f["_Speed"]), r4(f["_Speed2"])])
            poner("diffuse", "_MainTex", "rgba")
        elif shader == "Moo/Tactical Long Beams":
            d.update(kind="beam", tint=[r4(v) for v in c["_TintColor"]], second=[r4(v) for v in c["_SecondLayerColor"]], factor=r4(f["_Factor"]),
                     speed=[r4(f[n]) for n in ("_Speed", "_Speed2", "_DistortSpeed", "_DistortFactor")])
            poner("diffuse", "_MainTex", "rgba")
            poner("distort", "_Distort", "rgb", 256)
        elif shader == "Moo/Galaxy Black Hole":
            d.update(kind="funnel", tint=[r4(v) for v in c["_TintColor"]], factor=r4(f["_Factor"]),
                     speed=[r4(f[n]) for n in ("_Speed", "_YSpeed", "_DistortSpeed")])
            poner("diffuse", "_MainTex", "rgb")
            poner("distort", "_Distort", "rgb", 256)
        elif "Shields" in shader:
            d.update(kind="shield", color=[r4(v) for v in c["_Color"]], rim=[r4(v) for v in c["_RimColor"]],
                     **{k: r4(f[n]) for k, n in (("rimPower", "_RimPower"), ("rimIntensity", "_RimIntensity"),
                                                 ("intensity", "_ShieldIntensity"), ("speed", "_ShieldSpeed")) if n in f})
            poner("diffuse", "_MainTex", "rgb")
            poner("mask", "_ShieldMask", "rgb", 256)
            poner("impact", "_ImpactMap", "rgb", 256)
        elif shader.startswith(("Legacy Shaders/", "Moo/Marmoset", "Moo/Self Illum")) or shader == "Standard":
            d.update(kind="lit", color=[r4(v) for v in c.get("_Color", [1] * 4)[:3]])
            if "Specular" in shader:
                d.update(spec=[r4(v) for v in c["_SpecColor"][:3]], shininess=r4(f["_Shininess"]))
            poner("diffuse", "_MainTex", "rgb")
            poner("normal", "_BumpMap", "n")
            poner("illum", "_Illum", "rgb")
            if "_EmissionIntensity" in f and "Rim" in shader:   # misiles: brillo propio y borde
                d["illumColor"] = [r4(v * f["_EmissionIntensity"]) for v in c["_EmissionColor"][:3]]
                d["rim"] = [r4(v * f["_RimIntensity"]) for v in c["_RimColor"][:3]] + [r4(f["_RimPower"])]
            if "_LightMap" in tex and "Lightmapped" in shader:   # gris parejo: albedo que brilla solo, sin las luces
                gris = tex["_LightMap"].m_Texture.deref().read().image.convert("RGB").getpixel((0, 0))
                d["emission"] = r4(gris[0] / 255)
        elif shader == "Unlit/Transparent":
            d.update(kind="alpha", tint=[1, 1, 1, 1])
            poner("diffuse", "_MainTex", "rgba")
        elif mezcla == ("SrcAlpha", "One"):
            k = f.get("_AddFactor", 1) if "_AddFactor" in s else 1
            d.update(kind="add", tint=[r4(v * k) for v in tinte])
            poner("diffuse", "_MainTex", "add")
        elif mezcla == ("SrcAlpha", "OneMinusSrcAlpha"):
            d.update(kind="alpha", tint=tinte)
            poner("diffuse", "_MainTex", "rgba")
            if "Sandwitch" in shader:   # se apaga al verla de canto: alfa · |normal · vista|^exp
                d["facing"] = r4(f["_Exp"])
            if "Mask" in shader:
                poner("mask", "_MaskTex", "rgb", 256)
                d["maskSpeed"] = [r4(v) for v in c["_Offset"][:2]]
        elif mezcla == ("One", "OneMinusSrcAlpha"):
            premul = "Premultiply" in shader
            d.update(kind="premul" if premul else "addmul", tint=[1, 1, 1, 1] if premul else tinte)
            poner("diffuse", "_MainTex", "rgba")
        elif mezcla and mezcla[0] in ("DstColor", "Zero"):
            d["kind"] = "multiply"
            poner("diffuse", "_MainTex", "rgba")
        else:
            raise ValueError(f"shader sin leer: {shader} {mezcla} ({m.m_Name})")
        return d


# ---------- efectos ----------

class Efectos:
    """Árboles de partículas, líneas, estelas y mallas, cada uno una vez y por nombre."""

    def __init__(self, datos):
        self.d, self.mats, self.b = datos, Materiales("fx", LADO_FX), Unico()
        self.efectos, self.vistos, self.mallas, self.mallas_vistas = {}, {}, {}, {}

    def nombre(self, o):
        """Exporta el efecto (GameObject o componente suyo) y devuelve su nombre; None si el puntero es nulo."""
        o = self.d.go(o)
        if o is None:
            return None
        k = (o.assets_file.name, o.path_id)
        if k not in self.vistos:
            n = o.peek_name()
            if n in self.efectos:
                n = f"{n}#{o.path_id & 0xFFFFFF:x}"
            self.vistos[k] = n
            self.efectos[n] = None
            self.efectos[n] = self._efecto(o.read())
        return self.vistos[k]

    def malla(self, mesh_o, pid):
        if mesh_o is None and pid not in (QUAD, ESFERA):
            raise ValueError(f"malla integrada de Unity sin armar: {pid}")
        k = pid if mesh_o is None else (mesh_o.assets_file.name, mesh_o.path_id)
        if k in self.mallas_vistas:
            return self.mallas_vistas[k]
        if mesh_o is None and pid == ESFERA:   # radio 0,5
            nombre, col, n = "Sphere", None, 24
            nor = np.array([[math.sin(b) * math.cos(a), math.cos(b), math.sin(b) * math.sin(a)] for b in np.linspace(0, math.pi, n // 2 + 1)
                            for a in np.linspace(0, 2 * math.pi, n + 1)])
            pos, uv = nor / 2, [[a / n, 1 - b / (n // 2)] for b in range(n // 2 + 1) for a in range(n + 1)]
            tri = [np.array([q + x for b in range(n // 2) for a in range(n) for q in [b * (n + 1) + a] for x in (0, 1, n + 1, 1, n + 2, n + 1)])]
        elif mesh_o is None:
            nombre, col = "Quad", None
            pos, nor = [[-.5, -.5, 0], [.5, -.5, 0], [.5, .5, 0], [-.5, .5, 0]], [[0, 0, 1]] * 4
            uv, tri = [[0, 0], [1, 0], [1, 1], [0, 1]], [np.array([0, 1, 2, 0, 2, 3])]
        else:
            from UnityPy.helpers.MeshHelper import MeshHandler
            m = mesh_o.read()
            h = MeshHandler(m)
            h.process()
            nombre, n = m.m_Name, h.m_VertexCount
            pos = np.array(h.m_Vertices, np.float32).reshape(n, 3) * [1, 1, -1]
            nor = np.array(h.m_Normals, np.float32).reshape(n, -1)[:, :3] * [1, 1, -1] if h.m_Normals else None
            uv = np.array(h.m_UV0, np.float32).reshape(n, -1)[:, :2] if h.m_UV0 else None
            col = np.array(h.m_Colors, np.float32).reshape(n, -1)[:, :4] if h.m_Colors else None
            if col is not None and col.max() > 1.5:
                col = col / 255
            tri = [np.array(t, np.uint32).reshape(-1, 3)[:, [0, 2, 1]].ravel() for t in h.get_triangles()]
        if nombre in self.mallas:
            nombre = f"{nombre}#{pid & 0xFFFFFF:x}"
        add = lambda a: None if a is None else self.b.add(a, "<f4")   # noqa: E731
        self.mallas[nombre] = {
            "nodes": [{"name": nombre, "parent": -1, "t": [0, 0, 0], "r": [0, 0, 0, 1], "s": [1, 1, 1], "rot": None}],
            "meshes": [{"name": nombre, "node": 0, "vertexCount": len(pos), "positions": add(pos), "normals": add(nor), "uv": add(uv),
                        "colors": add(col), "submeshes": [{"indices": self.b.add(t, "<u4"), "count": len(t), "material": i}
                                                          for i, t in enumerate(tri)]}], "materials": []}
        self.mallas_vistas[k] = nombre
        return nombre

    def _malla_de(self, o, ptr):
        """Malla de un PPtr de `o`; las integradas de Unity no vienen en la instalación."""
        return self.malla(self.d.seguir(o, ptr), ptr[1])

    def _material(self, ro):
        ms = ro.read().m_Materials
        return self.mats.leer(ms[0]) if ms and ms[0].m_PathID else None

    def _particulas(self, p, r, sub):
        t = p.read_typetree()
        e, ini, forma = t["EmissionModule"], t["InitialModule"], t["ShapeModule"]
        rt = r.read_typetree()
        if not rt["m_Enabled"] or not (e["enabled"] or sub):
            return None
        mat = self._material(r)
        if mat is None:
            return None
        grados = 180 / math.pi
        ps = {"mat": mat, "dur": r4(t["lengthInSec"]), "life": mm(ini["startLifetime"]), "speed": mm(ini["startSpeed"]),
              "size": mm(ini["startSize"]), "color": mm_color(ini["startColor"]), "max": ini["maxNumParticles"]}
        opcional = {"delay": r4(t["startDelay"]), "loop": int(t["looping"]), "prewarm": int(t["prewarm"] and t["looping"]),
                    "world": int(not t["moveWithTransform"]), "rot": mm(ini["startRotation"], grados), "gravity": r4(ini["gravityModifier"])}
        if e["enabled"]:
            opcional["rate"] = mm(e["rate"])
            opcional["bursts"] = [[r4(e[f"time{i}"]), e[f"cnt{i}"]] for i in range(e["m_BurstCount"])]
        ps.update({k: v for k, v in opcional.items() if v})
        if forma["enabled"]:
            tipo = {0: "sphere", 1: "sphereShell", 2: "hemisphere", 3: "hemisphereShell", 4: "cone", 5: "box", 6: "mesh", 7: "coneShell",
                    8: "coneVolume", 9: "coneVolumeShell", 10: "circle", 11: "circleEdge", 12: "edge"}[forma["type"]]
            ps["shape"] = {"type": tipo}
            for k in {"cone": ("radius", "angle"), "coneShell": ("radius", "angle"), "coneVolume": ("radius", "angle", "length"),
                      "coneVolumeShell": ("radius", "angle", "length"), "box": ("boxX", "boxY", "boxZ"),
                      "mesh": ()}.get(tipo, ("radius",)):
                ps["shape"][k] = r4(forma[k])
            if tipo == "mesh":
                ps["shape"]["mesh"] = self._malla_de(p, (forma["m_Mesh"]["m_FileID"], forma["m_Mesh"]["m_PathID"]))
        if t["SizeModule"]["enabled"]:
            ps["sizeLife"] = mm(t["SizeModule"]["curve"])
        if t["ColorModule"]["enabled"]:
            ps["colorLife"] = mm_color(t["ColorModule"]["gradient"])
        if t["RotationModule"]["enabled"]:
            ps["spin"] = mm(t["RotationModule"]["curve"], grados)
        for modulo, clave in (("VelocityModule", "vel"), ("ForceModule", "force")):
            q = t[modulo]
            if q["enabled"]:
                ps[clave] = [mm(q["x"]), mm(q["y"]), mm(q["z"], -1)]
                if q["inWorldSpace"]:
                    ps[clave + "World"] = 1
        q = t["ClampVelocityModule"]
        if q["enabled"]:
            ps["limit"] = [mm(q["magnitude"]), r4(q["dampen"])] if not q["separateAxis"] else [mm(q["x"]), r4(q["dampen"])]
        q = t["UVModule"]
        if q["enabled"]:   # cuadros de una hoja, en orden, a lo largo de la vida
            ps["sheet"] = [q["tilesX"], q["tilesY"], r4(q["cycles"])]
        modo = rt["m_RenderMode"]
        if modo:
            ps["render"] = {1: "stretch", 2: "horizontal", 3: "vertical", 4: "mesh"}[modo]
        if modo == 1:
            ps["stretch"] = [r4(rt["m_LengthScale"]), r4(rt["m_VelocityScale"])]
        if modo == 4:
            ps["mesh"] = self._malla_de(r, (rt["m_Mesh"]["m_FileID"], rt["m_Mesh"]["m_PathID"]))
        ps["maxScreen"] = r4(rt["m_MaxParticleSize"])
        if rt["m_SortingOrder"]:
            ps["order"] = rt["m_SortingOrder"]
        return ps

    def _efecto(self, raiz):
        nodos, por_go, sistemas, subs, escalas = [], {}, {}, {}, []

        def ids_de_sub(go):
            p = comp(go, "ParticleSystem")
            if p is not None:
                t = p.read_typetree()["SubModule"]
                if t["enabled"]:
                    for k, v in t.items():
                        if k.startswith("subEmitter") and v["m_PathID"]:
                            subs[v["m_PathID"]] = (p.path_id, "birth" if "Birth" in k else "death" if "Death" in k else "collision")
            for ch in children(go):
                ids_de_sub(ch)

        def andar(go, padre, tr=None):
            if padre >= 0 and not go.m_IsActive:
                return
            tr = transform(go)
            i = len(nodos)
            n = {"name": go.m_Name, "parent": padre, "t": [r4(x) for x in rh_pos(v3(tr.m_LocalPosition))],
                 "r": [r4(x) for x in rh_quat(q4(tr.m_LocalRotation))], "s": [r4(x) for x in v3(tr.m_LocalScale)]}
            nodos.append(n)
            for c in comps(go):
                tipo = c.type.name
                if tipo == "ParticleSystem":
                    ps = self._particulas(c, comp(go, "ParticleSystemRenderer"), c.path_id in subs)
                    if ps:
                        n["ps"] = ps
                        sistemas[c.path_id] = i
                elif tipo in ("LineRenderer", "TrailRenderer"):
                    t = c.read_typetree()
                    mat = self._material(c)
                    if not t["m_Enabled"] or mat is None:
                        continue
                    if tipo == "LineRenderer":
                        q = t["m_Parameters"]
                        n["line"] = {"mat": mat, "w": [r4(q["startWidth"]), r4(q["endWidth"])],
                                     "color": [color(q["m_StartColor"]), color(q["m_EndColor"])],
                                     "points": [[r4(x) for x in rh_pos(v3(p))] for p in t["m_Positions"]], "world": int(t["m_UseWorldSpace"])}
                    else:
                        n["trail"] = {"mat": mat, "w": [r4(t["m_StartWidth"]), r4(t["m_EndWidth"])], "time": r4(t["m_Time"]),
                                      "colors": [color(t["m_Colors"][f"m_Color[{k}]"]) for k in range(5)], "minDist": r4(t["m_MinVertexDistance"])}
                elif tipo == "MeshRenderer":
                    mf = comp(go, "MeshFilter")
                    mat = self._material(c)
                    p = mf.read_typetree()["m_Mesh"] if mf is not None else None
                    if c.read_typetree()["m_Enabled"] and mat and p and p["m_PathID"]:
                        n["mesh"], n["mat"] = self._malla_de(mf, (p["m_FileID"], p["m_PathID"])), mat
                elif tipo == "Light" and c.read_typetree()["m_Enabled"]:
                    t = c.read_typetree()
                    n["light"] = {"type": ["spot", "directional", "point"][t["m_Type"]], "color": [r4(t["m_Color"][k]) for k in "rgb"],
                                  "intensity": r4(t["m_Intensity"]), "range": r4(t["m_Range"])}
                elif tipo == "MonoBehaviour":
                    clase = self.d.clase(c)
                    if clase == "MaterialFade":
                        q = leer(c, "sub:i prop:s de:f a:f speed:f delay:f")
                        n.setdefault("fade", []).append({"prop": q["prop"], "from": q["de"], "to": q["a"], "speed": q["speed"], "delay": q["delay"]})
                    elif clase == "MaterialFaderCurve":
                        q = leer(c, "sub:i prop:s curva:k time:f delay:f")
                        n.setdefault("fade", []).append({"prop": q["prop"], "curve": muestras(q["curva"]), "time": q["time"], "delay": q["delay"]})
                    elif clase == "LightFade":   # la luz nace apagada y sigue esta curva
                        q = leer(c, "k:f delay:f curva:k")
                        fin = q["curva"][-1][0]
                        n["light"].update(curve=muestras([[a, b * q["k"], e * q["k"], s * q["k"]] for a, b, e, s in q["curva"]], hasta=fin),
                                          time=r4(fin), delay=q["delay"])
                    elif clase == "AutoRotate":
                        n["rot"] = leer(c, "a:b v:v3")["v"]
                    elif clase == "ParticleScaler":
                        q = leer(c, "ps:[p] vivo:b k:f azar:f lim:b hereda:b")
                        escalas.append((n, q))
            for ch in children(go):
                andar(ch, i)

        ids_de_sub(raiz)
        andar(raiz, -1)
        for n, q in escalas:
            de = sorted({sistemas[p[1]] for p in q["ps"] if p[1] in sistemas})
            if de:
                n["scaler"] = {"k": q["k"], "nodes": de, **({"rnd": q["azar"]} if q["azar"] else {}), **({} if q["hereda"] else {"local": 1})}
        for hijo, (padre, cuando) in subs.items():
            if hijo in sistemas and padre in sistemas:
                nodos[sistemas[hijo]]["ps"]["sub"] = {"of": sistemas[padre], "at": cuando}
        # Fuera los nodos que no dibujan nada ni sostienen a otro
        util = set()
        for i, n in enumerate(nodos):
            if i == 0 or any(k in n for k in ("ps", "line", "trail", "mesh", "light")):
                while i >= 0 and i not in util:
                    util.add(i)
                    i = nodos[i]["parent"]
        nuevo = {v: k for k, v in enumerate(sorted(util))}
        for n in nodos:
            n["parent"] = nuevo.get(n["parent"], -1)
            if "scaler" in n:
                n["scaler"]["nodes"] = [nuevo[x] for x in n["scaler"]["nodes"]]
            if "sub" in n.get("ps", {}):
                n["ps"]["sub"]["of"] = nuevo[n["ps"]["sub"]["of"]]
        d = {"nodes": [nodos[i] for i in sorted(util)]}
        paso = self.d.componente(raiz, "WeaponEffectStep")
        if paso is not None:
            q = leer(paso, "ttl:f sound:s")
            d["ttl"] = q["ttl"]
            if q["sound"]:
                d["sound"] = q["sound"]
        # El nodo raíz de un efecto se coloca al crearlo: su posición en el prefab no cuenta
        d["nodes"][0]["t"] = [0, 0, 0]
        return d


# ---------- armas ----------

OBJ = "demora:f destroy:p a:v3 b:v4 c:i d:b monstruo:b e:p f:p"
RANURAS = ("warmup", "warmupHM", "flash", "flashHM", "travel", "travelHM", "hull", "hullHM", "shield", "destroyed")
PROY = OBJ + "".join(f" {r}:p" for r in RANURAS) + " enveloping:p envelop:p impactTime:f estado:i"
# El zigzag de los misiles («_2») viene en cero en todos: van derechos
RUIDO = "[{frequency=v2;min=v3;max=v3}]"
PROPIO = {"TacticalBeamVisual": "fadeTime:f flashConstant:p width:k widthHM:k",
          "TacticalLaserVisual": "uvScale:f uvSpeed:f beamLength:f beamLengthHM:f",
          "TacticalMissileVisual": f"_1:f _3:f _4:f _2:{RUIDO} flashMIRV:p travelECCM:p travelHA:p travelMIRV:p destroyedMIRV:p",
          "TacticalBlackHoleVisual": "castPoint:p", "TacticalPulsarVisual": "castPoint:p", "TacticalAnticloakingDeviceVisual": "area:p",
          "TacticalRammingImpactVisual": "big:p medium:p small:p"}
# Lo que el motor ya sabe del arma y el que dibuja necesita (weapontypes.yaml)
NUMEROS = ("visualScale", "weaponRange", "warmupTime", "weaponSteps", "weaponStepDuration", "maxVelocity", "splashArea", "duration", "timeToLive",
           "armTime", "volleySize", "statusIcon")


def aspectos(d, fx):
    """El aspecto de cada proyectil (prefab weaponeffect_<modelo>): qué efecto va en cada momento y sus números."""
    out = {}
    pre = TACTICO + "weaponeffects/weaponeffect_"
    for ruta in sorted(r for r in d.cont if r.startswith(pre)):
        o = d.componente(d.prefab(ruta), "Visual")
        if o is None:   # tres prefabs vacíos (laser_cannon_fighters, plasma_torpedoes, self_destruct)
            continue
        clase = d.clase(o)
        q = leer(o, PROY + " " + PROPIO.get(clase, ""))
        a = {"class": clase.removeprefix("Tactical").removesuffix("Visual").lower(), "impactTime": q["impactTime"]}
        for k, v in q.items():
            if isinstance(v, tuple):   # puntero a un efecto
                n = fx.nombre(d.seguir(o, v)) if k not in ("destroy", "e", "f") else None
                if n:
                    a[k] = n
            elif k in ("width", "widthHM"):
                a[k] = muestras(v, hasta=max([c[0] for c in v] or [1]))
            elif k in PROPIO.get(clase, "") and k[0] != "_" and k not in PROY.replace(":", " ").split() and v not in (0, []):
                a[k] = v
        out[ruta.removeprefix(pre)] = a
    return out


def sonidos(claves, modelo):
    """Clave de sonido de cada estado; la variante cargada (HM, OV) cae a la normal si no existe, y nada si no hay ninguna."""
    out, base = {}, f"TSND_{modelo.upper()}_"
    for estado, nombre in (("WARMUP", "warmup"), ("FIRE", "fire"), ("HIT", "hit"), ("HIT_HULL", "hull"), ("HIT_SHIELD", "shield"), ("DESTROYED", "destroyed")):
        for variante, sufijo in (("", ""), ("HM_", "HM"), ("OV_", "OV")):
            if base + variante + estado in claves:
                out[nombre + sufijo] = base + variante + estado
    return out


def armas(looks, claves):
    out = {}
    for t in items("shipdata/weapontypes.yaml"):
        m = t.get("model")
        if not m:
            continue
        a = {"model": m, "class": t["className"].removeprefix("Tactical")}
        a.update({k: t[k] for k in NUMEROS if t.get(k) is not None})
        if m in looks:
            a["look"] = m
            if m + "_point_defense" in looks:
                a["lookPD"] = m + "_point_defense"
        s = sonidos(claves, m)
        if s:
            a["sounds"] = s
        out[t["key"].removeprefix("weapontype_")] = a
    return out


def rutas_datos(rel):
    """gameplaydata ya extraída (antes corre extraer_recursos.py)."""
    return os.path.join(rutas.EXTRACTED, "Resources/gameplaydata", rel)


def items(rel):
    """La lista «items» de un YAML de gameplaydata, con números y sí/no como tales (parse_yaml deja todo en texto)."""
    def valor(v):
        if isinstance(v, dict):
            return {k: valor(x) for k, x in v.items()}
        if isinstance(v, list):
            return [valor(x) for x in v]
        if not isinstance(v, str):
            return v
        if v.lower() in ("true", "false", "null"):
            return {"true": True, "false": False}.get(v.lower())
        return r4(float(v)) if re.fullmatch(r"-?\d*\.?\d+", v) else v
    with open(rutas_datos(rel), encoding="utf-8-sig") as f:
        return valor(parse_yaml(f.read())[0]["collection"]["items"])


# ---------- naves: solo cómo mueren y su escudo ----------

NAVE = OBJ + " s:p r:p x:p y:p time:f alphaTime:f dir:v3 speed:f stopTime:f multiplier:f shieldFade:f"


def naves(d, fx):
    muertes, escudos = {}, {}
    pre = TACTICO + "ships/"
    for ruta in sorted(r for r in d.cont if r.startswith(pre)):
        go = d.prefab(ruta)
        o = d.componente(go, "TacticalShipVisual")
        if o is None:
            continue
        q = leer(o, NAVE)
        raza, nombre = ruta.split("/")[3], ruta.split("/")[-1]
        explota = fx.nombre(d.seguir(o, q["destroy"]))
        if explota:   # el juego lo crea a escala 1, diga lo que diga el prefab
            fx.efectos[explota]["nodes"][0]["s"] = [1, 1, 1]
        muertes[nombre] = [explota, q["time"], q["alphaTime"], q["stopTime"], q["dir"], q["speed"]]
        if raza not in escudos:
            def escudo(g):
                if g.m_Name == "shieldScaled" and comp(g, "MeshRenderer") is not None:
                    return g
                return next((x for x in map(escudo, children(g)) if x), None)
            g = escudo(go)
            if g:
                r = comp(g, "MeshRenderer")
                mf = comp(g, "MeshFilter").read_typetree()["m_Mesh"]
                escudos[raza] = {"mat": fx.mats.leer(r.read().m_Materials[0]), "mesh": fx._malla_de(comp(g, "MeshFilter"), (mf["m_FileID"], mf["m_PathID"]))}
    return muertes, escudos


# ---------- campo de batalla ----------

def activos(go):
    """Los GameObject activos en el orden en que recorrer() numera los nodos."""
    if go.m_IsActive and go.m_Name not in ("UltraWideCanvas", "colision"):
        yield go
        for ch in children(go):
            yield from activos(ch)


class Escena:
    """Modelos con el mismo formato de extraer_asalto.py; cada material trae además lo que lee Materiales."""

    def __init__(self, d):
        self.d, self.b, self.modelos, self.mats = d, Unico(), {}, Materiales("escena/tex", LADO_ESCENA)
        previa = extraer_colonizacion.malla

        def malla(go, mr, b, tex, cache, indice, materiales, max_lado=None):
            for mp in mr.read().m_Materials:
                if mp.m_PathID:
                    o = mp.deref()
                    k = (o.assets_file.name, o.path_id)
                    if k not in indice:
                        indice[k] = len(materiales)
                        materiales.append(self.mats.por_nombre[self.mats.leer(mp)])
            return previa(go, mr, b, tex, cache, indice, materiales, max_lado)
        extraer_colonizacion.malla = malla

    def exportar(self, nombre, root, mantener=False):
        nodos, mallas, materiales, _ = extraer_colonizacion.recorrer(root, self.b, None)
        for n, g in zip(nodos, extraer_objetos_sistema.autorrotaciones(root)):
            n["rot"] = g
            n.update({k: [r4(x) for x in n[k]] for k in "trs"})
        for n, o in zip(nodos, activos(root)):   # embudos del agujero negro y del portal: la textura corre
            uv = self.d.componente(o, "UVAnimatorLiquid")
            if uv is not None:
                n["uvSpeed"] = leer(uv, "vivo:b v:v2")["v"]
        if not mantener:
            nodos[0].update(t=[0, 0, 0], r=[0, 0, 0, 1])
        self.modelos[nombre] = {"nodes": nodos, "meshes": mallas, "materials": materiales}

    def estrella(self, nombre, root):
        """Un escenario: su modelo, sus luces, el destello y dónde va el planeta."""
        self.exportar(nombre, root)
        luces, destello = [], []

        def andar(o, pos, giro, esc):
            if not o.m_IsActive:
                return
            tr = transform(o)
            p = qrot(giro, [a * b for a, b in zip(v3(tr.m_LocalPosition), esc)])
            pos = [a + b for a, b in zip(pos, p)]
            giro = qmul(giro, q4(tr.m_LocalRotation))
            esc = [a * b for a, b in zip(esc, v3(tr.m_LocalScale))]
            for c in comps(o):
                if c.type.name == "Light":
                    t = c.read_typetree()
                    if t["m_Enabled"] and t["m_Intensity"] > 0:
                        luces.append({"name": o.m_Name, "color": [r4(t["m_Color"][k]) for k in "rgb"], "intensity": r4(t["m_Intensity"]),
                                      "dir": [r4(x) for x in rh_pos(qrot(giro, (0, 0, 1)))],
                                      **({"planetOnly": 1} if t["m_CullingMask"]["m_Bits"] == 2 else {})})
                elif c.type.name == "LensFlare":
                    f = self.d.seguir(c, tuple(c.read_typetree()["m_Flare"].values())).read_typetree()
                    destello.append({"pos": [r4(x) for x in rh_pos(pos)], "elements": [
                        {"image": e["m_ImageIndex"], "at": r4(e["m_Position"]), "size": r4(e["m_Size"]),
                         "color": [r4(e["m_Color"][k]) for k in "rgb"]} for e in f["m_Elements"]
                        if e["m_Size"] > 0 and max(e["m_Color"][k] for k in "rgb") > 0.004]})
            for ch in children(o):
                andar(ch, pos, giro, esc)
        andar(root, (0, 0, 0), (0, 0, 0, 1), (1, 1, 1))
        s = {"model": nombre, "lights": luces}
        if destello:
            s["flare"] = destello[0]
        ancla = children(root)[0]
        if ancla.m_Name == "PlanetContainer":
            t = transform(ancla)
            s["planet"] = {"pos": [r4(x) for x in rh_pos(v3(t.m_LocalPosition))], "scale": r4(v3(t.m_LocalScale)[0])}
            if children(ancla) and "planet_ring" not in self.modelos:   # el halo de la atmósfera, igual en todas
                self.exportar("planet_ring", children(ancla)[0], mantener=True)
        return s


# ---------- números de la vista ----------

CONFIG = "[{pitchYaw=v2;pan=v3;zoom=f;topPitchYaw=v2;topPan=v3;topZoom=f;zoomFar=f;gridCircles=i;gridStep=i;gridGrow=f;gridLines=i}]"
ANIM = "{a=v3;b=v3;c=v3;time=f;px=k;py=k;pz=k;rx=k;ry=k;rz=k}"
AJUSTES = ("_1:p lineFeedbackTime:f lineUvScale:f lineUvSpeed:f moveLine:c moveEffect:p attackLine:c attackEffect:p defendLine:c defendEffect:p "
           "joinEffect:p joinYes:c joinNo:c barEmpty:c barHullFull:c barHullMid:c barHullLow:c barShield:c barShieldOff:c selectionFill:c "
           "selectionRect:c glowAlly:c glowEnemy:c glowHoverAlly:c glowHoverEnemy:c cloakAlphaAlly:f cloakAlphaEnemy:f cloakFadeSpeed:f holdToSelfCast:f "
           f"warp:[p] warpDistance:f _2:i _3:[p] _4:[p] _5:b _6:b _7:f toIsometric:{ANIM} toTopDown:{ANIM} battlefields:{CONFIG}")
TOMA = "{" + ";".join(["a=f", "b=f"] + [f"c{i}=f" for i in range(8)] + ["d=v3"]) + "}"
CAMARA = ("_1:p nearHeight:f pitchYawMin:v2 pitchYawMax:v2 zoomCurve:k fovCurve:k fovFar:f fovNear:f panTransition:k rotTransition:k transitionTime:f "
          "topNearHeight:f topPitchYawMin:v2 topPitchYawMax:v2 topZoomCurve:k topFovCurve:k topFovFar:f topFovNear:f topPitchCurve:k topPitchNear:f "
          "topPitchFar:f topDefaultZoom:f fovCinematic:f sensitivity:v2 zoomSpeed:f zoomSmoothness:f _2:f _3:f _4:f boundsLimit:f abstractZoom:f panSpeed:f "
          "panDamping:f panKeyAccel:f panKeyByZoom:k")
SOBRE = ("a:b b:b c:p ringPrefab:p d:i e:i f:i g:i h:f i:i j:i k:i l:i gridHeight:i m:i lineTexture:p moveMarker:p selectorTexture:p n:p selectorWidth:f "
         "lineWidth:f moveDotScale:f skillTexture:p skillTextureEnd:p selectorColor:c rangeColor:c gridColor:c heightHighlight:c moveColor:c "
         "moveHighlight:c attackColor:c attackHighlight:c rangeBaseAlpha:f lineFadeTime:f lineFadeSpeed:f rangeFadeTime:f gridMinAlpha:f gridMaxAlpha:f")


def limpio(q, fuera=()):
    """Los campos que se dibujan: sin punteros ni los que empiezan con «_» o tienen una letra; las curvas, en muestras."""
    out = {}
    for k, v in q.items():
        if len(k) == 1 or k[0] == "_" or isinstance(v, tuple) or k in fuera:
            continue
        if isinstance(v, list) and v and isinstance(v[0], list) and len(v[0]) == 4:
            v = muestras(v)
        out[k] = v
    return out


def numeros(d, fx):
    nivel, base = "level24", "sharedassets25.assets"
    o = d.buscar(base, "TacticalSettings")
    q = leer(o, AJUSTES)
    aj = limpio(q, ("toIsometric", "toTopDown", "battlefields", "warp", "warpDistance"))
    marcas = {k: fx.nombre(d.seguir(o, q[f"{k}Effect"])) for k in ("move", "attack", "defend", "join")}
    warp = {}
    for p in q["warp"]:
        n = fx.nombre(d.seguir(o, p))
        warp[n.split("_")[-1].lower()] = n
    camara = limpio(leer(d.buscar(nivel, "TacticalCamera"), CAMARA))
    mano = {}   # tamaño de campo → encuadres
    for nombre, c in zip(("small", "medium", "large"), q["battlefields"]):
        mano[nombre] = {**c, "pan": rh_pos(c["pan"]), "topPan": rh_pos(c["topPan"])}
    camara["battlefields"] = mano
    so = d.buscar(nivel, "TacticalOverlay")
    qs = leer(so, SOBRE)
    # DamageFeedback: tras un GUIStyle largo, ocho colores, un entero y once números al final
    crudo = d.buscar(nivel, "DamageFeedback").get_raw_data()
    fl = [r4(v) for v in struct.unpack_from("<32f", crudo, len(crudo) - 48 - 128)]
    texto = {k: fl[i * 4:i * 4 + 4] for i, k in enumerate(("shield", "miss", "hull", "obstacle", "shieldOutline", "missOutline", "hullOutline", "obstacleOutline"))}
    texto.update(zip(("groupTime", "time", "overscale", "overscaleTime", "scale", "fadeTime", "rise", "damping", "from", "missTimeScale", "missRise"),
                     [r4(v) for v in struct.unpack_from("<11f", crudo, len(crudo) - 44)]))
    return aj, marcas, warp, camara, limpio(qs), texto, (so, qs)


def posproceso(d):
    """Los filtros que están encendidos en la cámara de la batalla (y Bloom, que el código enciende al desplegar)."""
    n = "level24"
    cc = leer(d.buscar(n, "ColorCorrectionCurves"), "red:k green:k blue:k")
    # La saturación va tras las tres curvas, un sí/no y cuatro curvas más
    x = Raw(d.buscar(n, "ColorCorrectionCurves"))
    curva = lambda: [[x.f32() for _ in range(4)] for _ in range(x.i32())] + [x.i32(), x.i32()]   # noqa: E731
    [curva() for _ in range(3)]
    x.boolean()
    [curva() for _ in range(4)]
    lut = {k: [r4(min(max(v, 0), 1)) for v in hermite(c, np.linspace(0, 1, 17))] for k, c in cc.items()}
    b = leer(d.buscar(n, "FastBloom"), "threshold:f intensity:f blurSize:f")
    v = leer(d.buscar(n, "Vignetting"), "mode:i intensity:f chromaticAberration:f axialAberration:f blur:f blurSpread:f")
    g = leer(d.buscar(n, "NoiseAndGrain"), "strength:f general:f black:f white:f midGrey:f dx11:b softness:f mono:b")
    bl = leer(d.buscar(n, "Bloom"), "tweak:i blend:i hdr:i blurSpread:f quality:b intensity:f threshold:f")
    return {"curves": lut, "saturation": r4(x.f32()), "fastBloom": b, "vignette": {k: v[k] for k in ("intensity", "chromaticAberration", "blur", "blurSpread")},
            "grain": {k: g[k] for k in ("strength", "general", "black", "white", "midGrey", "softness")},
            "bloomAfterDeploy": {k: bl[k] for k in ("intensity", "threshold", "blurSpread")}}


# ---------- interfaz ----------

# Mapas de bits de los SWF tácticos con uso en una interfaz propia: (película, id) → nombre
SWF = {("Tactical", 27): "mark_flag", ("Tactical", 30): "mark_leader", ("Tactical", 32): "mark_rank", ("Tactical", 34): "mark_scanner",
       ("Tactical", 38): "size_small_down", ("Tactical", 42): "size_pair", ("Tactical", 44): "size_diamond", ("Tactical", 46): "size_one_bar",
       ("Tactical", 48): "size_two_bars", ("Tactical", 50): "size_three_bars", ("Tactical", 52): "mode_target", ("Tactical", 54): "mode_spread",
       ("Tactical", 56): "mode_focus", ("Tactical", 147): "button_formation", ("Tactical", 163): "button_rotate", ("Tactical", 170): "button_auto",
       ("Tactical", 202): "button_camera_1", ("Tactical", 204): "button_camera_2", ("Tactical", 259): "button_attack", ("Tactical", 262): "button_hold",
       ("Tactical", 290): "stat_speed", ("Tactical", 301): "button_retreat", ("Tactical", 309): "button_ram", ("TacticalPauseOverlay", 88): "button_defend",
       ("TacticalPauseOverlay", 97): "button_move", ("TacticalPauseOverlay", 58): "button_scuttle", ("Tactical", 379): "mouse_left", ("Tactical", 384): "mouse_right"}


def interfaz(d, sobre):
    out = os.path.join(OUT, "hud")
    os.makedirs(out)
    h = {"icons": {}, "bars": {}, "markers": {}, "cursors": {}, "swf": {}}

    def guardar(o, nombre, lado=256):
        img = reducir(o.read().image.convert("RGBA"), lado)
        img.save(os.path.join(out, nombre + ".png"), optimize=True)
        return nombre + ".png"

    for ruta, o in sorted(d.cont.items()):
        if o is not None and o.type.name == "Texture2D" and ruta.startswith((TACTICO + "icons/", TACTICO + "healthbaricons/")):
            grupo, nombre = ("icons" if "/icons/" in ruta else "bars"), ruta.split("/")[-1]
            h[grupo][nombre] = guardar(o, f"{'icon' if grupo == 'icons' else 'bar'}_{nombre}", 128)
    # Íconos del zoom lejano: el cuadro de la hoja que usa cada casco
    for ruta in sorted(r for r in d.cont if r.startswith(TACTICO + "shipicons/")):
        def quads(go, n, acc):
            r, mf = comp(go, "MeshRenderer"), comp(go, "MeshFilter")
            if r is not None and mf is not None and r.read().m_Materials[0].m_PathID:
                acc[go.m_Name] = (r, mf, n * v3(transform(go).m_LocalScale)[0])
            for ch in children(go):
                quads(ch, n * v3(transform(go).m_LocalScale)[0], acc)
            return acc
        for nombre, (r, mf, esc) in quads(d.prefab(ruta), 1, {}).items():
            m = r.read().m_Materials[0].deref().read()
            t = next(b.m_Texture for a, b in m.m_SavedProperties.m_TexEnvs if getattr(a, "name", a) == "_MainTex").deref()
            v = {"tex": guardar(t, "abstract_" + re.sub(r"\W+", "_", t.peek_name()), 512), "scale": r4(esc)}
            p = mf.read_typetree()["m_Mesh"]
            malla = d.seguir(mf, (p["m_FileID"], p["m_PathID"]))
            if malla is not None:
                from UnityPy.helpers.MeshHelper import MeshHandler
                q = MeshHandler(malla.read())
                q.process()
                uv, pos = np.array(q.m_UV0).reshape(q.m_VertexCount, -1), np.array(q.m_Vertices).reshape(-1, 3)
                lados = sorted(np.ptp(pos, axis=0))[1:]
                v.update(uv=[r4(x) for x in (*uv.min(0)[:2], *uv.max(0)[:2])], size=[r4(x * abs(esc)) for x in lados])
            h.setdefault("abstract", {}).setdefault(ruta.split("/")[-1], {})[nombre.lower()] = v
    so, q = sobre
    for k in ("lineTexture", "selectorTexture", "skillTexture", "skillTextureEnd"):
        o = d.seguir(so, q[k])
        if o is not None:
            h["markers"][k] = guardar(o, "marker_" + re.sub(r"\W+", "_", o.peek_name()))
    faltan = {"Widget_Circle": "ring", "widget_target-A": "targetA", "widget_target-B": "targetB", "Tactical_Guard_Icon": "guard",
              "Selector_Allied_Selected": "selected", "Planetary_Structure_Select": "circleSelector", "Fleet_Travelline_2": "orderLine", "MovePoint": "movePoint"}
    for a in d.env.assets:
        for o in a.objects.values():
            if o.type.name == "Texture2D" and o.peek_name() in faltan:
                n = o.peek_name()
                h["markers"][faltan.pop(n)] = guardar(o, "marker_" + re.sub(r"\W+", "_", n))
    if faltan:
        sys.exit(f"faltan marcas: {sorted(faltan)}")
    cu = d.buscar("mainData", "CursorManager")
    for c in leer(cu, "l:[{t=p;off=v2;n=i}]")["l"]:
        o = d.seguir(cu, c["t"])
        n = ("normal", "drag", "selected", "attack", "move", "defend", "rotate")[c["n"]]
        h["cursors"][n] = {"tex": guardar(o, "cursor_" + n), "hot": c["off"]}
    pelis = {}
    for (peli, num), nombre in SWF.items():
        if peli not in pelis:
            pelis[peli] = dict(b for b in (bitmap(t, x) for t, x in leer_swf(os.path.join(rutas.STREAMING, "Tactical", peli + ".swf"))
                                           if t in (20, 36)) if b)
        img = pelis[peli][num].convert("RGBA")
        a = np.asarray(img, dtype=np.float32)   # vienen con el color ya multiplicado por el alfa
        al = np.maximum(a[..., 3:], 1)
        a = np.concatenate([np.minimum(a[..., :3] * 255 / al, 255), a[..., 3:]], -1)
        Image.fromarray(a.astype(np.uint8), "RGBA").save(os.path.join(out, nombre + ".png"))
        h["swf"][nombre] = nombre + ".png"
    return h


# ---------- sonido ----------

FUENTES = ("audio/audiosources/tactical/", "audio/audiosources/generic", "audio/audiosources/combatmusic")
VOCES = {"victory - default 1": "victory", "victory - default 2": "victory", "victory - heavy loses": "victoryHeavyLosses",
         "victory - minor loses": "victoryMinorLosses", "defeat - default 1": "defeat", "defeat - default 2": "defeat",
         "defeat -  heavy casualties": "defeatHeavyLosses", "defeat - minor casualties": "defeatMinorLosses"}


def sonido(d):
    """Fuentes 3D, claves de la tabla y frases del narrador."""
    fuentes = {}
    for ruta in sorted(r for r in d.cont if r.startswith(FUENTES)):
        go = d.prefab(ruta)
        t = comp(go, "AudioSource").read_typetree()
        mezcla = t["panLevelCustomCurve"]["m_Curve"]
        v = {"volume": r4(t["m_Volume"]), "pitch": r4(t["m_Pitch"]), "priority": t["Priority"], "spatial": r4(mezcla[0]["value"]),
             "min": r4(t["MinDistance"]), "max": r4(t["MaxDistance"]), "rolloff": ("log", "linear", "custom")[t["rolloffMode"]]}
        if t["rolloffMode"] == 2:
            v["curve"] = [[r4(q["time"]), r4(q["value"])] for q in t["rolloffCustomCurve"]["m_Curve"]]
        if t["Loop"]:
            v["loop"] = 1
        cfg = d.componente(go, "SourceConfig")
        if cfg is not None:
            x = Raw(cfg)
            v["pitchVariance"] = r4(x.f32())
        fuentes[ruta.removeprefix("audio/audiosources/")] = v
    am = next(o for o in d.env.objects if o.type.name == "AudioManager").read_typetree()
    todo = contenedor_audio("audio/")
    claves = tablas_de_claves({c[0] for c in todo})
    usadas = {k: {"config": v["config"].lower(), "clips": v["clips"], "gain": v.get("gain", 0)} for k, v in claves.items()
              if k.startswith(("TSND_", "TSN_", "TACTICAL_")) or k in ("MUSIC_FLEET_COMBAT", "MUSIC_AMBIENT")}
    pre = "narrator/other dialogs/05 battle/"
    voces, dichas = [c for c in todo if c[0].startswith(pre) and c[0].removeprefix(pre) in VOCES], {}
    datos = extraer_clips(voces, True, "narrador", raiz=os.path.join(OUT, "audio"))
    for ruta, v in datos.items():
        nombre = re.sub(r"\W+", "_", ruta.removeprefix(pre))
        os.replace(os.path.join(OUT, "audio", ruta + ".m4a"), os.path.join(OUT, "audio", nombre + ".m4a"))
        dichas.setdefault(VOCES[ruta.removeprefix(pre)], []).append({"file": nombre + ".m4a", "duration": v["duration"]})
    shutil.rmtree(os.path.join(OUT, "audio", "narrator"))
    return {"sources": fuentes, "keys": usadas, "realVoices": am["m_RealVoiceCount"], "narrator": dichas}, set(claves)


# ---------- todo junto ----------

def main():
    for c in ("audio", "escena", "fx", "hud"):   # solo lo de este script: las naves van en la misma carpeta
        shutil.rmtree(os.path.join(OUT, c), ignore_errors=True)
    os.makedirs(os.path.join(OUT, "audio"))
    d = Datos()
    fx, esc = Efectos(d), Escena(d)
    rutas.avance(1, 7)
    audio, claves = sonido(d)
    rutas.avance(2, 7)
    looks = aspectos(d, fx)
    muertes, escudos = naves(d, fx)
    rutas.avance(3, 7)
    aj, marcas, warp, camara, sobre, texto, crudo = numeros(d, fx)
    vista = leer(d.buscar("level24", "StageTacticalView"),
                 "n:s c:p u:b p:p c1:p c2:[p] c3:p c4:p c5:p c6:p c7:[p] c8:p c9:p d1:p ftlWarmup:p ftlStart:p ftlEnd:p afterburner:p matrixShield:p "
                 "energyAbsorber:p growCurve:k fondo:p campo:p")
    so = d.buscar("level24", "StageTacticalView")
    por_ruta = lambda r: fx.nombre(d.cont[TACTICO + r])   # noqa: E731
    eventos = {**{k: fx.nombre(d.seguir(so, vista[k])) for k in ("ftlWarmup", "ftlStart", "ftlEnd", "matrixShield", "energyAbsorber")},
               "growCurve": muestras(vista["growCurve"]), "warpIn": warp, "asteroidHitShip": por_ruta("obstacles/asteroid-hit-ship"),
               "repair": {r.split("automated_repair_")[1]: por_ruta(r.removeprefix(TACTICO)) for r in sorted(d.cont) if "tactical/weaponeffects/automated_repair_" in r},
               "orders": marcas}
    # Burbuja del escudo al recibir un golpe y chispas de un casco dañado: las mismas en todas las naves; se toman de un crucero
    nave = d.prefab(TACTICO + "ships/human/human_cruiser")
    nv = d.componente(nave, "TacticalShipVisual")
    q = leer(nv, NAVE + " a1:f a2:f a3:f a4:f a5:f a6:f a7:i a8:b a9:v3 b1:v3 b2:v3 b3:i b4:[p] b5:v6 b6:p b7:p b8:p b9:p sphere:p sphereMedium:p sphereSmall:p")
    eventos["shieldHit"] = [fx.nombre(d.seguir(nv, q[k])) for k in ("sphere", "sphereMedium", "sphereSmall")]

    def chispas(go):
        return go if go.m_Name == "DamageSparks" else next((x for x in map(chispas, children(go)) if x), None)
    ch = chispas(nave)
    if ch is not None:
        eventos["hullDamaged"] = {"effect": fx.nombre(ch.object_reader), "from": 0.18, "rate": 100}
    rutas.avance(4, 7)
    armas_ = armas(looks, claves)

    # Campo de batalla
    pre, escenarios = TACTICO + "scenario/tacticalscenario_", {}
    for ruta in sorted(r for r in d.cont if r.startswith(pre)):
        escenarios[ruta.removeprefix(pre)] = esc.estrella(ruta.removeprefix(pre), d.prefab(ruta))
    esc.exportar("asteroid_field_add", d.go(d.seguir(so, vista["campo"])).read())
    obstaculos = {}
    for t in items("tacticalobstacletypes.yaml"):
        ms = []
        for m in t["models"]:
            r = m["model"].lower()
            if r not in d.cont:   # «Debries» y «Nebula» no vienen en el juego
                continue
            go = d.prefab(r)
            o = d.componente(go, "TacticalObstacleVisual")
            esc.exportar(r.split("/")[-1], go)
            ms.append({"model": r.split("/")[-1], "destroyed": fx.nombre(d.seguir(o, leer(o, OBJ)["destroy"]))})
        if ms:
            obstaculos[t["key"].removeprefix("obstacle_")] = {"scale": t["visualScale"], "models": ms}
    obstaculos["nebula"] = {"effects": [por_ruta("obstacles/gascloud_0"), por_ruta("obstacles/gascloud_1")]}
    # Minas: posiciones alrededor del centro; la mina es un efecto más (malla y luces)
    mina = d.prefab(TACTICO + "obstacles/spacemines_0")
    o = d.componente(mina, "TacticalMineVisual")
    q = leer(o, OBJ + " activa:p estalla:p demora2:f azar:v2 prefab:p pos:[p] suelta:b n:i radio:f ruido:f")
    pos = [d.seguir(o, p) for p in q["pos"]]
    una = d.go(d.seguir(o, q["prefab"]))
    obstaculos["mines"] = {"mine": fx.nombre(una), "scale": r4(v3(transform(d.go(pos[0]).read()).m_LocalScale)[0]),
                           "at": [[r4(x) for x in rh_pos(v3(transform(d.go(p).read()).m_LocalPosition))] for p in pos],
                           "activated": fx.nombre(d.seguir(o, q["activa"])), "explosion": fx.nombre(d.seguir(o, q["estalla"])),
                           "destroyed": fx.nombre(d.seguir(o, q["destroy"])), "delay": q["demora2"], "delayRandom": q["azar"]}
    rutas.avance(5, 7)
    # El cielo: la misma imagen en las seis caras
    cielo = next(o for o in d.assets["sharedassets31.assets"].objects.values() if o.type.name == "Material" and o.peek_name() == "Tactical_skyBox_B_clean").read()
    esc.mats.textura(cielo.m_SavedProperties.m_TexEnvs[0][1].m_Texture.deref(), "rgb")
    os.replace(os.path.join(OUT, "escena/tex", next(v for k, v in esc.mats.tex.items() if v.startswith("StarsBackground"))), os.path.join(OUT, "escena/cielo.jpg"))
    atlas = next(o for o in d.assets["sharedassets3.assets"].objects.values() if o.type.name == "Texture2D" and o.peek_name() == "Cinematics_Intro")
    atlas = esc.mats.textura(atlas, "add")
    hud = interfaz(d, crudo)
    rutas.avance(6, 7)
    for carpeta, b, modelos in (("fx", fx.b, fx.mallas), ("escena", esc.b, esc.modelos)):
        with open(os.path.join(OUT, carpeta, "modelos.bin"), "wb") as f:
            f.write(b.buf)
        with open(os.path.join(OUT, carpeta, "modelos.json"), "w") as f:
            json.dump(modelos, f, separators=(",", ":"))
    peligros = {t["key"].removeprefix("hazardConfig"): {k: v for k, v in t.items() if k != "key"} for t in items("battlefieldhazardsconfig.yaml")}
    avisos = {t["key"]: {"icon": t["icon"].removeprefix("../"), "name": t["name"], "text": t["description"]} for t in items("tacticalnotificationtypes.yaml")}
    manifiesto = {
        "weapons": armas_, "looks": looks, "events": eventos, "ships": muertes, "shields": escudos, "effects": fx.efectos, "materials": fx.mats.por_nombre,
        "scenes": escenarios, "sky": {"file": "cielo.jpg", "ambient": [0.2, 0.2, 0.2], "flareAtlas": atlas,
                                      "planetRadius": 27.05, "planetSpin": 0.2,
                                      "pick": {"warpgate": "star_far_blue", "antaranPortalWithPlanet": "star_antaran_far", "star_real_black_hole": "star_black_hole",
                                               "asteroidFieldOrRelics": "asteroid_field_add"}},
        "obstacles": obstaculos, "hazards": peligros, "camera": camara, "post": posproceso(d), "overlay": sobre, "settings": aj, "damageText": texto,
        "hud": hud, "notifications": avisos, "audio": audio}
    with open(os.path.join(OUT, "fx.json"), "w") as f:
        json.dump(manifiesto, f, separators=(",", ":"))
    rutas.avance(7, 7)
    peso = os.path.getsize(os.path.join(OUT, "fx.json")) + sum(
        os.path.getsize(os.path.join(c, a)) for x in ("audio", "escena", "fx", "hud") for c, _, fs in os.walk(os.path.join(OUT, x)) for a in fs)
    print(f"listo: {len(armas_)} armas, {len(looks)} aspectos, {len(fx.efectos)} efectos, {len(fx.mats.por_nombre)} materiales, "
          f"{len(esc.modelos)} modelos de escena, {peso / 1e6:.1f} MB en {OUT}")


if __name__ == "__main__":
    main()
