#!/usr/bin/env python3
"""Dibuja el ícono de la app desde cero (Hatysa sobre el limbo de un planeta) y lo deja en MooMac/Recursos/AppIcon.icns.

  python -I tools/generar_icono.py        (numpy y Pillow)
"""
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image

SALIDA = Path(__file__).resolve().parents[1] / "MooMac/Recursos/AppIcon.icns"
N = 2048            # se dibuja al doble y se reduce
LADO = 824 / 1024   # la plantilla de íconos de macOS deja margen
yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
X, Y = (xx - N / 2) / (N / 2), (yy - N / 2) / (N / 2)
marco = (np.abs(X / LADO) ** 4.6 + np.abs(Y / LADO) ** 4.6) ** (1 / 4.6)


def rgb(*c):
    return np.array(c, np.float32)


def suave(d):
    """Borde de una figura a partir de su distancia con signo, sin dientes."""
    return np.clip(d * N * .35 + .5, 0, 1)


def ruido(semilla, base=3):
    r, a, amp = np.random.default_rng(semilla), np.zeros((N, N), np.float32), 1
    for o in range(6):
        k = base * 2 ** o + 1
        a += amp * np.asarray(Image.fromarray(r.random((k, k)).astype(np.float32)).resize((N, N), Image.BICUBIC))
        amp *= .55
    a -= a.min()
    return a / a.max()


def cielo(cx, cy, tinte):
    img = rgb(.012, .022, .055) + (1 - (Y + 1) / 2)[..., None] * rgb(.012, .03, .07)
    nebulosa = np.exp(-((X - cx) ** 2 + (Y - cy) ** 2) * 2.4) * np.clip((ruido(3) * .6 + ruido(9) * .4 - .32) * 2.3, 0, 1.2)
    img += (nebulosa * .62)[..., None] * tinte
    r = np.random.default_rng(7)
    for _ in range(90):
        (x, y), s = r.uniform(-.78, .78, 2), r.uniform(.0012, .0032)
        img += (np.exp(-((X - x) ** 2 + (Y - y) ** 2) / (s * s)) * r.uniform(.25, .8))[..., None]
    return img * .72


def planeta(img, cx, cy, radio, sx, sy):
    """El limbo iluminado desde (sx, sy), con nubes y atmósfera."""
    d = np.sqrt((X - cx) ** 2 + (Y - cy) ** 2)
    dentro = suave(radio - d)[..., None]
    lx, ly = sx - cx, sy - cy
    luz = np.clip(((X - cx) * lx + (Y - cy) * ly) / (np.maximum(d, 1e-4) * np.hypot(lx, ly)), 0, 1)
    alto = Image.fromarray(ruido(21, 4)).resize((N, N * 3 // 2), Image.BICUBIC)
    nubes = np.clip((np.asarray(alto)[N // 4:N // 4 + N] - .38) * 2.6, 0, 1)[..., None]
    dia = (np.clip((d / radio - .5) / .5, 0, 1) ** 2.6 * luz ** 2.2)[..., None]
    suelo = dia * (rgb(.03, .17, .42) * (1 - nubes) + rgb(.36, .62, .86) * nubes) * 1.15 + rgb(.004, .010, .024)
    aire = np.exp(-np.abs(d - radio) / .012) * luz ** 3 + np.exp(-np.clip(d - radio, 0, 9) / .07) * (d > radio) * luz ** 4 * .45
    return img * (1 - dentro) + suelo * dentro + aire[..., None] * rgb(.42, .74, 1)


def estrella(img, x, y, r):
    dx, dy = X - x, Y - y
    d = np.sqrt(dx * dx + dy * dy) + 1e-5
    img = img + (np.exp(-(d / (r * .55)) ** 1.15) * .9 + np.exp(-(d / (r * 1.6)) ** 1.2) * .35)[..., None] * rgb(.62, .80, 1)
    for a, b, largo in ((dx, dy, r * 1.15), (dy, dx, r * 1.7)):
        ancho = r * .085 * np.clip(1 - np.abs(b) / largo, 0, 1) ** 1.7
        img = img + (suave(ancho - np.abs(a)) * (np.abs(b) < largo))[..., None] * 1.2
    return img + np.clip((r * .17 - d) * N * .3 + .5, 0, 1)[..., None] * 1.5


def icono():
    sx, sy = .22, -.27
    img = estrella(planeta(cielo(.05, -.35, rgb(.30, .20, .62)), -.16, 1.02, 1.02, sx, sy), sx, sy, .31)
    img = np.clip(1 - np.exp(-np.clip(img, 0, None) * 1.25), 0, 1) ** (1 / 1.35)
    filo = np.clip(1 - np.abs(marco - .992) / .008, 0, 1) * np.clip(.55 - Y * .6, 0, 1) * .28
    color = Image.fromarray((np.clip(img + filo[..., None], 0, 1) * 255 + .5).astype(np.uint8)).resize((1024, 1024), Image.LANCZOS)
    forma = Image.fromarray((np.clip((1 - marco) * N * .4 + .5, 0, 1) * 255 + .5).astype(np.uint8)).resize((1024, 1024), Image.LANCZOS)
    color.putalpha(forma)
    return color


if __name__ == "__main__":
    im = icono()
    with tempfile.TemporaryDirectory() as t:
        d = Path(t) / "AppIcon.iconset"
        d.mkdir()
        for s in (16, 32, 128, 256, 512):
            im.resize((s, s), Image.LANCZOS).save(d / f"icon_{s}x{s}.png")
            im.resize((2 * s, 2 * s), Image.LANCZOS).save(d / f"icon_{s}x{s}@2x.png")
        subprocess.run(["iconutil", "-c", "icns", str(d), "-o", str(SALIDA)], check=True)
    print(SALIDA)
