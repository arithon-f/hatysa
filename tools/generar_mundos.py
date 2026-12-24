"""Genera los mapas de Earth, Gaia, Tropical y Grassland (4096×2048) con continentes inventados y detalle real de la NASA.

  ~/Builds/MOO2016/venv/bin/python -I tools/generar_mundos.py [bioma ...]      (sin argumentos: los cuatro)

Mundos con mar (océano con plataforma, nubes en remolino con sombra y microdetalle), pero la forma de los
continentes sale de ruido fractal con semilla propia por bioma: ninguno se parece a la Tierra, entre sí ni al Terran.
Tierra: un modelo de clima simple (latitud, humedad, altura, distancia a la costa) elige la paleta de cada bioma (selva, bosque,
pradera, desierto, tundra, roca, nieve) y encima se suma el relieve y el moteado de vegetación reales del Blue Marble NG de la NASA
(solo las frecuencias altas de una ventana de Eurasia; no se copia ninguna forma). Sin imágenes ajenas ni dibujos.
Salida: ~/Builds/MOO2016/libres/variaciones/mapas/<bioma>_realista.jpg; seleccion-final.json los apunta (con "ancho": 4096).
"""
import os
import sys

import numpy as np
from PIL import Image
from scipy import ndimage as ndi

Image.MAX_IMAGE_PIXELS = None
LIBRES = os.path.expanduser("~/Builds/MOO2016/libres")
FUENTE = os.path.join(LIBRES, "planetas/mapas/earth_blue_marble_ng_equirect.jpg")
W, H = 4096, 2048


def ruido(beta, semilla):
    """Ruido fractal periódico 0…1 (espectro 1/f^beta) del tamaño del mapa."""
    r = np.random.default_rng(semilla)
    f = np.fft.rfft2(r.standard_normal((H, W)).astype(np.float32))
    fy = np.fft.fftfreq(H)[:, None]
    fx = np.fft.rfftfreq(W)[None, :]
    rad = np.sqrt(fx * fx + fy * fy)
    rad[0, 0] = 1
    f *= rad ** (-beta / 2)
    f[0, 0] = 0
    n = np.fft.irfft2(f, s=(H, W)).astype(np.float32)
    lo, hi = np.percentile(n, [0.5, 99.5])
    return np.clip((n - lo) / (hi - lo), 0, 1)


def suave(x, a, b):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def c(r, g, b):
    return np.array([r, g, b], np.float32) / 255


def mezcla(a, b, t):
    return a * (1 - t[..., None]) + b * t[..., None]


# Parámetros por bioma. Colores tomados del globo original (extracted/assets/planet_globes/biome_<bioma>.png) y de la descripción del bioma.
MUNDOS = {
    "earth": dict(  # templado, parecido al Terran pero con otra forma y más tierra firme
        semilla=1100, tierra=0.34, formas=[(3.5, 0.6), (2.8, 0.3), (2.2, 0.1)], hum=0.66, aridez=0.45, continental=0.35,
        hielo=0.90, det=1.0, sat=1.08,
        mar=(c(5, 24, 72), c(12, 58, 122), c(34, 118, 160)), plataforma=(9, 0.55), bancos=0.0,
        tierra_col=dict(selva=c(26, 82, 38), bosque=c(52, 98, 46), pradera=c(122, 130, 72), desierto=c(198, 170, 112),
                        tundra=c(120, 116, 98), roca=c(122, 110, 100), nieve=c(238, 242, 248)),
        nubes=dict(umbral=0.58, banda=0.06, alfa=0.88)),
    "gaia": dict(  # exuberante: casi sin desiertos ni hielo, verdes intensos y mares verdeazulados
        semilla=2200, tierra=0.40, formas=[(3.0, 0.55), (2.6, 0.3), (2.1, 0.15)], hum=0.95, aridez=0.05, continental=0.0,
        hielo=2.0, det=1.0, sat=1.2,
        mar=(c(4, 40, 70), c(10, 100, 126), c(44, 196, 188)), plataforma=(14, 0.65), bancos=0.25,
        tierra_col=dict(selva=c(10, 104, 48), bosque=c(30, 146, 58), pradera=c(98, 182, 64), desierto=c(172, 178, 92),
                        tundra=c(70, 150, 96), roca=c(84, 130, 80), nieve=c(232, 246, 240)),
        nubes=dict(umbral=0.60, banda=0.05, alfa=0.82)),
    "tropical": dict(  # archipiélagos y continentes pequeños, selva oscura y mares turquesa cálidos
        semilla=3300, tierra=0.27, formas=[(2.9, 0.55), (2.4, 0.35), (1.9, 0.1)], hum=0.88, aridez=0.05, continental=0.15,
        hielo=2.0, det=1.0, sat=1.15,
        mar=(c(4, 38, 88), c(8, 96, 150), c(40, 208, 204)), plataforma=(26, 0.85), bancos=0.55,
        tierra_col=dict(selva=c(8, 76, 36), bosque=c(22, 108, 44), pradera=c(86, 140, 56), desierto=c(190, 170, 100),
                        tundra=c(70, 120, 80), roca=c(104, 98, 84), nieve=c(232, 240, 236)),
        nubes=dict(umbral=0.56, banda=0.05, alfa=0.85)),
    "grassland": dict(  # pangea: más tierra que mar, praderas doradas y olivas con bosques sueltos
        semilla=4400, tierra=0.56, formas=[(4.1, 0.65), (3.0, 0.25), (2.2, 0.1)], hum=0.58, aridez=0.30, continental=0.45,
        hielo=0.93, det=1.0, sat=1.12,
        mar=(c(6, 30, 80), c(14, 70, 130), c(48, 132, 160)), plataforma=(10, 0.5), bancos=0.0,
        tierra_col=dict(selva=c(48, 98, 40), bosque=c(72, 112, 50), pradera=c(142, 152, 66), desierto=c(176, 160, 92),
                        tundra=c(138, 136, 96), roca=c(150, 142, 92), nieve=c(236, 240, 246)),
        nubes=dict(umbral=0.63, banda=0.05, alfa=0.80)),
}


def detalle_nasa():
    """Frecuencias altas y medias (relieve y moteado de vegetación) de una ventana de Eurasia del Blue Marble: media cero, RGB."""
    src = Image.open(FUENTE).convert("RGB").resize((W, H), Image.LANCZOS)
    a = np.asarray(src).astype(np.float32) / 255
    ventana = a[250:800, 2300:3600]            # lon ≈ 25…145 E, lat ≈ 65…20 N: casi todo tierra firme
    tierra = (np.linalg.norm(ventana - c(11, 10, 50), axis=2) > 0.07).astype(np.float32)

    def blur(x, s):  # convolución normalizada: el mar (Caspio, Aral) no contamina la tierra vecina
        return ndi.gaussian_filter(x * tierra[..., None], (s, s, 0), mode="reflect") / np.maximum(ndi.gaussian_filter(tierra, s, mode="reflect"), 1e-3)[..., None]

    b4, b24 = blur(ventana, 4), blur(ventana, 24)
    d = ((ventana - b4) + 0.6 * (b4 - b24)) * tierra[..., None]
    return d


def muestrear(parche, escala, ox, oy, trans=False):
    """Parche repetido en espejo (sin costuras) sobre todo el mapa."""
    ph, pw = parche.shape[:2]
    yy, xx = np.mgrid[0:H, 0:W]
    if trans:
        xx, yy = yy * 2, xx // 2
    ix = ((xx * escala + ox) % (2 * pw)).astype(np.int32)
    iy = ((yy * escala + oy) % (2 * ph)).astype(np.int32)
    ix = np.where(ix >= pw, 2 * pw - 1 - ix, ix)
    iy = np.where(iy >= ph, 2 * ph - 1 - iy, iy)
    return parche[iy, ix]


def generar(nombre, p, parche):
    s = p["semilla"]
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    lat = (yy / H - 0.5) * np.pi
    lat_abs = np.abs(lat) / (np.pi / 2)

    # 1. Continentes inventados: ruido fractal + deformación para costas fractales; el umbral fija la fracción de tierra
    forma = sum(w * ruido(beta, s + i) for i, (beta, w) in enumerate(p["formas"]))
    wx = (ruido(2.8, s + 20) - 0.5) * 70
    wy = (ruido(2.8, s + 21) - 0.5) * 70
    forma = ndi.gaussian_filter(ndi.map_coordinates(forma, [yy + wy, (xx + wx) % W], order=1, mode="wrap"), 2.0, mode="wrap")
    tierra_dura = forma > np.percentile(forma, 100 * (1 - p["tierra"]))
    # sin islotes ni lagos diminutos: costas limpias y continuas
    for valor, minimo in ((True, 700), (False, 500)):
        lab, n_lab = ndi.label(tierra_dura == valor)
        tam = np.bincount(lab.ravel())
        chicos = np.isin(lab, np.nonzero(tam < minimo)[0]) & (tierra_dura == valor)
        tierra_dura = np.where(chicos, not valor, tierra_dura)
    oceano_dura = ~tierra_dura
    oc = ndi.gaussian_filter(oceano_dura.astype(np.float32), 0.9)
    ti = 1 - oc
    d_ti = ndi.distance_transform_edt(tierra_dura).astype(np.float32)   # px hasta la costa, dentro de la tierra
    d_oc = ndi.distance_transform_edt(oceano_dura).astype(np.float32)   # px hasta la costa, dentro del mar

    # 2. Océano: plataforma costera, bancos poco profundos, profundidad y corrientes
    prof, med, som = p["mar"]
    anch, amp = p["plataforma"]
    plat = np.clip(np.exp(-d_oc / anch) * amp + np.exp(-d_oc / 80) * 0.16, 0, 1)
    plat = np.clip(plat + p["bancos"] * suave(ruido(3.2, s + 30), 0.5, 0.7) * np.exp(-d_oc / 220), 0, 1)
    t_prof = 0.85 * suave(ruido(3.3, s + 31), 0.3, 0.7)
    mar = mezcla(mezcla(np.broadcast_to(prof, (H, W, 3)), np.broadcast_to(med, (H, W, 3)), t_prof), np.broadcast_to(som, (H, W, 3)), plat)
    mar *= (0.93 + 0.14 * ruido(1.8, s + 32))[..., None]

    # 3. Tierra: clima → paleta, relieve sombreado y detalle de la NASA
    alt = 0.25 * suave(d_ti, 0, 260) + 0.75 * (1 - np.abs(2 * ruido(2.6, s + 40) - 1)) ** 2 * suave(d_ti, 10, 120)  # cordilleras ridged
    alt = ndi.gaussian_filter(alt, 1.2)
    temp = np.cos(lat) - 0.40 * alt
    seca = np.exp(-(((np.abs(lat) - 0.44) / 0.20) ** 2))  # cinturón árido hacia 25° de latitud
    hum = (p["hum"] + 0.55 * (ruido(3.0, s + 41) - 0.5) - p["aridez"] * 0.55 * seca
           - p["continental"] * 0.30 * suave(d_ti, 150, 520) + 0.12 * np.cos(lat * 2))
    tc = p["tierra_col"]
    col_ti = np.broadcast_to(tc["desierto"], (H, W, 3)).copy()
    col_ti = mezcla(col_ti, np.broadcast_to(tc["pradera"], (H, W, 3)), suave(hum, 0.25, 0.50))
    col_ti = mezcla(col_ti, np.broadcast_to(tc["bosque"], (H, W, 3)), suave(hum, 0.45, 0.70))
    col_ti = mezcla(col_ti, np.broadcast_to(tc["selva"], (H, W, 3)), suave(hum, 0.62, 0.85) * suave(temp, 0.55, 0.85))
    col_ti = mezcla(col_ti, np.broadcast_to(tc["tundra"], (H, W, 3)), 1 - suave(temp, 0.22, 0.45))
    col_ti = mezcla(col_ti, np.broadcast_to(tc["roca"], (H, W, 3)), 0.85 * suave(alt, 0.45, 0.80))
    col_ti *= (0.84 + 0.32 * ruido(2.0, s + 42))[..., None]                 # manchas de vegetación a gran escala
    rel = ndi.gaussian_filter(alt, 2.0)                                      # relieve sombreado con luz del noroeste
    sombreado = (ndi.sobel(rel, axis=1) + ndi.sobel(rel, axis=0)) * 0.9
    col_ti *= (1 + np.clip(sombreado, -0.5, 0.5) * 1.1)[..., None]
    det = 0.7 * muestrear(parche, 1.0, s % 700, s % 300) + 0.5 * muestrear(parche, 0.55, 421 + s % 500, 133, trans=True)
    det = np.clip(det, -0.30, 0.10)   # los destellos claros (nubes y nieve de la foto) no manchan la tierra
    col_ti = np.clip(col_ti + p["det"] * det, 0, 1)
    lum = col_ti.mean(axis=2, keepdims=True)
    col_ti = np.clip(lum + (col_ti - lum) * p["sat"], 0, 1)

    col = mar * oc[..., None] + col_ti * ti[..., None]

    # 4. Hielo polar (en tierra y mar), con borde irregular
    if p["hielo"] < 1.5:
        borde = lat_abs + 0.07 * (ruido(2.4, s + 50) - 0.5)
        hielo = suave(borde, p["hielo"], p["hielo"] + 0.07)
        blanco_hielo = np.broadcast_to(c(236, 244, 250), (H, W, 3)) * (0.9 + 0.1 * ruido(1.5, s + 51))[..., None]
        col = mezcla(col, blanco_hielo, hielo * np.where(tierra_dura, 0.95, 0.85))

    # 5. Nubes en remolino con sombra proyectada (como el Terran)
    n = p["nubes"]
    dx = (ruido(3.2, s + 60) - 0.5) * 420
    dy = (ruido(3.2, s + 61) - 0.5) * 220
    base = ruido(2.5, s + 62) * 0.6 + ruido(2.0, s + 63) * 0.4
    base = np.clip(base - ndi.gaussian_filter(base, 260, mode="wrap") + 0.5, 0, 1)
    nub = ndi.map_coordinates(base, [yy + dy, (xx + dx) % W], order=1, mode="wrap")
    umbral = n["umbral"] - n["banda"] * (0.5 + 0.5 * np.cos(lat * 4 + 0.6))
    dens = ndi.gaussian_filter(suave(nub, umbral - 0.02, umbral + 0.22), 1.2)
    dens *= 0.65 + 0.35 * suave(ruido(2.4, s + 64), 0.25, 0.6)
    sombra = ndi.shift(dens, (10, 14), order=1, mode="wrap")
    col *= (1 - 0.32 * sombra * (1 - dens))[..., None]
    alfa = np.clip(dens * n["alfa"], 0, 1)[..., None]
    col = col * (1 - alfa) + np.array([0.97, 0.98, 1.0], np.float32) * (0.86 + 0.14 * ruido(2.2, s + 65))[..., None] * alfa

    salida = os.path.join(LIBRES, "variaciones/mapas", f"{nombre}_realista.jpg")
    Image.fromarray((np.clip(col, 0, 1) * 255 + 0.5).astype(np.uint8)).save(salida, quality=93)
    print("Listo:", salida, f"tierra={tierra_dura.mean():.2f}")


if __name__ == "__main__":
    nombres = sys.argv[1:] or list(MUNDOS)
    parche = detalle_nasa()
    for nombre in nombres:
        generar(nombre, MUNDOS[nombre], parche)
