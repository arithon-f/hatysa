#!/usr/bin/env python3
"""
Extrae las voces del asesor de investigación («Mentat», el personaje de la raza propia de Investigación y de
Investigación completada) de Master of Orion (2016) a ~/Builds/MOO2016/extracted/audio/advisors/.

De dónde sale cada cosa:
- Clips: AudioClip `audio/advisor/<raza>/<grupo>/<NN nombre>` en resources.assets (ruta del ResourceManager de mainData).
  14 razas (Antaran no tiene asesor) × 51 clips en inglés; el doblaje ruso (`audio/russian/advisor/…`) no se extrae.
- Evento → clip: gameplaydata/mentatresearchevent.yaml (MentatResearchEvent) trae por evento el estado del Animator, el
  clip (`sound`, relativo a MENTAT_RESEARCH_SOUNDS_PATH = Audio/Advisor/<raza>/) y la clave del subtítulo. MentatVisual.PlayMentatResearchEvent
  lo reproduce por el canal «VO» con un retardo en cuadros a 30 fps (LinkTables/<Raza>Mentat*AudioSync.csv), contado desde el
  evento «Speak» de la animación.
- Qué evento dispara el código (StageResearchView): sin tecnología en curso → mentat_choose_no_research; con una en curso →
  mentat_welcome_researching (ambos al abrir Investigación); investigación completada → mentat_new_tech_added[_anomaly|_orion|_salvage|_stolen];
  elegir tema (SWFResearchManagement.OnTechInvestigate/SelectBranch) → mentat_start_research_possitive_1…4 al azar sin repetir el último
  (el 4 es un asentimiento sin voz; en el árbol, SWFTechTree pasa playVoiceAct:false y el asesor está oculto); mouse encima de una
  recomendación un segundo → mentat_recomendation_*; selección de rama y mejoras de naves → mentat_select_ship_upgrade.
  Los demás clips (introducción, pistas del tutorial, espionaje, disturbios, monstruos, piratas, anomalías, Orión, negativos y sorpresa)
  no los referencia ningún código del juego: están en los assets, pero nada los dispara.

Salida: advisors/<raza>/<grupo>/<nombre>.m4a (AAC, minúsculas, como extraer_audio.py) e advisors/index.json:
  clips: "<raza>/<grupo>/<nombre>" → {file, duration, delayFrames (retardo de sincronía, 30 fps)}
  events: clave de MentatResearchEvent → {sound, trigger, textKey, transition}

Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_asesor.py [raza …] [--force]
"""
import csv
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from extraer_audio import LINK_DIR, OUT_ROOT, contenedor_audio, extraer_clips  # noqa: E402
import rutas  # noqa: E402

OUT = os.path.join(OUT_ROOT, "advisors")
YAML = os.path.join(rutas.EXTRACTED, "Resources/gameplaydata/mentatresearchevent.yaml")


def eventos_mentat():
    """MentatResearchEvent.yaml: {clave: {sound, trigger, textKey, transition}} con el sonido en minúsculas."""
    eventos, actual = {}, None
    with open(YAML, encoding="utf-8") as f:
        for linea in f:
            if m := re.match(r"\s+- key:\s*(\S+)", linea):
                actual = eventos.setdefault(m.group(1), {"sound": "", "trigger": "", "textKey": "", "transition": False})
            elif actual is not None and (m := re.match(r"\s+(animatorTrigger|sound|textKey|transition):\s*(.*?)\s*$", linea)):
                k, v = m.groups()
                if k == "transition":
                    actual[k] = v == "true"
                else:
                    actual["trigger" if k == "animatorTrigger" else k] = v.lower() if k == "sound" else v
    return {k: v for k, v in eventos.items() if v["sound"]}


def retardos():
    """{'<raza>/<nombre>': cuadros} (la tabla no trae el grupo) de las tablas de sincronía (las Mentat mandan sobre la Advisor de Alkari)."""
    salida = {}
    archivos = sorted(f for f in os.listdir(LINK_DIR) if re.search(r"(Mentat|Advisor).*AudioSync\.csv$", f))
    archivos.sort(key=lambda f: "Mentat" in f)   # Advisor primero, Mentat después
    for nombre in archivos:
        with open(os.path.join(LINK_DIR, nombre), encoding="utf-8-sig", newline="") as f:
            for fila in csv.reader(f):
                if len(fila) >= 2 and "/" in fila[0]:
                    raza, resto = fila[0].split("/", 1)
                    try:
                        salida[f"{raza.lower()}/{resto.lower()}"] = int(float(fila[1]))
                    except ValueError:
                        pass
    return salida


def main():
    force = "--force" in sys.argv
    razas = {a.lower() for a in sys.argv[1:] if not a.startswith("--")}
    entradas = [(ruta[len("advisor/"):], arch, pid) for ruta, arch, pid in contenedor_audio("audio/advisor/")
                if ruta.count("/") == 3 and (not razas or ruta.split("/")[1] in razas)]
    sync = retardos()
    clips = {ruta: {"file": f"advisors/{ruta}.m4a", "duration": datos["duration"],
                    "delayFrames": sync.get(ruta.split("/")[0] + "/" + ruta.split("/")[2])}
             for ruta, datos in extraer_clips(entradas, force, "asesor", OUT).items()}
    indice_ruta = os.path.join(OUT, "index.json")
    if razas and os.path.exists(indice_ruta):   # extracción parcial: conserva el resto del índice
        clips = {**json.load(open(indice_ruta))["clips"], **clips}
    with open(indice_ruta, "w") as f:
        json.dump({"clips": dict(sorted(clips.items())), "events": eventos_mentat()}, f, indent=1, ensure_ascii=False)
    por_raza = {}
    for c in clips:
        por_raza[c.split("/")[0]] = por_raza.get(c.split("/")[0], 0) + 1
    print(f"[asesor] listo: {len(clips)} clips en {OUT}: {por_raza}")


if __name__ == "__main__":
    main()
