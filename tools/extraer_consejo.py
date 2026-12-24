#!/usr/bin/env python3
"""
Extrae los gestos del Consejo Galáctico a <raíz>/extracted/consejo/<raza>.json y .bin.

Los emperadores del Consejo usan las mismas mallas y el mismo esqueleto que en la audiencia (extraer_personajes.py), así que
solo hacen falta sus clips. Salen de dos prefabs por raza (StageGalacticCouncilView.PlaceEmperors):
- contentprefabs/galacticcouncil/emperors/<raza>: idle y los tres votos (self, generic, abstain; EmperorController.PlayVote).
- contentprefabs/galacticcouncil/candidates/<raza>: win y win_idle; tie_l, tie_r y sus idles (PlayResults, PoseForTally).
Las pistas nombran el nodo por su ruta desde el Animator y el blendshape por malla y nombre, no por índice: así sirven
también para un modelo derivado del de otra raza (el líder de un mod). Solo lectura sobre el juego. Siempre
rehace lo pedido (--force, que pasa el instalador, no cambia nada).

Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_consejo.py [raza …]
"""
import json
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402
from extraer_personajes import Bin, RAZAS, bake_clip, bindings_layout, children, comp, has_smr  # noqa: E402

OUT = os.path.join(rutas.EXTRACTED, "consejo")
FPS = 15.0   # como los clips de habla de la audiencia (la app interpola)
# Número de clip y lado → clave. Los nombres varían entre razas (081_Self_council, 082_Generic_Council, 086_Candidate_Loose_L…)
EMPERADOR = {"080": "idle", "081": "self", "082": "generic", "083": "abstain"}
CANDIDATO = {"085": "win", "087": "win_idle", "086": "tie", "088": "tie_idle"}


def lider(go):
    """El Animator activo más interno con mallas: el de afuera es la aparición del holograma (HologramIntroRig)."""
    if not go.m_IsActive:
        return None
    for ch in children(go):
        if (r := lider(ch)) is not None:
            return r
    return go if comp(go, "Animator") is not None and has_smr(go) else None


def clave(nombre, tabla):
    k = tabla.get(nombre[:3])
    if k in ("tie", "tie_idle"):
        k += "_r" if "_r_" in nombre.lower() else "_l"
    return k


def extraer(raiz, tabla, b, clips):
    go = lider(raiz)
    nodos, morphs = {}, {}

    def walk(g, rel):
        nodos[zlib.crc32(rel.encode())] = rel
        smr = comp(g, "SkinnedMeshRenderer")
        if smr is not None:
            malla = smr.read().m_Mesh.deref()
            for ch in malla.read_typetree()["m_Shapes"]["channels"]:
                morphs[(zlib.crc32(rel.encode()), ch["nameHash"])] = (malla.read().m_Name, ch["name"])
        for ch in children(g):
            walk(ch, ch.m_Name if rel == "" else f"{rel}/{ch.m_Name}")

    walk(go, "")
    for p in comp(go, "Animator").read().m_Controller.deref().read().m_AnimationClips:
        o = p.deref()
        nombre = o.read().m_Name
        k = clave(nombre, tabla)
        if k is None or k in clips:
            continue
        tt = o.read_typetree()
        ini, fin = tt["m_MuscleClip"]["m_StartTime"], tt["m_MuscleClip"]["m_StopTime"]
        nf = max(2, int(round((fin - ini) * FPS)) + 1)
        vals, gbs = bake_clip(tt, np.linspace(ini, fin, nf))
        pistas = []
        for bnd, i, n in bindings_layout(gbs):
            v = vals[i:i + n].T
            tid = bnd.get("classID", bnd.get("typeID"))
            if tid == 4 and bnd["path"] in nodos and bnd["attribute"] in (1, 2, 3):
                pista = {"node": nodos[bnd["path"]], "kind": " trs"[bnd["attribute"]]}
                # De la mano izquierda de Unity a la derecha de SceneKit, como en extraer_personajes.py
                if pista["kind"] == "t":
                    v = v * [1, 1, -1]
                elif pista["kind"] == "r":
                    v = v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9) * [-1, -1, 1, 1]
            elif tid == 137 and (bnd["path"], bnd["attribute"]) in morphs:
                malla, morph = morphs[(bnd["path"], bnd["attribute"])]
                pista, v = {"mesh": malla, "morph": morph, "kind": "w"}, v / 100.0
            else:
                continue
            if np.ptp(v, axis=0).max() < 1e-6:
                pista["const"] = [round(float(x), 6) for x in v[0]]
            else:
                pista["off"] = b.add(v, "<f4")
            pistas.append(pista)
        clips[k] = {"name": nombre, "frames": nf, "duration": float(fin - ini), "tracks": pistas}


def main():
    env = UnityPy.load(os.path.join(rutas.DATA_DIR, "mainData"))
    rm = next(o for o in env.objects if o.type.name == "ResourceManager").read_typetree()
    contenido = {r: p["m_PathID"] for r, p in rm["m_Container"] if r.startswith("contentprefabs/galacticcouncil/")}
    af = next(iter(UnityPy.load(os.path.join(rutas.DATA_DIR, "resources.assets"), rutas.RECURSOS_UNITY).files.values()))
    os.makedirs(OUT, exist_ok=True)
    razas = [a for a in sys.argv[1:] if not a.startswith("--")] or [r for r in RAZAS if r != "antaran"]   # los antaranos no votan
    for i, raza in enumerate(razas):
        rutas.avance(i, len(razas))
        b, clips = Bin(), {}
        for carpeta, tabla in (("emperors", EMPERADOR), ("candidates", CANDIDATO)):
            extraer(af.objects[contenido[f"contentprefabs/galacticcouncil/{carpeta}/{raza}"]].read(), tabla, b, clips)
        if len(clips) != 10:
            sys.exit(f"{raza}: se esperaban 10 clips y hay {len(clips)}: {' '.join(clips)}")
        with open(os.path.join(OUT, raza + ".bin"), "wb") as f:
            f.write(b.buf)
        with open(os.path.join(OUT, raza + ".json"), "w") as f:
            json.dump({"clips": clips}, f)
        print(f"{raza}: {len(b.buf) / 1e6:.1f} MB, " + ", ".join(f"{k} {c['duration']:.1f} s" for k, c in clips.items()))


if __name__ == "__main__":
    main()
