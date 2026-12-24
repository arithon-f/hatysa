#!/usr/bin/env python3
"""Convierte las fuentes DEFINEFONT3 de un SWF (p. ej. fonts_common.swf) a TTF.

Uso: swf_fuentes_a_ttf.py <entrada.swf> <directorio_salida>
Requiere fontTools.
"""
import struct
import sys
import zlib
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import newTable

UPM = 2048
SCALE = UPM / 20480.0  # DEFINEFONT3: em de 1024 px * 20 twips

# id de fuente en el SWF -> (familia, subfamilia, nombre PostScript, archivo)
SALIDAS = {
    1: ("Supermolot", "Regular", "Supermolot-Regular", "Supermolot.ttf"),
    2: ("BoldSupermolot", "Regular", "BoldSupermolot", "BoldSupermolot.ttf"),
}


class Bits:
    def __init__(self, data, pos=0):
        self.d, self.p, self.b = data, pos, 0  # b = bit offset dentro del byte

    def ub(self, n):
        v = 0
        for _ in range(n):
            byte = self.d[self.p]
            v = (v << 1) | ((byte >> (7 - self.b)) & 1)
            self.b += 1
            if self.b == 8:
                self.b, self.p = 0, self.p + 1
        return v

    def sb(self, n):
        v = self.ub(n)
        if n and v & (1 << (n - 1)):
            v -= 1 << n
        return v


def leer_swf(ruta):
    raw = Path(ruta).read_bytes()
    sig = raw[:3]
    if sig == b"CWS":
        body = zlib.decompress(raw[8:])
    elif sig == b"FWS":
        body = raw[8:]
    else:
        raise SystemExit(f"firma SWF no soportada: {sig!r}")
    nbits = body[0] >> 3
    pos = (5 + nbits * 4 + 7) // 8 + 4  # RECT + framerate(2) + framecount(2)
    while pos < len(body):
        hdr = struct.unpack_from("<H", body, pos)[0]
        pos += 2
        tag, ln = hdr >> 6, hdr & 0x3F
        if ln == 0x3F:
            ln = struct.unpack_from("<I", body, pos)[0]
            pos += 4
        yield tag, body[pos:pos + ln]
        pos += ln


def parsear_forma(data, start):
    """Devuelve lista de subtrazados: cada uno = (inicio, [segmentos], fill0, fill1).
    Segmento: ('L', (x, y)) o ('Q', (cx, cy), (x, y)). Coordenadas SWF (y hacia abajo)."""
    r = Bits(data, start)
    nfill, nline = r.ub(4), r.ub(4)
    x = y = 0
    fill0 = fill1 = 0
    caminos = []
    actual = None
    while True:
        if r.ub(1) == 0:  # style change / end
            nuevos, linea, f1, f0, mv = (r.ub(1) for _ in range(5))
            if not (nuevos or linea or f1 or f0 or mv):
                break
            if mv:
                n = r.ub(5)
                x, y = r.sb(n), r.sb(n)
                actual = None
            if f0:
                fill0 = r.ub(nfill)
            if f1:
                fill1 = r.ub(nfill)
            if linea:
                r.ub(nline)
            if nuevos:
                raise SystemExit("nuevos estilos en glifo: no soportado")
            if mv or f0 or f1:
                actual = None
            if actual is None:
                actual = [(x, y), [], fill0, fill1]
                caminos.append(actual)
        else:
            if actual is None:
                actual = [(x, y), [], fill0, fill1]
                caminos.append(actual)
            if r.ub(1):  # recta
                n = r.ub(4) + 2
                if r.ub(1):
                    dx, dy = r.sb(n), r.sb(n)
                elif r.ub(1):
                    dx, dy = 0, r.sb(n)
                else:
                    dx, dy = r.sb(n), 0
                x, y = x + dx, y + dy
                actual[1].append(("L", (x, y)))
            else:  # curva cuadrática
                n = r.ub(4) + 2
                cx, cy = x + r.sb(n), y + r.sb(n)
                x, y = cx + r.sb(n), cy + r.sb(n)
                actual[1].append(("Q", (cx, cy), (x, y)))
    return caminos


def invertir(inicio, segs):
    """Invierte la dirección de un subtrazado."""
    pts = [inicio]
    for s in segs:
        pts.append(s[-1])
    out = []
    for i in range(len(segs) - 1, -1, -1):
        s = segs[i]
        if s[0] == "L":
            out.append(("L", pts[i]))
        else:
            out.append(("Q", s[1], pts[i]))
    return pts[-1], out


def area(inicio, segs):
    """Área con signo (shoelace sobre puntos de control; basta para el signo)."""
    pts = [inicio] + [s[-1] for s in segs]
    a = 0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        a += x1 * y2 - x2 * y1
    return a / 2


def glifo_a_ttf(caminos):
    pen = TTGlyphPen(None)
    for inicio, segs, f0, f1 in caminos:
        if not segs:
            continue
        # Relleno por fill1 (derecha de la trayectoria) o fill0 (izquierda): se normaliza
        # para que el relleno quede a la derecha antes de voltear Y.
        if f1 == 0 and f0 != 0:
            inicio, segs = invertir(inicio, segs)
        # Volteo de Y (SWF y-abajo -> TT y-arriba) y escala; el volteo invierte la
        # orientación, que es justo la que pide TrueType (relleno a la derecha, horario).
        def t(p):
            return (round(p[0] * SCALE), round(-p[1] * SCALE))
        pen.moveTo(t(inicio))
        for s in segs:
            if s[0] == "L":
                pen.lineTo(t(s[1]))
            else:
                pen.qCurveTo(t(s[1]), t(s[2]))
        pen.closePath()
    return pen.glyph()


def parsear_font3(d):
    fid = struct.unpack_from("<H", d, 0)[0]
    flags = d[2]
    has_layout, wide_off, wide_codes = bool(flags & 0x80), bool(flags & 8), bool(flags & 4)
    nlen = d[4]
    nombre = d[5:5 + nlen].decode("utf-8", "replace").rstrip("\0")
    p = 5 + nlen
    n = struct.unpack_from("<H", d, p)[0]
    p += 2
    tabla = p
    fmt, sz = ("<I", 4) if wide_off else ("<H", 2)
    offs = [struct.unpack_from(fmt, d, tabla + i * sz)[0] for i in range(n)]
    cto = struct.unpack_from(fmt, d, tabla + n * sz)[0]
    p = tabla + (n + 1) * sz  # inicio de GlyphShapeTable
    caminos = [parsear_forma(d, tabla + o) for o in offs]
    p = tabla + cto
    cfmt, csz = ("<H", 2) if wide_codes else ("<B", 1)
    codes = [struct.unpack_from(cfmt, d, p + i * csz)[0] for i in range(n)]
    p += n * csz
    info = dict(id=fid, nombre=nombre, n=n, codes=codes, caminos=caminos,
                ascent=None, descent=None, leading=0, adv=[0] * n, kern=[])
    if has_layout:
        asc, desc, lead = struct.unpack_from("<hhh", d, p)
        p += 6
        adv = list(struct.unpack_from(f"<{n}h", d, p))
        p += 2 * n
        for _ in range(n):  # FontBoundsTable: RECT por glifo
            nb = d[p] >> 3
            p += (5 + nb * 4 + 7) // 8
        kc = struct.unpack_from("<H", d, p)[0]
        p += 2
        kern = []
        for _ in range(kc):
            if wide_codes:
                a, b, adj = struct.unpack_from("<HHh", d, p)
                p += 6
            else:
                a, b, adj = struct.unpack_from("<BBh", d, p)
                p += 4
            kern.append((a, b, adj))
        info.update(ascent=asc, descent=desc, leading=lead, adv=adv, kern=kern)
    return info


def construir_ttf(f, familia, sub, ps, destino):
    n = f["n"]
    nombres = [f"g{i}" for i in range(n)]
    orden = [".notdef"] + nombres
    glyphs = {".notdef": TTGlyphPen(None).glyph()}
    metrics = {".notdef": (round(f["adv"][0] * SCALE) if n else UPM // 2, 0)}
    for i in range(n):
        g = glifo_a_ttf(f["caminos"][i])
        if g.numberOfContours:
            g.recalcBounds(None)
        glyphs[nombres[i]] = g
        lsb = g.xMin if g.numberOfContours else 0
        metrics[nombres[i]] = (max(0, round(f["adv"][i] * SCALE)), lsb)
    cmap, glifo_de_codigo = {}, {}
    for i, c in enumerate(f["codes"]):
        if c not in cmap and c != 0:
            cmap[c] = nombres[i]
            glifo_de_codigo[c] = nombres[i]
    # Ascent/descent del layout (unidades 20480) -> UPM; si no hay, se derivan.
    ys = [g.yMax for g in glyphs.values() if g.numberOfContours]
    yi = [g.yMin for g in glyphs.values() if g.numberOfContours]
    asc = round(f["ascent"] * SCALE) if f["ascent"] else max(ys)
    desc = round(f["descent"] * SCALE) if f["descent"] else -min(yi)
    fb = FontBuilder(UPM, isTTF=True)
    fb.setupGlyphOrder(orden)
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=asc, descent=-desc)
    fb.setupNameTable({
        "familyName": familia, "styleName": sub,
        "uniqueFontIdentifier": f"{ps};swf2ttf",
        "fullName": familia if sub == "Regular" and ps == familia else f"{familia} {sub}",
        "psName": ps,
    })
    fb.setupOS2(sTypoAscender=asc, sTypoDescender=-desc, sTypoLineGap=round(f["leading"] * SCALE),
                usWinAscent=max(asc, max(ys)), usWinDescent=max(desc, -min(yi)),
                sxHeight=round(UPM * 0.5), sCapHeight=round(UPM * 0.7))
    fb.setupPost()
    if f["kern"]:
        kt = newTable("kern")
        kt.version = 0
        sub_t = __import__("fontTools.ttLib.tables._k_e_r_n", fromlist=["KernTable_format_0"]).KernTable_format_0()
        sub_t.coverage, sub_t.format = 1, 0
        sub_t.kernTable = {}
        for a, b, adj in f["kern"]:
            if a in glifo_de_codigo and b in glifo_de_codigo and round(adj * SCALE):
                sub_t.kernTable[(glifo_de_codigo[a], glifo_de_codigo[b])] = round(adj * SCALE)
        kt.kernTables = [sub_t]
        if sub_t.kernTable:
            fb.font["kern"] = kt
    fb.save(destino)
    return len(cmap), len(f["kern"])


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    swf, salida = sys.argv[1], Path(sys.argv[2])
    salida.mkdir(parents=True, exist_ok=True)
    for tag, d in leer_swf(swf):
        if tag != 75:
            continue
        f = parsear_font3(d)
        print(f"font id={f['id']} nombre={f['nombre']!r} glifos={f['n']} ascent={f['ascent']} "
              f"descent={f['descent']} leading={f['leading']} kerning={len(f['kern'])}")
        if f["id"] in SALIDAS:
            fam, sub, ps, arch = SALIDAS[f["id"]]
            nc, nk = construir_ttf(f, fam, sub, ps, salida / arch)
            print(f"  -> {salida / arch} ({nc} códigos mapeados, {nk} pares de kerning en origen)")


if __name__ == "__main__":
    main()
