"""Mapas de los planetas: cada bioma sale de un mundo real distinto y ya lleva su color final (el shader no lo vuelve a teñir).

  ~/Builds/MOO2016/venv/bin/python -I tools/mundos_nasa.py [bioma ...]      (MAPAS_OUT=<carpeta> para no tocar libres/app/mapas)

  arid Marte · desert Titán (sus mares de dunas) · barren Mercurio · cavernous Calisto · tundra Europa · toxic Ío · inferno Venus ·
  volcanic Encélado (sus fracturas, como grietas de lava) · radiated Ceres (sus manchas brillantes) · orion Ganímedes ·
  gas_giant Júpiter, _2 Saturno, _3 Neptuno, _4 Urano (Hubble OPAL)
  coral_world, dark_swamp, forest y mountainous (de 5X) con el mismo generador o con ruido; cybernetic, la Luna forrada de placas ·
  <bioma>_2, _3… otros mundos del mismo tipo (Gaia 4; Terran, barren y dark_swamp 3; el resto 2): los rocosos salen de otro mundo real
  (la Luna, Jápeto, Dione, Rea, Tetis, Mimas, Encélado, Ganímedes…) con los mismos colores; los demás, del generador con otra semilla ·
  sun la superficie del Sol en 304 Å (STEREO + SDO) y sun_corona su corona en 171 Å (SDO), en gris: el mapa las tiñe según la estrella
  y los mundos con mar (earth, terran, gaia, tropical, grassland, swamp, ocean) de generar_mundos.py, con continentes al azar.
"""
import importlib.util
import os
import sys
from functools import partial

import cv2
import numpy as np
from PIL import Image

Image.MAX_IMAGE_PIXELS = None
AQUI = os.path.dirname(os.path.abspath(__file__))
LIBRES = os.path.expanduser("~/Builds/MOO2016/libres")
OUT = os.environ.get("MAPAS_OUT") or LIBRES + "/app/mapas"
W, H = 2048, 1024


def _mod(nombre):
    s = importlib.util.spec_from_file_location(nombre, f"{AQUI}/{nombre}.py")
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


rep = _mod("reparar_mapas_libres")
blur = rep._blur


def cargar(ruta, w=W):
    return np.array(Image.open(f"{LIBRES}/{ruta}").convert("RGB").resize((w, w // 2), Image.LANCZOS))


def mapa(cuerpo, arreglo=None):
    im = cargar(f"planetas/mapas/{cuerpo}_equirect.jpg")
    return (rep.reparar(arreglo, im)[0] if arreglo else im).astype(np.float32) / 255


def luna(pia):
    """Mapas globales de las lunas de Saturno (Cassini), en gris: su color depende de la fase con que se tomó cada foto."""
    return lum(cargar(f"ronda36/lunas/PIA{pia}.jpg").astype(np.float32) / 255)


def lum(a):
    return a @ np.array([0.299, 0.587, 0.114], np.float32) if a.shape[-1] == 3 else a


def niveles(y, lo=1, hi=99, gamma=1.0, plano=0, local=0.0):
    """0…1 entre los percentiles; `plano` quita las diferencias de brillo más anchas que esos píxeles (uniones de fotos)."""
    if plano:
        y = y - blur(y, plano) + y.mean()
    if local:
        y = y + local * (y - blur(y, 14))
    a, b = np.percentile(y, [lo, hi])
    return np.clip((y - a) / (b - a), 0, 1) ** gamma


def rampa(y, *paradas):
    """Color por brillo: paradas (posición, (r, g, b))."""
    xs = [p for p, _ in paradas]
    return np.stack([np.interp(y, xs, [c[i] / 255 for _, c in paradas]) for i in range(3)], -1).astype(np.float32)


def suave(x, a, b):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def ruido(beta, semilla, w=W, h=H):
    r = np.random.default_rng(semilla)
    f = np.fft.rfft2(r.standard_normal((h, w)).astype(np.float32))
    rad = np.sqrt((np.fft.rfftfreq(w)[None] * 1) ** 2 + (np.fft.fftfreq(h)[:, None]) ** 2)
    rad[0, 0] = 1
    f *= rad ** (-beta / 2)
    f[0, 0] = 0
    n = np.fft.irfft2(f, s=(h, w)).astype(np.float32)
    lo, hi = np.percentile(n, [0.5, 99.5])
    return np.clip((n - lo) / (hi - lo), 0, 1)


LAT = np.abs(np.linspace(-1, 1, H))[:, None].astype(np.float32)      # 0 ecuador … 1 polo


def mezcla(a, b, t):
    return a * (1 - t[..., None]) + np.asarray(b, np.float32) * t[..., None]


def casquete(col, desde, color, semilla, irregular=0.10):
    """Hielo polar con borde irregular; tapa también los polos rotos de los mosaicos."""
    n = ruido(2.4, semilla)
    t = suave(LAT + irregular * (n - 0.5), desde, desde + 0.035)
    return mezcla(col, np.array(color, np.float32) / 255 * (0.86 + 0.14 * ruido(1.6, semilla + 1))[..., None], t)


# --- Mundos rocosos ---

def arid(v=1):
    if v == 2:      # Jápeto: medio mundo oscuro y medio claro
        y = niveles(luna(18436), 1, 99, gamma=0.8, local=0.5)
        m = np.repeat(y[..., None], 3, 2) * np.array((0.86, 0.50, 0.34), np.float32)
    else:
        m = mapa("mars_viking_clrmosaic")
        y = niveles(lum(m), 2, 98, gamma=0.72, local=0.5)
    col = rampa(y, (0, (58, 26, 20)), (0.35, (138, 62, 36)), (0.65, (204, 104, 58)), (1, (246, 176, 122)))
    return casquete(col * 0.8 + m * 0.2, 0.835, (250, 240, 234), 10 + v)


def desert(v=1):
    if v == 2:      # Venus sin su fuego: tierras altas claras entre mares de arena
        y = niveles(lum(mapa("venus_magellan_colorized", "inferno")), 1, 99, gamma=0.9, local=0.4)
    else:
        y = niveles(lum(rep_titan()), 1, 99, gamma=1.1, plano=520, local=0.6)
    # Dunas: hileras finas en las tierras bajas, como las que vio el radar de Cassini
    yy = np.arange(H, dtype=np.float32)[:, None]
    franja = 0.5 + 0.5 * np.sin(yy * 0.62 + 26 * ruido(2.8, 20 + v) + 5 * ruido(2.0, 21 + v))
    bajo = 1 - suave(y, 0.25, 0.65)
    y = np.clip(y + (franja - 0.5) * 0.30 * bajo, 0, 1)
    return rampa(y, (0, (96, 54, 18)), (0.35, (184, 120, 44)), (0.7, (238, 194, 104)), (1, (255, 238, 186)))


def rep_titan():
    im = cargar("planetas/mapas/titan_cassini_iss_equirect.jpg")
    r = rep.reparar("swamp", im)[0]
    return _mod("coser_mosaico").coser(r).astype(np.float32) / 255


def barren(v=1):
    if v == 2:
        y = niveles(lum(mapa("moon_lroc_color")), 0.5, 99.7, local=0.7)
    elif v == 3:    # Dione, con sus acantilados de hielo claros
        y = niveles(blur(luna(18434), 1.0), 1, 99.6, gamma=0.8, plano=150)
    else:
        y = niveles(lum(mapa("mercury_messenger_clrmosaic", "barren")), 1, 99.5, local=0.7)
    return rampa(y, (0, (34, 36, 42)), (0.45, (112, 114, 120)), (0.8, (182, 184, 188)), (1, (250, 250, 250)))


def cavernous(v=1):
    if v == 2:      # Mimas, con su cráter gigante
        y = niveles(luna(18437), 1, 99.7, plano=150, local=0.4)
    else:
        y = niveles(lum(mapa("callisto_galileo_voyager", "cavernous")), 1, 99.7, gamma=0.8, plano=150, local=0.8)
    return rampa(y, (0, (20, 12, 30)), (0.3, (58, 38, 74)), (0.62, (118, 84, 136)), (0.85, (190, 156, 204)), (1, (250, 236, 255)))


def tundra(v=1):
    if v == 2:      # Encélado, con las grietas azules que se ven en su mapa de color
        m = cargar("ronda36/lunas/PIA18435.jpg").astype(np.float32) / 255
        y = niveles(lum(m), 1, 99, plano=200, local=0.3) ** 0.8
        azul = m[..., 2] * 0.5 + m[..., 1] * 0.5 - m[..., 0]
        grieta = suave(blur(azul, 1.0) - blur(azul, 60), 0.03, 0.11)
        col = rampa(y, (0, (104, 158, 190)), (0.4, (184, 218, 234)), (0.75, (236, 247, 252)), (1, (255, 255, 255)))
        return casquete(mezcla(col, np.array((28, 112, 170), np.float32) / 255, grieta * 0.85), 0.9, (252, 254, 255), 33)
    m = mapa("europa_galileo_voyager", "tundra")
    l = lum(m)
    y = niveles(blur(l, 1.6), 1, 99, plano=200) ** 0.7
    fino = blur(l, 1.2) - blur(l, 12)
    # Solo las grietas: promedio a lo largo de una recta en cada dirección, para que el punteado del mosaico no cuente
    grieta = np.zeros_like(l)
    for k in range(12):
        t = np.pi * k / 12
        linea = np.zeros((41, 41), np.float32)
        cv2.line(linea, *[(round(20 + s * 20 * np.cos(t)), round(20 + s * 20 * np.sin(t))) for s in (-1, 1)], 1.0)
        grieta = np.maximum(grieta, cv2.filter2D(np.clip(-fino, -0.05, 0.05), -1, linea / linea.sum()))
    grieta = suave(grieta, 0.013, 0.036)
    col = rampa(y, (0, (120, 176, 204)), (0.4, (188, 222, 236)), (0.75, (236, 247, 252)), (1, (255, 255, 255)))
    col = mezcla(col, np.array((52, 116, 164), np.float32) / 255, grieta * 0.85)
    return casquete(col, 0.86, (252, 254, 255), 31)


def toxic(v=1):
    m = mapa("ganymede_galileo_voyager_clr", "orion") if v == 2 else mapa("io_galileo_voyager_clrmerge")
    y = niveles(lum(m), 1, 99, local=0.5)
    acido = rampa(y, (0, (36, 44, 8)), (0.3, (92, 134, 16)), (0.65, (160, 214, 34)), (1, (240, 255, 150)))
    col = m * 0.22 + acido * 0.78
    rojo = suave(m[..., 0] - m[..., 1], 0.10, 0.24)                    # los anillos rojos de Pelé, en verde veneno
    return mezcla(col, np.array((52, 128, 34), np.float32) / 255, rojo * 0.35)


def inferno(v=1):
    m = mapa("io_galileo_voyager_clrmerge") if v == 2 else mapa("venus_magellan_colorized", "inferno")
    y = niveles(lum(m), 1, 99, local=0.5)
    return rampa(y, (0, (70, 6, 2)), (0.3, (156, 26, 6)), (0.6, (232, 78, 14)), (0.85, (255, 164, 40)), (1, (255, 240, 170)))


def volcanic(v=1):
    s = 40 * v      # semillas de las grietas
    m = luna(18434) if v == 2 else lum(mapa("enceladus_cassini"))
    borde = np.sqrt(cv2.Sobel(blur(m, 1.0), cv2.CV_32F, 1, 0) ** 2 + cv2.Sobel(blur(m, 1.0), cv2.CV_32F, 0, 1) ** 2)
    roca = niveles(m, 1, 99)
    n = ruido(2.6, s + 1)
    zona = suave(n, 0.42, 0.72)
    # Grietas entre placas: las curvas de nivel de un ruido, con el ancho medido en píxeles para que no se hagan manchas
    a, b = ruido(3.3, s + 2), ruido(3.1, s + 3)

    def curvas(q, cortes, ancho):
        q = blur(q, 1.5).astype(np.float32)
        cuesta = np.sqrt(cv2.Sobel(q, cv2.CV_32F, 1, 0, scale=0.125) ** 2 + cv2.Sobel(q, cv2.CV_32F, 0, 1, scale=0.125) ** 2) + 2e-4
        return np.max([1 - suave(np.abs(q - k) / cuesta, ancho * 0.4, ancho) for k in cortes], axis=0)

    ancho = 2.2 + 3.6 * ruido(2.2, s + 5)
    calor = np.maximum(curvas(a, (0.3, 0.42, 0.54, 0.66), ancho) * suave(n, 0.22, 0.45), curvas(b, (0.36, 0.48, 0.6), ancho * 0.6) * zona * 0.85)
    calor = np.clip(calor + niveles(borde, 70, 99.6) ** 1.6 * 0.12, 0, 1).astype(np.float32)
    calor = calor.astype(np.float32)
    halo = np.clip(blur(calor, 7) * 1.5, 0, 1)
    col = rampa(roca * 0.6 + n * 0.4, (0, (10, 9, 11)), (0.6, (46, 40, 42)), (1, (92, 82, 80)))
    col = mezcla(col, np.array((120, 20, 4), np.float32) / 255, halo * 0.6)
    fuego = rampa(np.clip(calor * (0.7 + 0.6 * b), 0, 1), (0, (150, 24, 4)), (0.5, (255, 96, 12)), (1, (255, 226, 120)))
    t = suave(calor, 0.25, 0.75)[..., None]
    return col * (1 - t) + fuego * t


def radiated(v=1):
    m = blur(luna(18439), 1.0) if v == 2 else lum(mapa("ceres_dawn_fc", "radiated"))
    y = np.clip(niveles(m, 1, 99.8, local=1.2) * 0.75 + (ruido(3.0, 50 + v) - 0.5) * 0.45, 0, 1)
    return rampa(y, (0, (20, 5, 20)), (0.4, (60, 16, 46)), (0.7, (106, 32, 80)), (1, (196, 116, 176)))


def orion(v=1):
    m = mapa("venus_magellan_colorized", "inferno") if v == 2 else mapa("ganymede_galileo_voyager_clr", "orion")
    y = niveles(lum(m), 1, 99.3, plano=300, local=0.5)
    return rampa(y, (0, (4, 40, 44)), (0.35, (20, 104, 92)), (0.65, (70, 178, 140)), (0.88, (178, 236, 200)), (1, (255, 255, 236)))


# --- Gigantes gaseosos: franjas reales por latitud y la turbulencia de Júpiter ---

def jupiter():
    m = cargar("planetas/mapas/jupiter_cassini_cylindrical_map.jpg").astype(np.float32) / 255
    y = lum(m)[..., None]
    m = np.clip(y + (m - y) * 1.45, 0, 1)
    return np.clip((m - 0.5) * 1.18 + 0.47, 0, 1)


def turbulencia():
    y = lum(cargar("planetas/mapas/jupiter_cassini_cylindrical_map.jpg").astype(np.float32) / 255)
    return y - blur(y, 24)


def zonal(ruta, validas):
    """Color medio por latitud de un mapa OPAL, sin los huecos del borde."""
    a = np.array(Image.open(f"{LIBRES}/ronda36/opal/{ruta}.tif").convert("RGB")).astype(np.float32) / 255
    h = a.shape[0]
    filas = np.linspace(0, 1, h)
    perfil = np.array([np.median(f[(f.min(1) > 0.08)], axis=0) if (f.min(1) > 0.08).sum() > 20 else [np.nan] * 3 for f in a])
    ok = ~np.isnan(perfil[:, 0]) & np.array([any(p <= v <= q for p, q in validas) for v in filas])
    return np.stack([np.interp(np.linspace(0, 1, H), filas[ok], perfil[ok, i]) for i in range(3)], -1).astype(np.float32)


def saturno():
    p = zonal("saturno", [(0.02, 0.46)])
    p = np.concatenate([p[:470], p[:470][::-1]])            # el anillo tapa el sur en la foto: se refleja el norte
    p = np.stack([np.interp(np.linspace(0, 1, H), np.linspace(0, 1, len(p)), p[:, i]) for i in range(3)], -1)
    y = lum(p)
    y = (y - y.min()) / (y.max() - y.min())
    col = rampa(y, (0, (150, 112, 70)), (0.4, (206, 168, 112)), (0.75, (240, 214, 160)), (1, (255, 242, 206)))[:, None]
    fino = np.interp(np.arange(H), np.arange(0, H, 6), np.random.default_rng(5).normal(0, 0.028, len(np.arange(0, H, 6))))[:, None, None]
    return np.clip(col * 0.90 + fino + turbulencia()[..., None] * 0.22, 0, 1)


def gigante_helado(ruta, validas, paradas, nubes, semilla):
    y = lum(zonal(ruta, validas))
    y = (y - y.min()) / max(y.max() - y.min(), 1e-3)
    onda = np.sin(np.linspace(0, 1, H) * 34 + 1.5) * 0.10
    base = np.clip(y + onda, 0, 1)[:, None] + turbulencia() * 0.55
    col = rampa(np.clip(base, 0, 1), *paradas)
    # Nubes altas de metano, estiradas por el viento
    n = cv2.resize(ruido(2.6, semilla)[:, : W // 8], (W, H), interpolation=cv2.INTER_CUBIC)
    n = n * suave(np.arange(W, dtype=np.float32), 0, 160)[None] + np.roll(n, 700, 1) * (1 - suave(np.arange(W, dtype=np.float32), 0, 160))[None]
    return mezcla(col, np.array((240, 250, 255), np.float32) / 255, suave(n, 0.74, 0.95) * nubes)


def neptuno():
    col = gigante_helado("neptuno", [(0.35, 0.98)], ((0, (14, 34, 128)), (0.5, (34, 86, 206)), (1, (92, 160, 246))), 0.75, 61)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)               # la gran mancha oscura que fotografió Voyager 2
    r = np.sqrt(((xx - 1240) / 105) ** 2 + ((yy - 650) / 44) ** 2)
    return mezcla(col, np.array((8, 18, 84), np.float32) / 255, (1 - suave(r, 0.55, 1.1)) * 0.8)


def urano():
    return gigante_helado("urano", [(0.02, 0.55)], ((0, (104, 196, 206)), (0.6, (160, 226, 230)), (1, (228, 250, 246))), 0.35, 71)


# --- Mundos con mar ---

def ocean(v=1):
    g = _mod("generar_mundos")
    g.MUNDOS["ocean"] = dict(
        semilla=5510 + 1000 * (v - 1), tierra=0.022, formas=[(2.3, 0.5), (2.0, 0.4), (1.8, 0.1)], hum=0.85, aridez=0.05, continental=0.0,
        hielo=0.93, det=1.0, sat=1.15, mar=(g.c(2, 22, 84), g.c(6, 58, 150), g.c(40, 176, 214)), plataforma=(22, 0.7), bancos=0.18,
        tierra_col=dict(selva=g.c(14, 84, 40), bosque=g.c(30, 110, 50), pradera=g.c(96, 142, 66), desierto=g.c(206, 188, 128),
                        tundra=g.c(110, 126, 100), roca=g.c(112, 104, 92), nieve=g.c(238, 244, 250)),
        nubes=dict(umbral=0.53, banda=0.07, alfa=0.92))
    return desde_generador(g, "ocean", v)


def swamp(v=1):
    g = _mod("generar_mundos")
    g.MUNDOS["swamp"] = dict(          # tierra baja y anegada: lagunas por todas partes, agua turbia y poca nube
        semilla=6603 + 1000 * (v - 1), tierra=0.62, formas=[(2.2, 0.45), (1.9, 0.35), (1.7, 0.2)], hum=0.80, aridez=0.0, continental=0.0,
        hielo=2.0, det=1.0, sat=1.1, mar=(g.c(10, 30, 26), g.c(26, 56, 40), g.c(92, 108, 52)), plataforma=(12, 0.7), bancos=0.4,
        tierra_col=dict(selva=g.c(34, 58, 22), bosque=g.c(58, 78, 26), pradera=g.c(98, 102, 38), desierto=g.c(118, 98, 52),
                        tundra=g.c(76, 84, 44), roca=g.c(86, 74, 46), nieve=g.c(170, 176, 130)),
        nubes=dict(umbral=0.66, banda=0.04, alfa=0.55))
    return desde_generador(g, "swamp", v)


def grassland(v=1):
    g = _mod("generar_mundos")
    g.MUNDOS["grassland"].update(semilla=4417 + 1000 * (v - 1), tierra=0.68, formas=[(2.9, 0.5), (2.5, 0.35), (2.1, 0.15)])   # praderas con mares repartidos
    return desde_generador(g, "grassland", v)


def terran(v=1):
    g = _mod("generar_mundos")
    g.MUNDOS["terran"] = dict(         # los colores de la Tierra (Blue Marble) con continentes al azar
        semilla=1777 + 1000 * (v - 1), tierra=0.37, formas=[(3.0, 0.5), (2.6, 0.35), (2.2, 0.15)], hum=0.74, aridez=0.62, continental=0.30,
        hielo=0.90, det=1.1, sat=1.15, mar=(g.c(3, 16, 62), g.c(8, 48, 122), g.c(36, 128, 172)), plataforma=(11, 0.6), bancos=0.05,
        tierra_col=dict(selva=g.c(20, 74, 26), bosque=g.c(44, 92, 36), pradera=g.c(120, 124, 60), desierto=g.c(214, 176, 116),
                        tundra=g.c(118, 114, 92), roca=g.c(134, 104, 78), nieve=g.c(240, 244, 250)),
        nubes=dict(umbral=0.56, banda=0.07, alfa=0.92))
    return desde_generador(g, "terran", v)


def gaia(v=1):
    g = _mod("generar_mundos")
    g.MUNDOS["gaia"].update(semilla=2231 + 1000 * (v - 1), tierra=(0.68, 0.52, 0.76, 0.44)[v - 1], formas=[(2.7, 0.5), (2.4, 0.35), (2.0, 0.15)])      # mucha tierra verde
    if v == 4:
        g.MUNDOS["gaia"]["formas"] = [(2.1, 0.5), (1.9, 0.35), (1.7, 0.15)]      # miles de islas
    return desde_generador(g, "gaia", v)


def otra_semilla(nombre, v):
    """Los que hace generar_mundos.py tal cual (earth, tropical), con otros continentes."""
    g = _mod("generar_mundos")
    g.MUNDOS[nombre]["semilla"] += 1000 * (v - 1) + 7
    return desde_generador(g, nombre, v)


def nazin_2():
    return cargar("variaciones/mapas/nazin_neptuno_luces.jpg").astype(np.float32)[::-1] / 255      # el mismo, en espejo: hay uno solo por partida


def desde_generador(g, nombre, v=1):
    salida = nombre if v == 1 else f"{nombre}_{v}"
    g.generar(salida, g.MUNDOS[nombre], g.detalle_nasa())
    return cargar(f"variaciones/mapas/{salida}_realista.jpg", 4096).astype(np.float32) / 255


# --- Los cinco mundos propios de 5X, según su descripción ---

def coral_world(v=1):
    """Mares cálidos y bajos con arrecifes por todo el fondo."""
    g = _mod("generar_mundos")
    g.MUNDOS["coral_world"] = dict(
        semilla=7702 + 1000 * (v - 1), tierra=0.05, formas=[(2.4, 0.5), (2.0, 0.4), (1.8, 0.1)], hum=0.85, aridez=0.05, continental=0.0,
        hielo=2.0, det=1.0, sat=1.1, mar=(g.c(10, 104, 150), g.c(24, 158, 184), g.c(110, 232, 214)), plataforma=(30, 0.9), bancos=0.6,
        tierra_col=dict(selva=g.c(40, 130, 70), bosque=g.c(70, 150, 80), pradera=g.c(150, 180, 100), desierto=g.c(244, 226, 178),
                        tundra=g.c(150, 170, 120), roca=g.c(196, 170, 140), nieve=g.c(250, 240, 220)),
        nubes=dict(umbral=0.66, banda=0.05, alfa=0.7))
    col = desde_generador(g, "coral_world", v)
    w, h = 4096, 2048
    manchas, ramas = ruido(2.6, 81 + 1000 * (v - 1), w, h), 1 - np.abs(ruido(2.3, 82 + 1000 * (v - 1), w, h) * 2 - 1)
    arrecife = suave(manchas, 0.40, 0.56) * (0.45 + 0.55 * suave(ramas, 0.62, 0.95))
    tono = rampa(ruido(2.4, 83 + 1000 * (v - 1), w, h), (0.25, (226, 74, 108)), (0.5, (255, 122, 96)), (0.75, (255, 178, 104)))
    return mezcla(col, tono, arrecife * 0.88)


def dark_swamp(v=1):
    """Pantano bajo una capa espesa de nubes negras: solo se asoma por los claros."""
    g = _mod("generar_mundos")
    g.MUNDOS["dark_swamp"] = dict(
        semilla=8804 + 1000 * (v - 1), tierra=0.6, formas=[(2.2, 0.45), (1.9, 0.35), (1.7, 0.2)], hum=0.8, aridez=0.0, continental=0.0,
        hielo=2.0, det=1.0, sat=1.1, mar=(g.c(6, 26, 30), g.c(16, 58, 58), g.c(70, 130, 96)), plataforma=(12, 0.7), bancos=0.4,
        tierra_col=dict(selva=g.c(44, 84, 40), bosque=g.c(76, 112, 44), pradera=g.c(122, 138, 56), desierto=g.c(120, 104, 60),
                        tundra=g.c(84, 100, 60), roca=g.c(86, 80, 60), nieve=g.c(150, 160, 130)),
        nubes=dict(umbral=2.0, banda=0.04, alfa=0.0))
    col = desde_generador(g, "dark_swamp", v)
    w, h = 4096, 2048
    n = np.clip(ruido(2.7, 91 + 1000 * (v - 1), w, h) * 0.75 + ruido(1.9, 92 + 1000 * (v - 1), w, h) * 0.25, 0, 1)
    n = cv2.GaussianBlur(np.concatenate([n[:, -64:], n, n[:, :64]], 1), (0, 0), sigmaX=7, sigmaY=1.5)[:, 64:-64]
    nube = rampa(n, (0.35, (16, 16, 20)), (0.55, (34, 34, 42)), (0.8, (84, 84, 96)))
    return mezcla(col, nube, suave(n, 0.38, 0.50) * 0.94)


def forest(v=1):
    """Bosque de polo a polo, con lagos y neblina."""
    g = _mod("generar_mundos")
    g.MUNDOS["forest"] = dict(
        semilla=9907 + 1000 * (v - 1), tierra=0.92, formas=[(2.3, 0.45), (2.0, 0.35), (1.8, 0.2)], hum=0.95, aridez=0.0, continental=0.0,
        hielo=0.95, det=1.6, sat=1.15, mar=(g.c(8, 40, 70), g.c(20, 82, 120), g.c(60, 140, 150)), plataforma=(5, 0.4), bancos=0.0,
        tierra_col=dict(selva=g.c(8, 52, 26), bosque=g.c(16, 70, 32), pradera=g.c(44, 98, 40), desierto=g.c(90, 110, 50),
                        tundra=g.c(40, 78, 50), roca=g.c(70, 80, 60), nieve=g.c(236, 242, 246)),
        nubes=dict(umbral=0.62, banda=0.06, alfa=0.75))
    return desde_generador(g, "forest", v)


def mountainous(v=1):
    """Cordilleras largas y nevadas entre mesetas de cultivo."""
    w, h = 4096, 2048
    cresta = 1 - np.abs(ruido(2.9, 101 + 1000 * (v - 1), w, h) * 2 - 1) ** 0.8
    fina = 1 - np.abs(ruido(2.2, 102 + 1000 * (v - 1), w, h) * 2 - 1)
    alto = np.clip(cresta ** 1.9 * (0.72 + 0.5 * fina) + ruido(2.4, 103 + 1000 * (v - 1), w, h) * 0.12, 0, 1.2)
    verde = ruido(2.8, 104 + 1000 * (v - 1), w, h)
    base = mezcla(np.broadcast_to(np.array((150, 128, 88), np.float32) / 255, (h, w, 3)), np.array((92, 118, 62), np.float32) / 255, suave(verde, 0.4, 0.62))
    col = mezcla(base, np.array((104, 84, 70), np.float32) / 255, suave(alto, 0.30, 0.55))
    col = mezcla(col, np.array((62, 54, 54), np.float32) / 255, suave(alto, 0.55, 0.72) * 0.8)
    # Luz rasante propia: el relieve del shader no alcanza a dibujar cordilleras
    sombra = np.clip(1 + (alto - np.roll(np.roll(alto, 3, 1), 3, 0)) * 5, 0.55, 1.35)[..., None]
    col = col * sombra * (0.9 + 0.2 * ruido(1.2, 105 + 1000 * (v - 1), w, h))[..., None]
    col = mezcla(col, np.array((246, 249, 255), np.float32) / 255 * np.clip(sombra, 0.7, 1.05), suave(alto + 0.18 * np.repeat(np.repeat(LAT, 2, 0), w, 1), 0.80, 0.90))
    return mezcla(col, np.array((34, 84, 132), np.float32) / 255, suave(-cresta, -0.12, -0.07))


def cybernetic(v=1):
    """La Luna forrada de placas: sectores por latitud, canales oscuros y las luces de una ciudad que no termina."""
    r = np.random.default_rng(110 + v)
    base = "ronda36/lunas/PIA18438.jpg" if v == 2 else "planetas/mapas/moon_lroc_color_equirect.jpg"
    m = lum(np.asarray(Image.open(f"{LIBRES}/{base}").convert("RGB").resize((4096, 2048), Image.LANCZOS)).astype(np.float32) / 255)
    w, h = 4096, 2048
    y = 0.32 + 0.38 * niveles(m, 1, 99)
    luces = np.zeros((h, w), np.float32)
    for alto, ancho, fuerza, prende in ((128, 256, 0.10, 0.55), (32, 48, 0.09, 0.16)):
        for i in range(h // alto):
            c = np.cos((i + 0.5) / (h // alto) * np.pi - np.pi / 2)
            cols = max(4, round(w / ancho * c))
            borde = np.linspace(0, w, cols + 1).astype(int)
            f = slice(i * alto, (i + 1) * alto)
            for a, b in zip(borde[:-1], borde[1:]):
                y[f, a:b] += r.normal(0, fuerza)
                y[f, a:a + 3] *= 0.55
                if r.random() < prende:
                    luces[f, a + 1:a + 3] = r.uniform(0.5, 1)
                if r.random() < prende:
                    luces[i * alto + 1:i * alto + 3, a:b] = r.uniform(0.5, 1)
            y[i * alto:i * alto + 3] *= 0.55
    focos = (r.random((h // 4, w // 4)) > 0.985).astype(np.float32) * suave(ruido(2.4, 112 + 1000 * (v - 1), w // 4, h // 4), 0.45, 0.7)
    luces = np.maximum(luces * suave(ruido(2.4, 113 + 1000 * (v - 1), w, h), 0.35, 0.6), cv2.resize(focos, (w, h), interpolation=cv2.INTER_NEAREST)).astype(np.float32)
    col = rampa(np.clip(y, 0, 1), (0, (14, 18, 26)), (0.5, (82, 94, 110)), (1, (190, 204, 220)))
    luces = np.clip(luces + blur(luces, 5) * 0.9, 0, 1)
    return mezcla(col, np.array((70, 226, 255), np.float32) / 255, luces)


# --- Estrellas ---

def sun():
    im = Image.open(f"{LIBRES}/ronda36/sol/sol_304_2012.tif").convert("RGB").resize((W, H), Image.LANCZOS)
    y = lum(np.asarray(im).astype(np.float32) / 255)
    return np.repeat(niveles(y, 0.5, 99.7, plano=300)[..., None], 3, 2)


def sun_corona():
    """La corona desenrollada: x = ángulo, y = altura sobre el borde (1 a 1,24 radios); 0,5 = el brillo medio a esa altura."""
    a = lum(np.asarray(Image.open(f"{LIBRES}/ronda36/sol/sdo_0171.jpg").convert("RGB")).astype(np.float32) / 255)
    ang = np.linspace(0, 2 * np.pi, 1440, endpoint=False, dtype=np.float32)[None]
    r = np.linspace(1.005, 1.24, 96, dtype=np.float32)[:, None] * 813
    p = cv2.remap(a, 1024 + r * np.cos(ang), 1024 + r * np.sin(ang), cv2.INTER_LINEAR)
    p = p / (p.mean(1, keepdims=True) + 0.02) * 0.5
    return np.repeat(np.clip(p, 0, 1)[..., None], 3, 2)


MAPAS = dict(arid=arid, desert=desert, barren=barren, cavernous=cavernous, tundra=tundra, toxic=toxic, inferno=inferno, volcanic=volcanic,
             radiated=radiated, orion=orion, gas_giant=jupiter, gas_giant_2=saturno, gas_giant_3=neptuno, gas_giant_4=urano, ocean=ocean, swamp=swamp, grassland=grassland, gaia=gaia, terran=terran, coral_world=coral_world, dark_swamp=dark_swamp, forest=forest, mountainous=mountainous,
             cybernetic=cybernetic, sun=sun, sun_corona=sun_corona)

# Cuántos mundos hay de cada tipo: tiene que calzar con PlanetSpin.worlds
VERSIONES = dict(gaia=4, terran=3, barren=3, dark_swamp=3, **{b: 2 for b in (
    "arid", "desert", "cavernous", "tundra", "toxic", "inferno", "volcanic", "radiated", "orion", "ocean", "swamp", "grassland",
    "coral_world", "forest", "mountainous", "cybernetic")})
MAPAS.update({f"{b}_{v}": partial(MAPAS[b], v) for b, n in VERSIONES.items() for v in range(2, n + 1)})
MAPAS.update(earth_2=partial(otra_semilla, "earth", 2), tropical_2=partial(otra_semilla, "tropical", 2), nazin_2=nazin_2)

MEDIANOS = {"ocean", "swamp", "coral_world", "dark_swamp", "forest", "mountainous", "cybernetic"}      # 17 MB de textura cada uno en vez de 44
PERIODICOS = {"volcanic", "volcanic_2", "gas_giant_3", "gas_giant_4"}      # ya empalman solos: coser dejaría una mancha


def generar(nombres=None):
    os.makedirs(OUT, exist_ok=True)
    for b in nombres or MAPAS:
        a = (np.clip(MAPAS[b](), 0, 1) * 255 + 0.5).astype(np.uint8)
        if a.shape[1] == W and b not in PERIODICOS:
            a = rep._costura(a.astype(np.float32))
            a = np.clip(a[0] if isinstance(a, tuple) else a, 0, 255).astype(np.uint8)
        im = Image.fromarray(a)
        if b.rstrip("_234") in MEDIANOS:
            im = im.resize((2560, 1280), Image.LANCZOS)
        im.save(f"{OUT}/{b}.jpg", quality=93)
        print(b, a.shape, flush=True)


if __name__ == "__main__":
    generar(sys.argv[1:])
