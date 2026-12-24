#!/usr/bin/env python3
"""
Extrae la música y los efectos de sonido de Master of Orion (2016) a
~/Builds/MOO2016/extracted/audio/ en AAC (.m4a), que AVFoundation lee directo.

- Las rutas salen del ResourceManager de mainData (lo mismo que usa el juego con
  Resources.Load("Audio/<ruta>")), así que cada clip queda en
  audio/<ruta del juego>.m4a, en minúsculas, igual que en el contenedor.
- Aquí solo van music/, sfx/ y tactical/. Las voces las sacan extraer_asesor.py,
  extraer_personajes.py --voces y extraer_gnn.py --voces con extraer_clips(); el ruso no se usa.
- Los AudioClip son FSB5 (Vorbis y unos pocos IMA ADPCM): tools/fsb5.py los deja en un
  contenedor que macOS lee (sin la librería de FMOD) y afconvert los pasa a AAC.
- Además copia al índice las tablas de claves de sonido del juego
  (StreamingAssets/LinkTables/*.csv): la app reproduce por clave, como el original. «gain» son los dB del grupo
  del AudioMixer por el que sale cada clave, sumados los de sus padres.
- razas/<raza>.m4a: el narrador presenta cada raza al elegirla (RACE_DESCRIPTION_AUDIO de SoundsRace.csv).

Solo lectura sobre el juego (carpetas de entrada y salida: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_audio.py [--force]
"""
import csv
import json
import os
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import UnityPy  # noqa: E402
import fsb5  # noqa: E402

LINK_DIR = os.path.join(rutas.STREAMING, "LinkTables")
OUT_ROOT = os.path.join(rutas.EXTRACTED, "audio")
CARPETAS = ("music", "sfx", "tactical")
# Tablas que mencionan clips de música o efectos (la del UCP va al final porque corrige a las demás).
TABLAS = ["Music.csv", "SoundsStrategy.csv", "SoundsTactical.csv", "CombatSounds.csv",
          "SoundsAudience.csv", "SoundsAudienceDLC.csv", "SoundsVictory.csv",
          "Unofficial Code Patch - LinkTables.csv"]


def contenedor_audio(*prefijos):
    """[(ruta sin 'audio/', archivo .assets, path_id)] de los clips cuya ruta empieza con alguno de los prefijos."""
    env = UnityPy.load(os.path.join(rutas.DATA_DIR, "mainData"))
    archivo = next(iter(env.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    return [(ruta[len("audio/"):], externos[ptr["m_FileID"] - 1], ptr["m_PathID"])
            for ruta, ptr in rm["m_Container"] if ruta.startswith(prefijos)]


def a_m4a(audio: bytes, extension: str, destino: str, musica: bool):
    carpeta = os.path.dirname(destino)
    os.makedirs(carpeta, exist_ok=True)
    # El temporal va junto al destino (dentro de extracted/), no en el directorio temporal del sistema
    with tempfile.NamedTemporaryFile(suffix=extension, prefix=".tmp-", dir=carpeta, delete=False) as t:
        t.write(audio)
        tmp = t.name
    try:
        parcial = destino + ".tmp.m4a"
        subprocess.run(["/usr/bin/afconvert", "-f", "m4af", "-d", "aac",
                        "-b", "192000" if musica else "160000", tmp, parcial],
                       check=True, capture_output=True)
        os.replace(parcial, destino)
    finally:
        os.unlink(tmp)


def extraer_clips(entradas, forzar, etiqueta, raiz=None):
    """Convierte los clips a <raiz>/<ruta>.m4a, varios a la vez (MOO_HILOS). Devuelve {ruta: datos}, ordenado por ruta."""
    raiz = raiz or OUT_ROOT
    real = os.path.realpath(raiz)
    archivos = {a: next(iter(UnityPy.load(os.path.join(rutas.DATA_DIR, a)).files.values())) for a in {e[1] for e in entradas}}
    lectura = threading.Lock()   # los lectores de UnityPy comparten la posición del archivo

    def uno(entrada):
        ruta, archivo, pid = entrada
        destino = os.path.join(raiz, ruta + ".m4a")
        # La ruta viene del contenedor del juego: el destino (y con él el temporal de a_m4a) debe quedar en la raíz
        if os.path.commonpath([os.path.realpath(destino), real]) != real:
            raise ValueError(f"ruta fuera del destino: {ruta}")
        falta = forzar or not os.path.exists(destino)
        with lectura:
            clip = archivos[archivo].objects[pid].read()
            audio, extension, segundos = fsb5.audio(clip) if falta else (None, None, None)
        if falta:
            a_m4a(audio, extension, destino, ruta.startswith("music/"))
        dur = duracion(destino)
        if falta and abs(dur - segundos) > 0.1:
            raise ValueError(f"{ruta}: dura {dur} s y debía durar {segundos:.3f} s")
        return ruta, {"name": clip.m_Name, "duration": dur, "channels": clip.m_Channels,
                      "frequency": clip.m_Frequency, "source": f"{archivo}#{pid}"}

    print(f"[{etiqueta}] {len(entradas)} clips")
    salida = {}
    with ThreadPoolExecutor(int(os.environ.get("MOO_HILOS") or max(2, (os.cpu_count() or 4) // 2))) as ex:
        for ruta, datos in ex.map(uno, sorted(entradas)):
            salida[ruta] = datos
            if len(salida) % 20 == 0 or len(salida) == len(entradas):
                rutas.avance(len(salida), len(entradas))
            if len(salida) % 100 == 0:
                print(f"[{etiqueta}] {len(salida)}/{len(entradas)}")
    return salida


def duracion(ruta: str) -> float:
    out = subprocess.run(["/usr/bin/afinfo", ruta], capture_output=True, text=True).stdout
    for linea in out.splitlines():
        if "estimated duration" in linea:
            return round(float(linea.split(":")[1].split()[0]), 3)
    return 0.0


def tablas_de_claves(existentes: set):
    """Clave → {mixer, config, clips[]}. Los clips quedan como rutas del índice
    (minúsculas, sin extensión); los que tienen {0}/{1} se dejan como patrón."""
    claves = {}
    for nombre in TABLAS:
        ruta = os.path.join(LINK_DIR, nombre)
        if not os.path.exists(ruta):
            continue
        with open(ruta, newline="", encoding="utf-8-sig") as f:
            for fila in csv.reader(f):
                if len(fila) < 5 or not fila[0].strip() or fila[0] == "Sound Keys":
                    continue
                clips = []
                for c in fila[4:]:
                    c = c.strip()
                    if not c:
                        continue
                    if c.startswith("["):          # "[retardo]ruta": el juego espera antes de sonar
                        c = c[c.index("]") + 1:].strip()
                    c = c.lower()
                    while c.endswith(".wav") or c.endswith(".ogg"):
                        c = c[:-4]
                    if c in existentes or "{" in c:
                        clips.append(c)
                if clips:
                    claves[fila[0].strip()] = {"mixer": fila[2].strip(), "config": fila[3].strip(),
                                               "clips": clips, "tabla": nombre}
    ganancia = ganancias()
    for c in claves.values():
        if c["mixer"] in ganancia:
            c["gain"] = ganancia[c["mixer"]]
        antes, llave, despues = c["mixer"].partition("{0}")
        if llave:   # un grupo por raza o bioma: SFX/Audience/{0}Steps
            c["gains"] = {r[len(antes):len(r) - len(despues)].lower(): db for r, db in ganancia.items()
                          if r.startswith(antes) and r.endswith(despues) and "/" not in r[len(antes):]}
    return claves


def ganancias():
    """Ruta de cada grupo del AudioMixer (sin «Master/», como en las tablas) → dB con los de sus padres."""
    archivo = next(iter(UnityPy.load(os.path.join(rutas.DATA_DIR, "sharedassets2.assets")).files.values()))
    m = max((o.read_typetree()["m_MixerConstant"] for o in archivo.objects.values() if o.type.name == "AudioMixerController"),
            key=lambda c: len(c["groups"]))
    valores, grupos = m["snapshots"][0]["values"], m["groups"]
    nombres = bytes(x & 255 for x in m["groupNameBuffer"]).decode().split("\0")
    salida = {}
    for i in range(len(grupos)):
        ruta, db, g = [], 0.0, i
        while g >= 0:
            ruta.insert(0, nombres[g])
            db += valores[grupos[g]["volumeIndex"]]
            g = grupos[g]["parentConstantIndex"]
        salida["/".join(ruta[1:])] = round(db, 2)
    return salida


def main():
    clips = extraer_clips(contenedor_audio(*(f"audio/{c}/" for c in CARPETAS)), "--force" in sys.argv, "audio")
    indice = [{"clip": ruta, "file": ruta + ".m4a", **datos} for ruta, datos in clips.items()]
    claves = tablas_de_claves(set(clips))
    fin = "/10 race selection - description"
    extraer_clips([("razas/" + ruta.split("/")[1], arch, pid) for ruta, arch, pid in contenedor_audio("audio/narrator/")
                   if ruta.endswith(fin)], "--force" in sys.argv, "razas")
    with open(os.path.join(OUT_ROOT, "index.json.tmp"), "w") as f:
        json.dump({"clips": indice, "keys": claves}, f, indent=1, ensure_ascii=False)
    os.replace(os.path.join(OUT_ROOT, "index.json.tmp"), os.path.join(OUT_ROOT, "index.json"))
    peso = sum(os.path.getsize(os.path.join(OUT_ROOT, e["file"])) for e in indice)
    print(f"[audio] listo: {len(indice)} clips, {len(claves)} claves, {peso / 1e6:.1f} MB en {OUT_ROOT}")


if __name__ == "__main__":
    main()
