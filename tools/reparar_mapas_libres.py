"""Repara las texturas equirectangulares libres antes de copiarlas a la app.

Lo llama tools/copias_libres_app.py sobre cada mapa ya reducido a 2048×1024; también se puede correr solo:

  ~/Builds/MOO2016/venv/bin/python -I tools/reparar_mapas_libres.py <entrada.jpg> <salida.jpg> <bioma>

Nunca toca los originales de libres/: recibe un array y devuelve otro. Pasos, por bioma (tabla REPARACION):
  1. Máscara de «sin datos»: negro puro, un color de relleno (franja navy del océano), zonas planas de relleno
     y filas polares con artefactos. Se dilata unos píxeles para tapar el halo de la compresión.
  2. Relleno que conserva la textura: color de fondo por difusión multiescala (convolución normalizada)
     más el detalle fino (paso alto) de otra zona válida: un reflejo sobre el polo con 180° de desfase
     para las franjas polares y, para huecos interiores, la traslación cuyo color de fondo mejor encaja.
     La ganancia del detalle se iguala a la desviación del anillo vecino. Nada de manchas lisas.
  3. Costura 0/360: solo si el salto entre el borde derecho y el izquierdo supera claramente el de dos
     columnas contiguas. Se corrige el escalón de color con una rampa y se funden los bordes con su espejo.
  4. (opcional, por bioma) nivelado de parches de mosaico: ver `nivelar`.
"""
import sys

import cv2
import numpy as np

# ── tabla por bioma ──────────────────────────────────────────────────────────────────────────────
# negro:   luminancia < umbral es «sin datos»;  solo_borde=True limita a lo que toca el borde superior/inferior
# color:   (B,G,R,tol) de relleno plano, solo si toca el borde
# plano:   (desv_max, area_min) zonas de relleno liso (desviación local ≤ desv_max, área ≥ area_min px)
# filas_n / filas_s: filas polares que se regeneran siempre (artefactos de reproyección)
# rects:   [(x0,y0,x1,y1,umbral)] píxeles más oscuros que el umbral dentro del rectángulo
# textura: percentil (0-100) de energía de detalle fino al que se llevan las zonas borrosas del mosaico (ver _igualar_textura)
# dil:     dilatación de la máscara en px
REPARACION = {
    "barren":    dict(negro=26, dil=4, filas_s=96),
    "orion":     dict(negro=14, dil=4),
    "tundra":    dict(negro=14, dil=4, textura=65),
    "cavernous": dict(negro=8, dil=5),
    "radiated":  dict(negro=5, solo_borde=True, dil=6),
    "asteroid":  dict(negro=3, solo_borde=True, dil=2),
    "ocean":     dict(color=(61, 20, 5, 22), dil=6, textura=65),
    "swamp":     dict(negro=22, plano=(0.7, 1500), dil=3),
    "inferno":   dict(rects=[(1640, 940, 1760, 1000, 75), (1210, 12, 1340, 215, 256)], dil=4),
    "toxic":     dict(rects=[(1640, 940, 1760, 1000, 75)], dil=4),
}
# umbral para considerar que hay costura (relación respecto al salto normal entre columnas contiguas)
COSTURA_RATIO = 1.8
COSTURA_MIN = 2.5

W, H = 2048, 1024


def _blur(a, s):
    """Gauss con envoltura horizontal (el mapa es periódico en longitud) y borde replicado en los polos."""
    k = int(3 * s) + 1
    p = np.pad(a, ((0, 0), (k, k)) + ((0, 0),) * (a.ndim - 2), mode="wrap")
    p = cv2.GaussianBlur(p, (0, 0), s, borderType=cv2.BORDER_REPLICATE)
    return p[:, k:-k]


def _norm_blur(img, valid, s):
    v = valid.astype(np.float32)
    num = _blur(img * v[..., None], s)
    den = _blur(v, s)[..., None]
    return num / np.maximum(den, 1e-4), den[..., 0]


def _base_difusa(img, valid):
    """Color de fondo del hueco por difusión multiescala desde los píxeles válidos."""
    out = img.copy()
    hecho = valid.copy()
    for s in (3, 6, 12, 24, 48, 96, 192):
        est, den = _norm_blur(img, valid, s)
        ok = (den > 0.25) & ~hecho
        out[ok] = est[ok]
        hecho |= ok
    if not hecho.all():  # cobertura total inexistente: usa la media
        out[~hecho] = img[valid].mean(0)
    return out


def _mascara(bioma, img):
    cfg = REPARACION.get(bioma, {})
    lum = img.mean(2)
    m = np.zeros(lum.shape, bool)
    borde = np.zeros(lum.shape, bool)
    if "negro" in cfg:
        n = (lum < cfg["negro"]).astype(np.uint8)
        n = cv2.morphologyEx(n, cv2.MORPH_OPEN, np.ones((2, 2), np.uint8)) if cfg.get("abrir") else n
        nlab, lab, st, _ = cv2.connectedComponentsWithStats(n, connectivity=8)
        for i in range(1, nlab):
            x, y, w, h, a = st[i]
            toca = y == 0 or y + h == lum.shape[0]
            if a >= 6 and (toca or not cfg.get("solo_borde")):
                m |= lab == i
    if "color" in cfg:
        b, g, r, tol = cfg["color"]
        d = np.abs(img - np.array([r, g, b], np.float32)).max(2) < tol
        nlab, lab, st, _ = cv2.connectedComponentsWithStats(d.astype(np.uint8), connectivity=8)
        for i in range(1, nlab):
            y, h = st[i, 1], st[i, 3]
            if st[i, 4] >= 500 and (y == 0 or y + h == lum.shape[0]):
                m |= lab == i
    if "plano" in cfg:
        desv_max, area_min = cfg["plano"]
        mu = cv2.blur(lum, (7, 7))
        sd = np.sqrt(np.maximum(cv2.blur(lum * lum, (7, 7)) - mu * mu, 0))
        p = (sd <= desv_max).astype(np.uint8)
        p = cv2.morphologyEx(p, cv2.MORPH_OPEN, np.ones((5, 5), np.uint8))
        nlab, lab, st, _ = cv2.connectedComponentsWithStats(p, connectivity=8)
        for i in range(1, nlab):
            if st[i, 4] >= area_min:
                m |= lab == i
    for (x0, y0, x1, y1, thr) in cfg.get("rects", []):
        sub = lum[y0:y1, x0:x1] < thr
        m[y0:y1, x0:x1] |= sub
    if cfg.get("filas_n"):
        m[: cfg["filas_n"]] = True
    if cfg.get("filas_s"):
        m[-cfg["filas_s"]:] = True
    if m.any() and cfg.get("dil", 0):
        k = cfg["dil"] * 2 + 1
        m = cv2.dilate(m.astype(np.uint8), cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k, k))).astype(bool)
    return m


def _rellenar(img, m, semilla=0):
    """Rellena los píxeles de `m` con fondo difuso + detalle donado. Devuelve (img, nº de componentes)."""
    rng = np.random.default_rng(semilla)
    valid = ~m
    base = _base_difusa(img, valid)
    lp_fill = _blur(base, 12).mean(2)
    lp_don, _ = _norm_blur(img, valid, 12)
    lp_don = lp_don.mean(2)
    hp = img - _norm_blur(img, valid, 4)[0]
    hp[m] = 0
    hp_lum = hp.mean(2)
    detalle = np.zeros_like(img)
    nlab, lab, st, _ = cv2.connectedComponentsWithStats(m.astype(np.uint8), connectivity=8)
    for i in range(1, nlab):
        x0, y0, w, h, area = st[i]
        x1, y1 = x0 + w, y0 + h
        comp = lab[y0:y1, x0:x1] == i
        xs = np.arange(x0, x1)
        ys = np.arange(y0, y1)
        mejor = None  # (score, tipo, yidx, xidx)

        def evalua(yi, xi, bonus=1.0):
            nonlocal mejor
            if yi.min() < 0 or yi.max() >= H:
                return
            cuadro = valid[np.ix_(yi, xi % W)]
            if (~cuadro[comp]).mean() > 0.01:
                return
            sc = np.abs(lp_don[np.ix_(yi, xi % W)][comp] - lp_fill[y0:y1, x0:x1][comp]).mean() * bonus
            if mejor is None or sc < mejor[0]:
                mejor = (sc, yi, xi % W)

        if y0 == 0:  # franja polar norte: reflejo sobre el polo con 180° de desfase
            evalua(2 * y1 - 1 - ys, xs + W // 2, 0.5)
        if y1 == H:  # franja polar sur
            evalua(2 * y0 - 1 - ys, xs + W // 2, 0.5)
        for _ in range(80):
            dy = int(rng.integers(-300, 301))
            dx = int(rng.integers(-W // 2, W // 2))
            if abs(dy) < 2 and abs(dx) < 2:
                continue
            evalua(ys + dy, xs + dx)
        if mejor is None:
            continue  # sin donante válido: queda solo el fondo difuso
        _, yi, xi = mejor
        d = hp[np.ix_(yi, xi)]
        # ganancia: iguala la desviación del detalle con la del anillo vecino
        a = max(y0 - 20, 0), min(y1 + 20, H)
        xa = np.arange(x0 - 20, x1 + 20) % W
        anillo = valid[a[0]:a[1]][:, xa] & ~cv2.dilate(
            np.pad(comp, ((y0 - a[0], a[1] - y1), (20, 20))).astype(np.uint8), np.ones((7, 7), np.uint8)).astype(bool)
        sd_anillo = hp_lum[a[0]:a[1]][:, xa][anillo].std() if anillo.sum() > 30 else None
        sd_don = d.mean(2)[comp].std()
        gan = 1.0
        if sd_anillo is not None and sd_don > 1e-3:
            gan = float(np.clip(sd_anillo / sd_don, 0.6, 1.6))
        sub = detalle[y0:y1, x0:x1]
        sub[comp] = d[comp] * gan
    fill = base + detalle
    alfa = np.clip(_blur(m.astype(np.float32) * 1.0, 1.5), 0, 1)
    # el núcleo de la máscara siempre queda 100 % relleno
    alfa = np.maximum(alfa, cv2.erode(m.astype(np.uint8), np.ones((3, 3), np.uint8)).astype(np.float32))
    return img * (1 - alfa[..., None]) + fill * alfa[..., None], nlab - 1


def _igualar_textura(img, pct, semilla=1):
    """Parches de mosaico: las zonas de baja resolución (borrosas) junto a las nítidas se notan como un marco.
    Se les suma detalle fino de otra zona de la misma imagen, con la energía que les falta hasta el percentil
    `pct` de la imagen (solo se añade lo que falta; lo nítido no se toca). No iguala el brillo: probado con una
    corrección homomórfica y apenas mejoraba, a costa de aplanar rasgos reales."""
    lum = img.mean(2)
    banda = _blur(lum, 1.0) - _blur(lum, 5.0)
    E = np.sqrt(np.maximum(_blur(banda ** 2, 8.0), 1e-6))
    lat = np.zeros((H, W), bool)
    lat[60:-60] = True  # los polos se tratan aparte
    Et = np.percentile(E[lat], pct)
    falta = np.sqrt(np.maximum(Et ** 2 - E ** 2, 0)) * lat
    peso = falta > 0.2 * Et
    rng = np.random.default_rng(semilla)
    mejor = None
    for _ in range(300):
        dy = int(rng.integers(-250, 251))
        dx = int(rng.integers(0, W))
        sc = (np.minimum(np.roll(E, (dy, dx), (0, 1)), Et * 1.5) * peso).sum()  # donante con energía donde falta
        if mejor is None or sc > mejor[0]:
            mejor = (sc, dy, dx)
    _, dy, dx = mejor
    bs = np.roll(banda, (dy, dx), (0, 1))
    Es = np.maximum(np.roll(E, (dy, dx), (0, 1)), Et * 0.5)
    return np.clip(img + (bs / Es * falta)[..., None], 0, 255), float(peso.mean())


def _salto(lum):
    """(salto en la costura, salto típico entre columnas separadas igual), medianas sobre filas."""
    s = max(np.median(np.abs(lum[:, 0] - lum[:, -1])), np.median(np.abs(lum[:, 1] - lum[:, -2])))
    t = np.median(np.abs(lum[:, 1:-1] - lum[:, :-2]))
    return float(s), float(t)


def _costura(img):
    """Quita el escalón 0/360. Devuelve (img, info) con info=None si no había costura."""
    lum = img.mean(2)
    s, t = _salto(lum)
    if not (s > COSTURA_RATIO * max(t, 1.0) and s >= COSTURA_MIN):
        return img, None
    out = img.copy()
    L = out[:, 2:5].mean(1)
    R = out[:, -5:-2].mean(1)
    # escalón por fila, suavizado en latitud para no inyectar ruido de una fila a otra
    dL = cv2.GaussianBlur(((R - L) / 2)[:, None, :], (0, 0), 4, borderType=cv2.BORDER_REPLICATE)[:, 0]
    B = 128
    d = np.arange(B, dtype=np.float32)
    rampa = np.cos(np.pi / 2 * d / B) ** 2
    out[:, :B] += dL[:, None, :] * rampa[None, :, None]            # izquierda sube hacia R
    out[:, -B:] -= dL[:, None, :] * rampa[::-1][None, :, None]     # derecha baja hacia L
    # las dos columnas de cada borde suelen venir manchadas (línea oscura de 1-2 px): se interpolan entre W-3 y 2
    a0, b0 = out[:, -3], out[:, 2]
    for k, col in enumerate((-2, -1, 0, 1), start=1):
        out[:, col] = a0 + (b0 - a0) * (k / 5.0)
    # fundido con el espejo en 16 px: continuidad exacta
    B2 = 16
    a = 0.5 * np.cos(np.pi / 2 * np.arange(B2, dtype=np.float32) / B2) ** 2
    izq = out[:, :B2].copy()
    der = out[:, -B2:][:, ::-1].copy()        # der[:, k] es la columna W-1-k
    out[:, :B2] = izq * (1 - a[None, :, None]) + der * a[None, :, None]
    out[:, -B2:] = (der * (1 - a[None, :, None]) + izq * a[None, :, None])[:, ::-1]
    s2, _ = _salto(out.mean(2))
    return out, dict(antes=round(s, 2), tipico=round(t, 2), despues=round(s2, 2))


def reparar(bioma, rgb):
    """rgb: uint8 (H,W,3). Devuelve (rgb reparado uint8, informe dict)."""
    informe = {}
    img = rgb.astype(np.float32)
    m = _mascara(bioma, img)
    informe["mascara_px"] = int(m.sum())
    if m.any():
        img, n = _rellenar(img, m)
        informe["huecos"] = n
    t = REPARACION.get(bioma, {}).get("textura")
    if t:
        img, frac = _igualar_textura(img, t)
        informe["textura_borrosa"] = round(frac, 3)
    img, c = _costura(img)
    informe["costura"] = c
    return np.clip(img + 0.5, 0, 255).astype(np.uint8), informe


if __name__ == "__main__":
    ent, sal, bioma = sys.argv[1:4]
    a = cv2.cvtColor(cv2.imread(ent), cv2.COLOR_BGR2RGB)
    r, inf = reparar(bioma, a)
    cv2.imwrite(sal, cv2.cvtColor(r, cv2.COLOR_RGB2BGR), [cv2.IMWRITE_JPEG_QUALITY, 90])
    print(bioma, inf)
