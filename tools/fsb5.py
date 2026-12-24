"""
Audio de los AudioClip del juego sin la librería de FMOD: un FSB5 con una sola muestra → bytes que afconvert lee directo.

- Vorbis (todo menos 92 efectos tácticos): FSB5 guarda los paquetes Vorbis sin el contenedor Ogg y, en lugar de la
  cabecera de códigos, su CRC32. Aquí se vuelve a armar el .ogg con la misma cabecera y los mismos paquetes, sin
  recodificar nada; lo decodifica macOS. fsb5_vorbis.json.xz trae las 164 cabeceras conocidas (CRC → bloques y bytes),
  generadas con libvorbisenc 1.3.7 (licencia BSD) según la tabla de python-fsb5 (MIT); no salen del juego.
- IMA ADPCM (bloques de 36 bytes por canal, como la Xbox): se decodifica a WAV de 16 bits.
"""
import base64
import functools
import io
import json
import lzma
import os
import struct
import wave
import zlib

import numpy as np
from UnityPy.helpers.ResourceReader import get_resource_data

FRECUENCIAS = {1: 8000, 2: 11000, 3: 11025, 4: 16000, 5: 22050, 6: 24000, 7: 32000, 8: 44100, 9: 48000}
IMA, VORBIS = 7, 15
PASOS = np.array([int(x) for x in """7 8 9 10 11 12 13 14 16 17 19 21 23 25 28 31 34 37 41 45 50 55 60 66 73 80 88 97 107
 118 130 143 157 173 190 209 230 253 279 307 337 371 408 449 494 544 598 658 724 796 876 963 1060 1166 1282 1411 1552
 1707 1878 2066 2272 2499 2749 3024 3327 3660 4026 4428 4871 5358 5894 6484 7132 7845 8630 9493 10442 11487 12635 13899
 15289 16818 18500 20350 22385 24623 27086 29794 32767""".split()], dtype=np.int64)
SALTOS = np.array([-1, -1, -1, -1, 2, 4, 6, 8] * 2, dtype=np.int64)


def audio(clip):
    """(bytes, extensión, segundos) de un AudioClip."""
    r = clip.m_Resource
    d = bytes(get_resource_data(r.m_Source, clip.object_reader.assets_file, r.m_Offset, r.m_Size))
    magia, version, n, l_cab, l_nombres, l_datos, modo = struct.unpack_from("<4s6I", d)
    if magia != b"FSB5" or n != 1:
        raise ValueError(f"{clip.m_Name}: no es un FSB5 de una muestra ({magia!r}, {n})")
    p = 60 if version else 64
    datos = d[p + l_cab + l_nombres:p + l_cab + l_nombres + l_datos]
    v = struct.unpack_from("<Q", d, p)[0]
    p += 8
    sigue, frec, canales, total = v & 1, FRECUENCIAS.get(v >> 1 & 15), (v >> 5 & 1) + 1, v >> 34
    crc = None
    while sigue:
        t = struct.unpack_from("<I", d, p)[0]
        sigue, largo, tipo = t & 1, t >> 1 & 0xFFFFFF, t >> 25
        if tipo == 1:
            canales = d[p + 4]
        elif tipo == 2:
            frec = struct.unpack_from("<I", d, p + 4)[0]
        elif tipo == 11:
            crc = struct.unpack_from("<I", d, p + 4)[0]
        p += 4 + largo
    if modo == VORBIS:
        return ogg(datos, crc, canales, frec, total), ".ogg", total / frec
    if modo == IMA:
        return ima_wav(datos, canales, frec, total), ".wav", total / frec
    raise ValueError(f"{clip.m_Name}: formato FSB5 {modo} sin soporte")


# ---------- Vorbis ----------

@functools.cache
def cabeceras():
    with lzma.open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fsb5_vorbis.json.xz")) as f:
        return json.load(f)


@functools.cache
def cabecera(crc):
    """(bloque corto, bloque largo, cabecera de códigos, [bloque largo por modo], bits del número de modo)."""
    corto, largo, b64 = cabeceras()[str(crc)]
    setup = base64.b64decode(b64)
    # Los modos son lo último de la cabecera (LSB primero): 6 bits con cuántos hay y, por modo, 1 + 16 + 16 + 8 bits con
    # los dos campos de 16 en cero; se leen desde el final hasta que la cuenta calza
    bits = int.from_bytes(setup, "little")
    fin = bits.bit_length() - 1   # bit de cierre
    modos, n = [], 0
    while True:
        fin -= 41
        if bits >> (fin + 1) & 0xFFFFFFFF:
            raise ValueError("cabecera Vorbis sin modos")
        modos.insert(0, bits >> fin & 1)
        n += 1
        if (bits >> (fin - 6) & 63) + 1 == n:
            return corto, largo, setup, modos, (n - 1).bit_length()


REFLEJO = bytes(int(f"{i:08b}"[::-1], 2) for i in range(256))


def crc_ogg(pag):
    """CRC de una página Ogg (polinomio 0x04C11DB7 sin reflejar, parte en 0): el de zlib con los bits al revés."""
    r = zlib.crc32(pag.translate(REFLEJO), 0xFFFFFFFF) ^ 0xFFFFFFFF
    return int(f"{r:032b}"[::-1], 2)


def pagina(num, tipo, granulo, paquetes):
    lazo = b"".join(b"\xff" * (len(p) // 255) + bytes([len(p) % 255]) for p in paquetes)
    pag = bytearray(struct.pack("<4sBBqIIIB", b"OggS", 0, tipo, granulo, 1, num, 0, len(lazo)) + lazo + b"".join(paquetes))
    pag[22:26] = struct.pack("<I", crc_ogg(pag))
    return pag


def ogg(datos, crc, canales, frec, total):
    corto, largo, setup, modos, nbits = cabecera(crc)
    ident = b"\x01vorbis" + struct.pack("<IBIiiiBB", 0, canales, frec, 0, 0, 0,
                                        (largo.bit_length() - 1) << 4 | corto.bit_length() - 1, 1)
    coment = b"\x03vorbis" + struct.pack("<II", 0, 0) + b"\x01"
    salida = pagina(0, 2, 0, [ident]) + pagina(1, 0, 0, [coment, setup])
    paquetes, p = [], 0
    while p + 2 <= len(datos) and (n := struct.unpack_from("<H", datos, p)[0]):
        paquetes.append(datos[p + 2:p + 2 + n])
        p += 2 + n
    # CoreAudio se salta la primera página de audio entera y lo que suena del segundo paquete: va un paquete por página y
    # el primero repetido, y así el resultado calza muestra a muestra con el de FMOD
    paquetes.insert(0, paquetes[0])
    granulo = previo = extra = 0
    for i, paquete in enumerate(paquetes):
        bloque = largo if modos[paquete[0] >> 1 & (1 << nbits) - 1] else corto
        granulo += (bloque + previo) // 4 if previo else 0
        previo = bloque
        if i == 1:
            extra = granulo
        ultimo = i == len(paquetes) - 1
        salida += pagina(i + 2, 4 if ultimo else 0, min(granulo, total) if ultimo else granulo, [paquete])
    return bytes(salida)


# ---------- IMA ADPCM ----------

def ima_wav(datos, canales, frec, total):
    """Bloques de 36 bytes por canal: cabecera (muestra int16, índice) y 64 muestras de 4 bits, en grupos de 8 por canal."""
    nb = len(datos) // (36 * canales)
    b = np.frombuffer(datos, np.uint8, nb * 36 * canales).reshape(nb, 9, canales, 4)
    cab = b[:, 0].astype(np.int64)
    pred = (cab[..., 0] | cab[..., 1] << 8).astype(np.uint16).astype(np.int16).astype(np.int64)
    ind = np.clip(cab[..., 2], 0, 88)
    cuerpo = b[:, 1:].transpose(0, 2, 1, 3).reshape(nb, canales, 32)
    nib = np.stack([cuerpo & 15, cuerpo >> 4], axis=-1).reshape(nb, canales, 64).astype(np.int64)
    sal = np.zeros((nb, 64, canales), dtype="<i2")
    sal[:, 0] = pred   # la muestra de la cabecera suena; el último de los 64 códigos no se usa
    for i in range(63):   # todos los bloques a la vez: cada uno parte de su cabecera
        x, paso = nib[..., i], PASOS[ind]
        dif = (paso >> 3) + (x & 1) * (paso >> 2) + (x >> 1 & 1) * (paso >> 1) + (x >> 2 & 1) * paso
        pred = np.clip(pred + np.where(x & 8, -dif, dif), -32768, 32767)
        ind = np.clip(ind + SALTOS[x], 0, 88)
        sal[:, i + 1] = pred
    f = io.BytesIO()
    with wave.open(f, "wb") as w:
        w.setparams((canales, 2, frec, 0, "NONE", ""))
        w.writeframes(sal.reshape(-1, canales)[:total].tobytes())
    return f.getvalue()
