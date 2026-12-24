#!/usr/bin/env python3
"""
Sprites de los objetos del mapa de galaxia, renderizados desde los prefabs 3D de la instalación (solo lectura):
  - estructuras de la Space Factory por raza (ContentPrefabs/FleetIconsStarSystem/<raza>/<raza>_<tipo>,
    ColonyStructureType.structurePrefab) y la obra en curso (fleeticon_build_in_prog);
  - el cúmulo de rocas del campo de asteroides (AsteroidRing_Header, hijo del prefab AsteroidRing de la escena de galaxia).
Rasterizador propio en numpy (z-buffer, textura _MainTex, luz difusa simple), cámara ortográfica con la misma
inclinación que el mapa (GalaxyLayout.tilt = 0,72 → 46° sobre el plano).
Salida: ~/Builds/MOO2016/extracted/assets/objetos_mapa/<nombre>.png y manifest.json con el ancla (píxel del origen del
nodo) y los píxeles por unidad de Unity, para que la app conserve los tamaños relativos.
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_estructuras.py
"""
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np
import UnityPy
from PIL import Image
from UnityPy.helpers.MeshHelper import MeshHandler

OUT = os.path.join(rutas.EXTRACTED, "assets/objetos_mapa")
TIPOS = ["mine", "asteroid_lab", "gas_harvester", "starbase", "battlestation", "outpost", "jump_gate"]
PPU = 90.0          # píxeles finales por unidad de Unity
SS = 3              # supermuestreo
ELEV = math.asin(0.72)
UP = np.array([0.0, math.cos(ELEV), math.sin(ELEV)])     # eje vertical de pantalla
FWD = np.array([0.0, -math.sin(ELEV), math.cos(ELEV)])   # hacia dentro de la pantalla
LUZ = np.array([-0.45, 0.75, -0.48]); LUZ /= np.linalg.norm(LUZ)


def trs(t):
    p, r, s = t["m_LocalPosition"], t["m_LocalRotation"], t["m_LocalScale"]
    x, y, z, w = r["x"], r["y"], r["z"], r["w"]
    R = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                  [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                  [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
    M = np.eye(4)
    M[:3, :3] = R * np.array([s["x"], s["y"], s["z"]])
    M[:3, 3] = [p["x"], p["y"], p["z"]]
    return M


def comps(go):
    return [c[1].deref() for c in go.m_Component]


def comp(go, tipo):
    return next((o for o in comps(go) if o.type.name == tipo), None)


tex_cache = {}


def textura(mat_ptr):
    try:
        mo = mat_ptr.deref()
        tt = mo.read_typetree()
    except Exception:
        return None, (1, 1, 1, 1), ""
    shader = ""
    envs = tt["m_SavedProperties"]["m_TexEnvs"]
    color = (1.0, 1.0, 1.0, 1.0)
    for k, v in tt["m_SavedProperties"].get("m_Colors", []):
        name = k if isinstance(k, str) else k.get("name")
        if name in ("_Color", "_TintColor"):
            color = (v["r"], v["g"], v["b"], v["a"])
            break
    for k, v in envs:
        name = k if isinstance(k, str) else k.get("name")
        if name != "_MainTex":
            continue
        tp = v["m_Texture"]
        if tp["m_PathID"] == 0:
            break
        key = (mo.assets_file.name, tp["m_FileID"], tp["m_PathID"])
        if key not in tex_cache:
            try:
                ptr = mo.read().m_SavedProperties.m_TexEnvs
                tex_obj = None
                for kk, vv in ptr:
                    nn = kk if isinstance(kk, str) else getattr(kk, "name", kk)
                    if nn == "_MainTex":
                        tex_obj = vv.m_Texture.deref().read()
                img = tex_obj.image.convert("RGBA")
                tex_cache[key] = np.asarray(img, dtype=np.float32) / 255.0
            except Exception:
                tex_cache[key] = None
        return tex_cache[key], color, mo.read().m_Name
    return None, color, ""


def recolectar(go, M, out, saltar_raiz=False):
    """Mallas del subárbol: (vértices en mundo, normales, uv, triángulos, textura, color)."""
    if not go.m_IsActive:
        return
    tr = comp(go, "Transform").read()
    tt = comp(go, "Transform").read_typetree()
    L = M if saltar_raiz else M @ trs(tt)
    mf, mr = comp(go, "MeshFilter"), comp(go, "MeshRenderer")
    if mf is not None and mr is not None:
        mr_tt = mr.read_typetree()
        try:
            mesh = mf.read().m_Mesh.deref().read()
        except Exception:
            mesh = None
        if mesh is not None and mr_tt.get("m_Enabled", 1):
            h = MeshHandler(mesh)
            h.process()
            n = h.m_VertexCount
            pos = np.array(h.m_Vertices, dtype=np.float64).reshape(n, 3)
            uv = np.array(h.m_UV0, dtype=np.float64).reshape(n, 2) if h.m_UV0 else np.zeros((n, 2))
            nor = np.array(h.m_Normals, dtype=np.float64).reshape(n, 3) if h.m_Normals else None
            wp = (L[:3, :3] @ pos.T).T + L[:3, 3]
            wn = None
            if nor is not None:
                wn = (np.linalg.inv(L[:3, :3]).T @ nor.T).T
                wn /= np.maximum(np.linalg.norm(wn, axis=1, keepdims=True), 1e-9)
            mats = mr.read().m_Materials
            for si, t in enumerate(h.get_triangles()):
                if si >= len(mats):
                    break
                tex, color, mname = textura(mats[si])
                # Las capas de efecto (rayos, halos, partículas) no forman parte del modelo
                if any(k in mname.lower() for k in ("fx", "glow", "halo", "beam", "particle")):
                    continue
                tri = np.array(t, dtype=np.int64).reshape(-1, 3)
                out.append((wp, wn, uv, tri, tex, color))
    for ch in tr.m_Children:
        recolectar(ch.read().m_GameObject.read(), L, out)


def proyectar(p):
    return np.stack([p[:, 0], p @ UP, p @ FWD], axis=1)   # x, y (arriba), profundidad


def render(partes, nombre):
    if not partes:
        print("  sin mallas:", nombre)
        return None
    allp = np.concatenate([proyectar(p[0]) for p in partes])
    xmin, xmax = allp[:, 0].min(), allp[:, 0].max()
    ymin, ymax = allp[:, 1].min(), allp[:, 1].max()
    # Lienzo simétrico alrededor del origen del nodo (el ancla queda al centro en X)
    hx = max(abs(xmin), abs(xmax)) + 0.05
    y0, y1 = ymin - 0.05, ymax + 0.05
    W = int(math.ceil(2 * hx * PPU)) * SS
    H = int(math.ceil((y1 - y0) * PPU)) * SS
    ppu = PPU * SS
    color = np.zeros((H, W, 4), dtype=np.float32)
    zbuf = np.full((H, W), np.inf)
    for wp, wn, uv, tri, tex, tint in partes:
        P = proyectar(wp)
        sx = (P[:, 0] + hx) * ppu
        sy = (y1 - P[:, 1]) * ppu
        sz = P[:, 2]
        for a, b, c in tri:
            xs = np.array([sx[a], sx[b], sx[c]]); ys = np.array([sy[a], sy[b], sy[c]])
            x0, x1 = max(int(xs.min()), 0), min(int(xs.max()) + 1, W - 1)
            yy0, yy1 = max(int(ys.min()), 0), min(int(ys.max()) + 1, H - 1)
            if x0 > x1 or yy0 > yy1:
                continue
            den = (ys[1] - ys[2]) * (xs[0] - xs[2]) + (xs[2] - xs[1]) * (ys[0] - ys[2])
            if abs(den) < 1e-12:
                continue
            gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(yy0, yy1 + 1) + 0.5)
            w0 = ((ys[1] - ys[2]) * (gx - xs[2]) + (xs[2] - xs[1]) * (gy - ys[2])) / den
            w1 = ((ys[2] - ys[0]) * (gx - xs[2]) + (xs[0] - xs[2]) * (gy - ys[2])) / den
            w2 = 1 - w0 - w1
            m = (w0 >= 0) & (w1 >= 0) & (w2 >= 0)
            if not m.any():
                continue
            z = w0 * sz[a] + w1 * sz[b] + w2 * sz[c]
            zb = zbuf[yy0:yy1 + 1, x0:x1 + 1]
            m &= z < zb
            if not m.any():
                continue
            if tex is not None:
                u = w0 * uv[a, 0] + w1 * uv[b, 0] + w2 * uv[c, 0]
                v = w0 * uv[a, 1] + w1 * uv[b, 1] + w2 * uv[c, 1]
                th, tw = tex.shape[:2]
                tx = np.clip(((u % 1.0) * tw).astype(int), 0, tw - 1)
                ty = np.clip(((1 - (v % 1.0)) * th).astype(int), 0, th - 1)
                rgb = tex[ty, tx, :3]
            else:
                rgb = np.full(gx.shape + (3,), 0.6)
            rgb = rgb * np.array(tint[:3])
            if wn is not None:
                nn = w0[..., None] * wn[a] + w1[..., None] * wn[b] + w2[..., None] * wn[c]
                nn /= np.maximum(np.linalg.norm(nn, axis=-1, keepdims=True), 1e-9)
                lam = np.clip(nn @ LUZ, 0, 1)
            else:
                fn = np.cross(wp[b] - wp[a], wp[c] - wp[a]); fn /= max(np.linalg.norm(fn), 1e-9)
                lam = np.full(gx.shape, abs(float(fn @ LUZ)))
            shade = (0.42 + 0.78 * lam)[..., None]
            px = np.clip(rgb * shade, 0, 1)
            region = color[yy0:yy1 + 1, x0:x1 + 1]
            region[m, :3] = px[m]
            region[m, 3] = 1.0
            zb[m] = z[m]
    img = Image.fromarray((color * 255).astype(np.uint8), "RGBA").resize((W // SS, H // SS), Image.LANCZOS)
    img.save(os.path.join(OUT, nombre + ".png"))
    return {"w": W // SS, "h": H // SS, "anchorX": hx * PPU, "anchorY": y1 * PPU, "ppu": PPU}


def main():
    os.makedirs(OUT, exist_ok=True)
    env = UnityPy.load(rutas.DATA_DIR)
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    cont = {}
    for item in rm["m_Container"]:
        path, ptr = (item[0], item[1]) if isinstance(item, (list, tuple)) else (item["first"], item["second"])
        cont[path.lower()] = ptr
    res = next(a for a in env.assets if a.name.endswith("resources.assets"))
    manifest = {}

    def prefab(path, nombre):
        ptr = cont.get(path)
        if ptr is None or ptr["m_PathID"] not in res.objects:
            return
        go = res.objects[ptr["m_PathID"]].read()
        partes = []
        recolectar(go, np.eye(4), partes, saltar_raiz=True)
        info = render(partes, nombre)
        if info:
            manifest[nombre] = info
            print(nombre, info)

    razas = sorted({p.split("/")[2] for p in cont if p.startswith("contentprefabs/fleeticonsstarsystem/") and p.count("/") == 3})
    for r in razas:
        for t in TIPOS:
            prefab(f"contentprefabs/fleeticonsstarsystem/{r}/{r}_{t}", f"{r}_{t}")
    prefab("contentprefabs/fleeticonsstarsystem/fleeticon_build_in_prog", "build_in_prog")

    # Cúmulo del campo de asteroides: AsteroidRing_Header dentro de la escena de galaxia (sharedassets19)
    sa = next(a for a in env.assets if a.name.endswith("sharedassets19.assets"))
    for o in sa.objects.values():
        if o.type.name == "GameObject" and o.peek_name() == "AsteroidRing_Header":
            partes = []
            recolectar(o.read(), np.eye(4), partes)
            info = render(partes, "asteroid_field")
            if info:
                manifest["asteroid_field"] = info
                print("asteroid_field", info)
            break
    json.dump(manifest, open(os.path.join(OUT, "manifest.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
