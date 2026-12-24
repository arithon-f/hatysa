"""Asteroides del mapa con la forma real de quince cuerpos visitados por sondas o medidos con radar (modelos de PDS/PSI).

  ~/Builds/MOO2016/venv/bin/python -I tools/rocas_nasa.py     → libres/app/rocas/{rocas.bin, piedra.jpg}

Cada forma se mide en las direcciones de una esfera de triángulos, en tres niveles de detalle; las normales vienen del modelo completo,
así que los cráteres se notan también en las mallas chicas. La piedra es el mosaico de Bennu (OSIRIS-REx) en grises.
rocas.bin: int32 formas, niveles; y por cada una y cada nivel: int32 vértices, índices; float32 [x y z nx ny nz u v]; uint32 índices.
"""
import os
import struct

import cv2
import numpy as np
from PIL import Image
from scipy.spatial import cKDTree

Image.MAX_IMAGE_PIXELS = None
LIBRES = os.path.expanduser("~/Builds/MOO2016/libres")
OUT = LIBRES + "/app/rocas"
FORMAS = ["bennu.orex", "eros", "itokawa", "216kleopatra", "4179toutatis", "4769castalia", "6489golevka", "Vesta-256V", "a153591",
          "geographos", "hyperion", "lutetia", "steins", "telesto", "wild2"]
NIVELES = (4, 2, 1)      # subdivisiones: 5120, 320 y 80 triángulos


def esfera(sub):
    f = (1 + 5 ** 0.5) / 2
    v = np.array([(-1, f, 0), (1, f, 0), (-1, -f, 0), (1, -f, 0), (0, -1, f), (0, 1, f), (0, -1, -f), (0, 1, -f), (f, 0, -1), (f, 0, 1), (-f, 0, -1), (-f, 0, 1)], float)
    t = np.array([(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
                  (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)])
    v /= np.linalg.norm(v, axis=1)[:, None]
    for _ in range(sub):
        medio, vs, nt = {}, list(v), []

        def m(a, b):
            k = (min(a, b), max(a, b))
            if k not in medio:
                q = vs[a] + vs[b]
                medio[k] = len(vs)
                vs.append(q / np.linalg.norm(q))
            return medio[k]
        for a, b, c in t:
            x, y, z = m(a, b), m(b, c), m(c, a)
            nt += [(a, x, z), (b, y, x), (c, z, y), (x, y, z)]
        v, t = np.array(vs), np.array(nt)
    return v, t


def leer(nombre):
    v, f = [], []
    for linea in open(f"{LIBRES}/ronda36/rocas/{nombre}.obj", errors="ignore"):
        p = linea.split()
        if p[:1] == ["v"]:
            v.append([float(x) for x in p[1:4]])
        elif p[:1] == ["f"]:
            f.append([int(x.split("/")[0]) - 1 for x in p[1:4]])
    v, f = np.array(v), np.array(f)
    a, b, c = v[f[:, 0]], v[f[:, 1]], v[f[:, 2]]
    vol = np.einsum("ij,ij->i", a, np.cross(b, c))
    v = v - ((a + b + c) / 4 * vol[:, None]).sum(0) / vol.sum()              # centro de masa
    cara = np.cross(b - a, c - a) * np.sign(vol.sum())
    nor = np.zeros_like(v)
    for i in range(3):
        np.add.at(nor, f[:, i], cara)
    return v, nor / (np.linalg.norm(nor, axis=1)[:, None] + 1e-12)


def main():
    os.makedirs(OUT, exist_ok=True)
    esferas = [esfera(n) for n in NIVELES]
    with open(OUT + "/rocas.bin", "wb") as sal:
        sal.write(struct.pack("<ii", len(FORMAS), len(NIVELES)))
        for nombre in FORMAS:
            v, nor = leer(nombre)
            r = np.linalg.norm(v, axis=1)
            arbol = cKDTree(v / r[:, None])
            escala = 0.135 / (0.5 * (r.max() + r.mean()))                     # mismo tamaño que la roca del original
            for d, t in esferas:
                dist, k = arbol.query(d, 4)
                w = 1 / (dist + 1e-4)
                w /= w.sum(1, keepdims=True)
                p = d * (r[k] * w).sum(1)[:, None] * escala
                n = (nor[k] * w[..., None]).sum(1)
                n /= np.linalg.norm(n, axis=1)[:, None] + 1e-12
                u, lat = np.arctan2(d[:, 1], d[:, 0]) / (2 * np.pi) + 0.5, 0.5 - np.arcsin(d[:, 2]) / np.pi
                tri = [list(x) for x in t]
                p, n, u, lat, copia = list(p), list(n), list(u), list(lat), {}
                for x in tri:                                                 # triángulos que cruzan el meridiano 0/360
                    if max(u[i] for i in x) - min(u[i] for i in x) > 0.5:
                        for j, i in enumerate(x):
                            if u[i] < 0.5:
                                if i not in copia:
                                    copia[i] = len(p)
                                    p.append(p[i]); n.append(n[i]); u.append(u[i] + 1); lat.append(lat[i])
                                x[j] = copia[i]
                datos = np.column_stack([np.array(p), np.array(n), u, lat]).astype("<f4")
                ind = np.array(tri).astype("<u4").ravel()
                sal.write(struct.pack("<ii", len(datos), len(ind)) + datos.tobytes() + ind.tobytes())
            print(nombre, len(v), "alargado %.2f" % (r.max() / r.mean()), flush=True)
    g = np.asarray(Image.open(LIBRES + "/planetas/mapas/bennu_osirisrex_global_mosaic.jpg").convert("L").resize((1024, 512), Image.LANCZOS)).astype(np.float32)
    g = g - cv2.GaussianBlur(g, (0, 0), 40)
    g = g[45:467]                                                             # sin los polos, que el mosaico deja estirados
    g = np.clip(150 + g / g.std() * 34, 40, 255)
    Image.fromarray(g.astype(np.uint8)).save(OUT + "/piedra.jpg", quality=92)


main()
