#!/usr/bin/env python3
"""
Extrae los líderes 3D de la audiencia diplomática de Master of Orion (2016) a
~/Builds/MOO2016/extracted/personajes/<raza>/ para que MooMac los dibuje con SceneKit.

De dónde sale cada cosa (Unity 5.2, todo en resources.assets y los sharedassets que referencia):
- Prefab `contentprefabs/audiences/race_<raza>_audience` (ResourceManager de mainData).
  Dentro, el GameObject con Animator (p. ej. Character/HumE) es el líder: sus SkinnedMeshRenderer, el
  esqueleto y la cámara del plano (Shot_CAM_CTRL/Camera) cuelgan de él. Las luces están en el mismo prefab.
- El AnimatorController del Animator trae los clips. Son Mecanim genéricos: cada curva se liga a un
  Transform por CRC32 de su ruta relativa al Animator (posición 3 curvas, rotación 4, escala 3) o a un
  blendshape de un SkinnedMeshRenderer (CRC32 de "blendShape.<nombre>", 1 curva).
  Las curvas vienen en un StreamedClip (polinomios cúbicos por tramo), un DenseClip y un ConstantClip.
  Se muestrean a 30 fps.

Salida por raza:
- personaje.json: nodos (jerarquía con TRS local), cámara, luces, mallas (offsets en personaje.bin),
  materiales (texturas y parámetros del shader toon) y clips idle (offsets de pistas).
- personaje.bin: arreglos little-endian (float32 / uint16 / uint32).
- tex/*.png: texturas (una Texture2D con nombre repetido, como las ~20 «Head_D», lleva el path_id de sufijo).
  Cada material trae además shaderPath, floats, colors y tex (ruta, ST y wrap) completos para UnityShading.swift;
  los cubemaps se guardan como tira vertical <nombre>_cube.png (+X, −X, +Y, −Y, +Z, −Z).
- holograma.json y tex_holo/: materiales del holograma de la pantalla de Diplomacia
  (contentprefabs/diplomacyview/<raza>, shader Character_Hologram_2) por renderer; MooMac toma su _RimColor.
Todo se pasa de la mano izquierda de Unity a la derecha de SceneKit invirtiendo Z.

- props: mallas sin skinning (MeshRenderer) del líder y de la sala de audiencia propia de cada raza (Background, Room,
  environment, naves…: el resto del prefab, solo lo activo), con su nodo, UV, UV3 y color de vértice; sus materiales
  traen shaderPath, colors, floats, tex (fondos a 2048) y queue (cola de render) para la app.
- scene: ambiente y niebla de RenderSettingsApply; camera.background/clearFlags: el color de fondo de la cámara.
- camera.fovNode/fovFactor (Mrrshan, Klackon): FOVToCamera pone fieldOfView = nodo «Lens».y × FOVFactor cada cuadro y, fuera
  de la intro, activa NormalBackground y apaga IntroBackground; la sala y las luces se leen con ese cambio ya hecho.
- intro (los mismos dos): la sala de la presentación (IntroBackground), sus luces y el nodo de la sala normal que reemplaza.
- clips de habla: además de los idles, el clip de cada estado del Animator que dice una frase en AudienceEvent
  (002_Friendly_Hello…), con la clave del estado en minúsculas; la app lo pone mientras suena la voz.
- gestos.json: efectos del cuerpo (pasos, brazos, alas) por instante de cada clip de la audiencia: idles y habla.
- antaran: sus 13 frases y el idle propio de cada una (<estado>_idle).
  Los cuadros fijos de la ventana y de la audiencia sin 3D (retrato.png y sala.png) los dibuja la app en esa carpeta:
  MOO_RENDER_PORTRAIT="<carpeta>|09_victory_1_combats_idle|900|<carpeta>/retrato.png|busto" y
  MOO_RENDER_PORTRAIT="<carpeta>|01_first_contact_intro_idle|900|<carpeta>/sala.png|sala".
- --voces: las voces de los emperadores (audio/emperors/<raza>/…) a ~/Builds/MOO2016/extracted/audio/emperors/.

Solo lectura sobre el juego (dónde está: tools/rutas.py).
Uso: ~/Builds/MOO2016/venv/bin/python -I tools/extraer_personajes.py [raza …] [--force] [--holograma] [--gestos] [--voces]
  --force: vuelve a extraer aunque la raza ya tenga personaje.json (hace falta tras cambiar este script).
  --holograma: solo escribe holograma.json y tex_holo/ (no toca personaje.json).
  --voces: solo extrae las voces (con --force las vuelve a convertir).
  --gestos: solo escribe gestos.json.
  --seleccion: solo escribe seleccion.json (luces del emperador en la selección de raza y ambiente del menú).
- seleccion.json: ContentPrefabs/RaceSelection/<raza> (MainMenuController.LoadEmperors), luces en el espacio del nodo con
  Animator y el ambiente plano de la escena del menú.
"""
import json
import math
import os
import struct
import sys
import zlib

# Con -I la carpeta del script no está en sys.path: rutas, extraer_gnn (Raw, mono) y extraer_audio se importan de aquí
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
import numpy as np  # noqa: E402
import UnityPy  # noqa: E402

DATA_DIR = rutas.DATA_DIR
# MOO_PERSONAJES_OUT: otra carpeta de salida (para probar sin tocar la vigente; la app la lee con MOO_PERSONAJES_DIR)
OUT_ROOT = os.environ.get("MOO_PERSONAJES_OUT") or os.path.join(rutas.EXTRACTED, "personajes")
RAZAS = ["human", "psilon", "alkari", "bulrathi", "darlok", "elerian", "gnolam", "klackon", "meklar",
         "mrrshan", "sakkra", "silicoid", "terran", "trilarian", "antaran"]
# Estados idle del AudienceCharacterController (visualToneIdleAnimation): NEUTRAL usa el friendly.
IDLES = {"friendly": "092_friendly_idle", "hostile": "093_hostile_idle", "afraid": "094_afraid_idle"}
FPS = 30.0
TEX_MAX = 1024   # a 2048 la tela gana poco detalle y la escena usa el doble de memoria (~240 MB vs ~120 MB)
TEX_SALA = 2048  # los fondos de la sala llenan la pantalla (2880 px en Retina): a 1024 se ven borrosos
# Nodos que no se dibujan: el fundido a negro de la cámara, las barras de pantalla ultra ancha y su Canvas
EXCLUIR_SALA = {"black-FADER", "BlackBars", "UltraWideCanvas"}
# Shaders que solo reciben sombras (Klackon, Silicoid): sin sombras en la app no aportan nada visible
SHADERS_INVISIBLES = {"Transparent Shadow"}
# Estados del Animator que dicen una frase (AudienceEvent: animatorState de cada tipo con sound); los llena main()
ESTADOS_HABLA = set()
# Los del antarano (antaranaudienceevent.yaml), sin los tres «extraction step», que ningún código del juego dispara
ESTADOS_ANTARAN = ["01_first_contact_intro", "03_theat_1_threats", "05_theat_2_threats", "07_theat_3_threats",
                   "09_victory_1_combats", "11_victory_2_combats", "13_victory_3_combats", "15_defeat_1_combats",
                   "17_defeat_2_combats", "19_defeat_3_combats", "27_portal_buit_challege_challenge",
                   "29_player_defeated_challenge", "31_antarans_defeated_challenge"]


# ---------- utilidades de matemáticas (Unity: mano izquierda, Y arriba) ----------

def qmul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by,
            aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw,
            aw * bw - ax * bx - ay * by - az * bz)


def qrot(q, v):
    x, y, z, w = q
    vx, vy, vz = v
    # v' = q v q*
    tx = 2 * (y * vz - z * vy)
    ty = 2 * (z * vx - x * vz)
    tz = 2 * (x * vy - y * vx)
    return (vx + w * tx + (y * tz - z * ty), vy + w * ty + (z * tx - x * tz), vz + w * tz + (x * ty - y * tx))


def v3(d):
    return (d.x, d.y, d.z) if hasattr(d, "x") else (d["x"], d["y"], d["z"])


def q4(d):
    return (d.x, d.y, d.z, d.w) if hasattr(d, "x") else (d["x"], d["y"], d["z"], d["w"])


# Cambio de mano (invertir Z)
def rh_pos(p):
    return [p[0], p[1], -p[2]]


def rh_quat(q):
    return [-q[0], -q[1], q[2], q[3]]


def rh_mat(m):
    """Matrix4x4f de Unity (e00..e33) → 16 floats column-major con Z invertida (S·M·S)."""
    out = []
    for c in range(4):
        for r in range(4):
            v = m[f"e{r}{c}"]
            if (r == 2) != (c == 2):
                v = -v
            out.append(v)
    return out


# ---------- lectura del prefab ----------

def comps(go):
    return [c[1].deref() for c in go.m_Component]


def comp(go, tipo):
    return next((o for o in comps(go) if o.type.name == tipo), None)


def transform(go):
    return (comp(go, "Transform") or comp(go, "RectTransform")).read()


def children(go):
    return [ch.read().m_GameObject.read() for ch in transform(go).m_Children]


def find_animator(go):
    """Primer GameObject activo con Animator cuyo subárbol tenga SkinnedMeshRenderer (el líder). Los inactivos no
    cuentan: el prefab Trilarian guarda el líder viejo (TriE_old, inactivo) antes del vigente (TriE)."""
    if not go.m_IsActive:
        return None
    if comp(go, "Animator") is not None and has_smr(go):
        return go
    for ch in children(go):
        r = find_animator(ch)
        if r is not None:
            return r
    return None


def has_smr(go):
    return comp(go, "SkinnedMeshRenderer") is not None or any(has_smr(c) for c in children(go))


class Bin:
    def __init__(self):
        self.buf = bytearray()

    def add(self, arr, dtype):
        a = np.ascontiguousarray(np.asarray(arr, dtype=dtype))
        while len(self.buf) % 4:
            self.buf.append(0)
        off = len(self.buf)
        self.buf += a.tobytes()
        return off


# ---------- clips ----------

def streamed_frames(data_u32):
    raw = struct.pack(f"<{len(data_u32)}I", *data_u32)
    frames, pos = [], 0
    while pos < len(raw):
        t, n = struct.unpack_from("<fi", raw, pos)
        pos += 8
        keys = []
        for _ in range(n):
            idx, c0, c1, c2, c3 = struct.unpack_from("<i4f", raw, pos)
            pos += 20
            keys.append((idx, (c0, c1, c2, c3)))
        frames.append((t, keys))
    return frames


def bake_clip(clip_tt, times):
    """Devuelve (valores[curva][frame], genericBindings). Curvas: streamed, dense, constant."""
    mc = clip_tt["m_MuscleClip"]
    data = mc["m_Clip"]["data"]
    s = data["m_StreamedClip"]
    d = data["m_DenseClip"]
    c = data["m_ConstantClip"]["data"]
    ns, nd = s["curveCount"], d["m_CurveCount"]
    total = ns + nd + len(c)
    out = np.zeros((total, len(times)), dtype=np.float64)
    # Streamed: cada curva tiene tramos que empiezan en un frame con coeficientes cúbicos.
    segs = [[] for _ in range(ns)]
    for t, keys in streamed_frames(s["data"]):
        for idx, coeff in keys:
            if 0 <= idx < ns:
                segs[idx].append((t, coeff))
    for i, sg in enumerate(segs):
        if not sg:
            continue
        ts = np.array([x[0] for x in sg])
        ts = np.where(np.isfinite(ts), ts, -1e9)
        k = np.clip(np.searchsorted(ts, times, side="right") - 1, 0, len(sg) - 1)
        for j, tt in enumerate(times):
            t0, (c0, c1, c2, c3) = sg[k[j]]
            dt = tt - t0 if math.isfinite(t0) else 0.0
            out[i, j] = ((c0 * dt + c1) * dt + c2) * dt + c3
    # Dense: muestras por frame
    if nd:
        arr = np.array(d["m_SampleArray"], dtype=np.float64).reshape(-1, nd)
        fi = np.clip(np.round((times - d["m_BeginTime"]) * d["m_SampleRate"]).astype(int), 0, len(arr) - 1)
        out[ns:ns + nd] = arr[fi].T
    # Constantes
    for i, v in enumerate(c):
        out[ns + nd + i, :] = v
    return out, clip_tt["m_ClipBindingConstant"]["genericBindings"]


def bindings_layout(gbs):
    """[(binding, primera curva, nº de curvas)] en el orden de las curvas del clip."""
    res, k = [], 0
    for b in gbs:
        tid = b.get("classID", b.get("typeID"))
        if tid == 4:
            n = 4 if b["attribute"] == 2 else 3
        else:
            n = 1
        res.append((b, k, n))
        k += n
    return res


# ---------- texturas ----------

def export_texture(pptr, dest_dir, cache, normal=False, alpha=True, max_lado=None):
    if pptr is None or pptr.m_PathID == 0:
        return None
    key = (pptr.assetsfile.name if hasattr(pptr, "assetsfile") else "", pptr.m_FileID, pptr.m_PathID)
    try:
        obj = pptr.deref()
    except Exception:
        return None
    key = (obj.assets_file.name, obj.path_id, normal, alpha)
    if key in cache:
        return cache[key]
    tex = obj.read()
    img = tex.image
    if img is None:
        return None
    name = f"{tex.m_Name}.png".replace("/", "_")
    if not alpha and not normal:
        # En los materiales opacos el alfa de la difusa es una máscara del shader toon (brillo, rim), no opacidad:
        # SceneKit lo usaría como transparencia.
        img = img.convert("RGB")
        name = name[:-4] + "_rgb.png"
    if normal:
        # Normal maps de escritorio en DXT5nm: X en alfa, Y en verde (R y B traen 1 o una copia). Se reconstruye RGB.
        a = np.asarray(img.convert("RGBA"), dtype=np.float32) / 255.0
        if a[..., 3].std() > 0.02 and a[..., 2].mean() < 0.8:   # (1|x, y, 1|x, x): el azul no es Z
            x = a[..., 3] * 2 - 1
            y = a[..., 1] * 2 - 1
            z = np.sqrt(np.clip(1 - x * x - y * y, 0, 1))
            rgb = np.stack([(x + 1) / 2, (y + 1) / 2, (z + 1) / 2], axis=-1)
            from PIL import Image
            img = Image.fromarray((rgb * 255 + 0.5).astype(np.uint8), "RGB")
        else:
            img = img.convert("RGB")
        name = name[:-4] + "_n.png"
    max_lado = max_lado or TEX_MAX
    if max(img.size) > max_lado:
        f = max_lado / max(img.size)
        lado = (int(img.size[0] * f), int(img.size[1] * f))
        if img.mode == "RGBA":
            # Pillow premultiplica el alfa al reescalar RGBA: donde el alfa es 0 el color queda en negro. En los toon ese
            # alfa es una máscara (escalón o rampa, brillo), no opacidad, así que color y alfa se reescalan por separado.
            a = img.getchannel("A").resize(lado)
            img = img.convert("RGB").resize(lado)
            img.putalpha(a)
        else:
            img = img.resize(lado)
    # El juego repite nombres (hay ~20 Texture2D «Head_D» distintas): una segunda textura con el mismo nombre de archivo
    # lleva el path_id, para no pisar a la primera (la cabeza de RobH salía con la textura de RobM)
    nombres = cache.setdefault("__nombres__", {})
    if nombres.get(name, key) != key:
        name = f"{name[:-4]}_{obj.path_id & 0xFFFFFFFF:x}.png"
    nombres[name] = key
    os.makedirs(dest_dir, exist_ok=True)
    img.save(os.path.join(dest_dir, name), optimize=False)
    cache[key] = "tex/" + name
    return cache[key]


def material_info(mp, dest_tex, cache):
    m = mp.deref()
    mt = m.read_typetree()
    try:
        sh = m.read().m_Shader.deref().read()
        shader = sh.m_ParsedForm.m_Name if getattr(sh, "m_ParsedForm", None) else sh.m_Name   # 5.2: sin m_ParsedForm
    except Exception:
        shader = "?"
    sp = mt["m_SavedProperties"]
    mobj = m.read()
    texenvs = {}
    for k, v in mobj.m_SavedProperties.m_TexEnvs:
        nombre = k if isinstance(k, str) else k.name
        texenvs[nombre] = v.m_Texture
    floats = {(k if isinstance(k, str) else k["name"]): v for k, v in sp["m_Floats"]}
    colors = {(k if isinstance(k, str) else k["name"]): [v["r"], v["g"], v["b"], v["a"]] for k, v in sp["m_Colors"]}
    transparente = shader.startswith("Alpha") or "Transparent" in shader or shader == "Moo_SimpleSpecular"
    info = {"name": mt["m_Name"], "shader": shader,
            "diffuse": export_texture(texenvs.get("_MainTex"), dest_tex, cache,
                                      alpha=transparente or "CutOut" in shader),
            "normal": export_texture(texenvs.get("_NormalMap") or texenvs.get("_BumpMap"), dest_tex, cache, normal=True),
            "emissive": export_texture(texenvs.get("_EmissiveMap"), dest_tex, cache),
            "specular": export_texture(texenvs.get("_SpecMap"), dest_tex, cache),
            "color": colors.get("_Color", [1, 1, 1, 1]),
            "emissiveColor": colors.get("_EmissiveColor", [1, 1, 1, 1]),
            "emissiveFactor": floats.get("_EmissiveFactor", 0.0),
            "rimColor": colors.get("_RimColor", [0, 0, 0, 1]),
            "rimFactor": floats.get("_RimFactor", 0.0),
            "rimPower": floats.get("_RimPower", 1.0),
            "specularColor": colors.get("_SpecularColor", colors.get("_SpecColor", [1, 1, 1, 1])),
            "specularFactor": floats.get("_SpecularFactor", 0.0),
            "diffuseFactor": floats.get("_DiffuseFactor", 1.0),
            "subSurfaceColor": colors.get("_SubSurfaceColor", [0, 0, 0, 1]),
            "subSurfaceFactor": floats.get("_SubSurfaceFactor", 0.0),
            "transparent": transparente,
            "renderQueue": mt.get("m_CustomRenderQueue", -1)}
    return info


def export_cubemap(pptr, dest_dir, cache):
    """Cubemap como tira vertical de 6 caras (+X, −X, +Y, −Y, +Z, −Z, en el orden de Unity), cada una derecha."""
    from PIL import Image
    from UnityPy.export.Texture2DConverter import parse_image_data
    obj = pptr.deref()
    key = (obj.assets_file.name, obj.path_id, "cube")
    if key in cache:
        return cache[key]
    cube = obj.read()
    n = obj.read_typetree()["m_CompleteImageSize"]
    w, h = cube.m_Width, cube.m_Height
    tira = Image.new("RGB", (w, h * 6))
    for i in range(6):
        cara = parse_image_data(bytes(cube.image_data[i * n:(i + 1) * n]), w, h, cube.m_TextureFormat,
                                obj.version, obj.platform, getattr(cube, "m_PlatformBlob", None))
        tira.paste(cara.convert("RGB"), (0, i * h))
    name = f"{cube.m_Name}_cube.png".replace("/", "_")
    os.makedirs(dest_dir, exist_ok=True)
    tira.save(os.path.join(dest_dir, name))
    cache[key] = "tex/" + name
    return cache[key]


def material_props(mp, dest_tex, cache, max_lado=None):
    """Todas las propiedades guardadas del material, para emular su shader en la app (UnityShading.swift):
    colores, nombre completo del shader y cada textura asignada (la _MainTex con alfa: en los toon el alfa elige entre
    el escalón y la rampa; los cubemaps como tira de 6 caras; los normal maps reconstruidos)."""
    import re
    m = mp.deref()
    mo = m.read()
    sp = m.read_typetree()["m_SavedProperties"]
    colors = {(k if isinstance(k, str) else k["name"]): [v["r"], v["g"], v["b"], v["a"]] for k, v in sp["m_Colors"]}
    try:
        sh = mo.m_Shader.deref().read()
        s = getattr(sh, "m_Script", "") or ""
        s = s.decode("utf-8", "replace") if isinstance(s, (bytes, bytearray)) else s
        mm = re.search(r'Shader\s+"([^"]+)"', s)
        ruta = mm.group(1) if mm else sh.m_Name
    except Exception:
        ruta, s = "?", ""
    # Cola de render: la del material (m_CustomRenderQueue) o la etiqueta "Queue" del shader (la sala ordena con ella)
    colas = {"Background": 1000, "Geometry": 2000, "AlphaTest": 2450, "Transparent": 3000, "Overlay": 4000}
    try:
        cola = m.read_typetree().get("m_CustomRenderQueue", -1)
    except Exception:
        cola = -1
    if cola is None or cola < 0:
        mq = re.search(r'"Queue"\s*=\s*"(\w+)([+-]\d+)?"', s if ruta != "?" else "", re.I)
        cola = colas.get(mq.group(1), 2000) + int(mq.group(2) or 0) if mq else 2000
    tex = {}
    for k, v in mo.m_SavedProperties.m_TexEnvs:
        nombre = k if isinstance(k, str) else k.name
        t = v.m_Texture
        if t is None or t.m_PathID == 0:
            continue
        try:
            tipo = t.deref().type.name
        except Exception:
            continue
        if tipo == "Cubemap":
            rel = export_cubemap(t, dest_tex, cache)
        elif nombre in ("_NormalMap", "_BumpMap"):
            rel = export_texture(t, dest_tex, cache, normal=True, max_lado=max_lado)
        else:
            # _SpecMap también: su alfa es la máscara de brillo del toon (exponente y desenfoque del reflejo)
            rel = export_texture(t, dest_tex, cache, alpha=nombre in ("_MainTex", "_SpecMap"), max_lado=max_lado)
        if rel:
            try:   # TextureWrapMode de Unity: 0 Repeat, 1 Clamp (el degradado de la atmósfera es Clamp)
                wrap = t.deref().read_typetree()["m_TextureSettings"]["m_WrapMode"]
            except Exception:
                wrap = 0
            tex[nombre] = {"path": rel, "scale": [v.m_Scale.x, v.m_Scale.y], "offset": [v.m_Offset.x, v.m_Offset.y],
                           "wrap": wrap}
    return {"shaderPath": ruta, "colors": colors, "tex": tex, "queue": cola}


# ---------- extracción de una raza ----------

def clips_de_audiencia(raza, por_nombre):
    """({tono: clip}, {estado en minúsculas: clip}) del Animator de la audiencia."""
    idles = dict(IDLES)
    if not any(n in por_nombre for n in idles.values()):
        # Los antaranos tienen su propio set de clips: se usa su primer idle como friendly
        propios = sorted(n for n in por_nombre if "idle" in n.lower())
        idles = {"friendly": propios[0]} if propios else {}
    habla = {}
    if raza == "antaran":
        # Sus frases van con número impar y cada una vuelve a su propio idle, el número siguiente (01_…_intro → 02_…_idle_…):
        # la app lo pide como tono «<estado>_idle».
        numero = {n[:2]: n for n in por_nombre}
        for estado in ESTADOS_ANTARAN:
            habla[estado] = next(n for n in por_nombre if n.lower() == estado)
            habla[estado + "_idle"] = numero[f"{int(estado[:2]) + 1:02d}"]
    else:
        minus = {n.lower(): n for n in por_nombre}
        for estado in sorted(ESTADOS_HABLA):
            clip = minus.get(estado.lower())
            if clip is None:
                # El estado y el clip difieren a veces (005_Memory_Positive_Hello → 005_mem_positive_hello): mismo número
                cands = [n for n in por_nombre if n[:4] == estado[:4] and "idle" not in n.lower()]
                clip = cands[0] if len(cands) == 1 else None
            if clip is not None:
                habla[estado.lower()] = clip
    return idles, habla


def guardar_gestos(out_dir, por_nombre, clips):
    """gestos.json: los efectos del cuerpo (eventos PlayAudio de cada clip: pasos, brazos, cambios de ánimo) por instante."""
    leidos = {k: por_nombre[n].read() for k, n in clips.items() if n in por_nombre}
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "gestos.json"), "w") as f:
        json.dump({k: {"duration": round(c.m_MuscleClip.m_StopTime - c.m_MuscleClip.m_StartTime, 3),
                       "sounds": [{"at": round(e.time, 3), "key": e.data.split(",")[0].strip()} for e in c.m_Events if e.functionName == "PlayAudio"]}
                   for k, c in leidos.items()}, f, indent=1)


def extraer_gestos(env_res, container, raza):
    """--gestos: solo gestos.json, sin rehacer el modelo."""
    root = next(iter(env_res.files.values())).objects[container[f"contentprefabs/audiences/race_{raza}_audience"]].read()
    ctrl = comp(find_animator(root), "Animator").read().m_Controller.deref().read()
    por_nombre = {}
    for p in ctrl.m_AnimationClips:
        o = p.deref()
        por_nombre.setdefault(o.read().m_Name, o)
    idles, habla = clips_de_audiencia(raza, por_nombre)
    guardar_gestos(os.path.join(OUT_ROOT, raza), por_nombre, {**idles, **habla})


def extraer(env_res, container, raza, force):
    out_dir = os.path.join(OUT_ROOT, raza)
    if os.path.exists(os.path.join(out_dir, "personaje.json")) and not force:
        print(f"{raza}: ya existe (usa --force)")
        return True
    ruta = f"contentprefabs/audiences/race_{raza}_audience"
    if ruta not in container:
        print(f"{raza}: sin prefab de audiencia")
        return False
    af = next(iter(env_res.files.values()))
    root = af.objects[container[ruta]].read()
    anim_go = find_animator(root)
    if anim_go is None:
        print(f"{raza}: el prefab no tiene un líder con Animator")
        return False

    # Cadena de ancestros desde la raíz del prefab hasta el Animator
    def path_to(go, target, acc):
        acc = acc + [go]
        if go.object_reader.path_id == target.object_reader.path_id:
            return acc
        for ch in children(go):
            r = path_to(ch, target, acc)
            if r:
                return r
        return None

    chain = path_to(root, anim_go, [])
    nodes, by_tr, by_hash = [], {}, {}
    layer = anim_go.m_Layer

    def add_node(go, parent, rel):
        tr = transform(go)
        idx = len(nodes)
        nodes.append({"name": go.m_Name, "parent": parent,
                      "t": rh_pos(v3(tr.m_LocalPosition)), "r": rh_quat(q4(tr.m_LocalRotation)),
                      "s": list(v3(tr.m_LocalScale)), "active": bool(go.m_IsActive)})
        by_tr[transform_pid(go)] = idx
        if rel is not None:
            by_hash[zlib.crc32(rel.encode())] = idx
        return idx

    def transform_pid(go):
        o = comp(go, "Transform") or comp(go, "RectTransform")
        return (o.assets_file.name, o.path_id)

    parent = -1
    for go in chain[:-1]:
        parent = add_node(go, parent, None)
    smrs = []

    rigidos = []   # (go, MeshRenderer, nodo): mallas sin skinning del líder (tableta Psilon, fondo Bulrathi) y de la sala

    def walk(go, parent, rel, act=True):
        idx = add_node(go, parent, rel)
        act = act and bool(go.m_IsActive) and go.m_Name not in EXCLUIR_SALA
        smr = comp(go, "SkinnedMeshRenderer")
        if smr is not None:
            smrs.append((go, smr, idx, rel))
        mr = comp(go, "MeshRenderer")
        if mr is not None and act:
            rigidos.append((go, mr, idx))
        cam = comp(go, "Camera")
        if cam is not None:
            cams.append((go, cam, idx))
        for ch in children(go):
            walk(ch, idx, ch.m_Name if rel == "" else f"{rel}/{ch.m_Name}", act)

    cams = []
    walk(anim_go, parent, "")
    root_idx = by_hash[zlib.crc32(b"")]

    # Sala de audiencia: el resto del prefab (Background, Room, environment, naves…), colgado de los mismos ancestros.
    # Solo lo activo, como lo instancia StageAudienceView.Launch.
    en_cadena = {g.object_reader.path_id for g in chain}

    # FOVToCamera (Mrrshan, Klackon) cambia de fondo en su primer Update: fuera de la intro activa NormalBackground
    # y apaga IntroBackground (con sus luces). Campos: FOVObject, FOVFactor, Diplomacy, NormalBackground, IntroBackground…
    # La sala de la intro va aparte (clave «intro»): la app la pone mientras actúa 001_neutral_introduction.
    forzado, sala_intro, nodo_normal = {}, [], None
    try:
        from extraer_gnn import Raw, mono
        m = mono(cams[0][0], "FOVToCamera") if cams else None
        if m is not None:
            r = Raw(m)
            r.pptr(); r.f32()
            if r.boolean():
                forzado[r.pptr()[1]] = True
                forzado[r.pptr()[1]] = False
    except Exception as e:
        print(f"  {raza}: FOVToCamera ilegible ({e})")

    def activo(go):
        return forzado.get(go.object_reader.path_id, bool(go.m_IsActive))

    def walk_sala(go, parent, destino=rigidos):
        nonlocal nodo_normal
        pid = go.object_reader.path_id
        if pid in forzado and destino is rigidos:
            if forzado[pid]:
                nodo_normal = len(nodes)
            else:
                sala_intro.append((go, parent))
        if not activo(go) or go.m_Name in EXCLUIR_SALA:
            return
        idx = add_node(go, parent, None)
        mr = comp(go, "MeshRenderer")
        if mr is not None:
            destino.append((go, mr, idx))
        for ch in children(go):
            walk_sala(ch, idx, destino)

    for i, go in enumerate(chain[:-1]):
        for ch in children(go):
            if ch.object_reader.path_id not in en_cadena:
                walk_sala(ch, i)
    rigidos_intro = []
    for go, padre in sala_intro:   # los nodos al final, para no correr los índices de los demás
        forzado[go.object_reader.path_id] = True
        walk_sala(go, padre, rigidos_intro)
        forzado[go.object_reader.path_id] = False

    # Mallas
    b = Bin()
    tex_dir = os.path.join(out_dir, "tex")
    cache, materiales, mat_index, mallas = {}, [], {}, []
    from UnityPy.helpers.MeshHelper import MeshHandler
    for go, smr_o, node_idx, rel in smrs:
        smr = smr_o.read()
        smr_tt = smr_o.read_typetree()
        if not smr_tt.get("m_Enabled", 1) or not go.m_IsActive:
            continue
        mesh_o = smr.m_Mesh.deref()
        mesh = mesh_o.read()
        mtt = mesh_o.read_typetree()
        h = MeshHandler(mesh)
        h.process()
        n = h.m_VertexCount
        pos = np.array(h.m_Vertices, dtype=np.float32).reshape(n, 3)
        nor = np.array(h.m_Normals, dtype=np.float32).reshape(n, 3) if h.m_Normals else None
        uv = np.array(h.m_UV0, dtype=np.float32).reshape(n, 2) if h.m_UV0 else None
        tan = np.array(h.m_Tangents, dtype=np.float32).reshape(n, 4) if h.m_Tangents else None
        pos[:, 2] *= -1
        if nor is not None:
            nor[:, 2] *= -1
        if tan is not None:
            tan[:, 2] *= -1
            tan[:, 3] *= -1
        bones = []
        for bp in smr.m_Bones:
            o = bp.deref()
            bones.append(by_tr.get((o.assets_file.name, o.path_id), root_idx))
        bw = np.array(h.m_BoneWeights, dtype=np.float32).reshape(n, 4) if h.m_BoneWeights else np.tile([1, 0, 0, 0], (n, 1)).astype(np.float32)
        bi = np.array(h.m_BoneIndices, dtype=np.uint16).reshape(n, 4) if h.m_BoneIndices else np.zeros((n, 4), np.uint16)
        bind = [rh_mat(m) for m in mtt["m_BindPose"]]
        # Submallas: índices (invirtiendo el sentido de los triángulos por el cambio de mano)
        tris = h.get_triangles()
        subs = []
        mats = smr.m_Materials
        for si, t in enumerate(tris):
            arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
            mp = mats[min(si, len(mats) - 1)]
            mo = mp.deref()
            mk = (mo.assets_file.name, mo.path_id)
            if mk not in mat_index:
                mat_index[mk] = len(materiales)
                info = material_info(mp, tex_dir, cache)
                info.update(material_props(mp, tex_dir, cache))   # shaderPath, colors, tex (UnityShading.swift)
                info["floats"] = {(k if isinstance(k, str) else k["name"]): v
                                  for k, v in mp.deref().read_typetree()["m_SavedProperties"]["m_Floats"]}
                materiales.append(info)
            subs.append({"indices": b.add(arr.ravel(), "<u4"), "count": int(arr.size), "material": mat_index[mk]})
        # Blendshapes: deltas dispersos (índice de vértice + delta de posición y normal)
        morphs = []
        shp = mtt["m_Shapes"]
        if shp["channels"]:
            verts = shp["vertices"]
            for ch in shp["channels"]:
                if ch["frameCount"] < 1:
                    continue
                s = shp["shapes"][ch["frameIndex"] + ch["frameCount"] - 1]   # último frame (peso 100)
                vv = verts[s["firstVertex"]:s["firstVertex"] + s["vertexCount"]]
                idxs = [x["index"] for x in vv]
                dp = [[x["vertex"]["x"], x["vertex"]["y"], -x["vertex"]["z"]] for x in vv]
                dn = [[x["normal"]["x"], x["normal"]["y"], -x["normal"]["z"]] for x in vv]
                morphs.append({"name": ch["name"], "count": len(idxs),
                               "hash": ch["nameHash"],   # el clip liga el blendshape por el nameHash del canal
                               "indices": b.add(idxs, "<u4"), "dpos": b.add(dp, "<f4"), "dnor": b.add(dn, "<f4")})
        mallas.append({"name": mesh.m_Name, "node": node_idx, "path": rel, "vertexCount": n,
                       "positions": b.add(pos, "<f4"),
                       "normals": b.add(nor, "<f4") if nor is not None else None,
                       "uv": b.add(uv, "<f4") if uv is not None else None,
                       "tangents": b.add(tan, "<f4") if tan is not None else None,
                       "boneWeights": b.add(bw, "<f4"), "boneIndices": b.add(bi, "<u2"),
                       "bones": bones, "bindPoses": b.add(bind, "<f4"),
                       "submeshes": subs, "morphs": morphs})

    # Mallas rígidas: geometría en el espacio de su nodo (la app la cuelga de él, así sigue la animación)
    props, props_intro = [], []
    for nro, (go, mr_o, node_idx) in enumerate(rigidos + rigidos_intro):
        if not mr_o.read_typetree().get("m_Enabled", 1):
            continue
        mf = comp(go, "MeshFilter")
        if mf is None or mf.read().m_Mesh.m_PathID == 0:
            continue
        mesh = mf.read().m_Mesh.deref().read()
        h = MeshHandler(mesh)
        h.process()
        n = h.m_VertexCount
        if n == 0:
            continue
        pos = np.array(h.m_Vertices, dtype=np.float32).reshape(n, 3)
        nor = np.array(h.m_Normals, dtype=np.float32).reshape(n, 3) if h.m_Normals else None
        uv = np.array(h.m_UV0, dtype=np.float32).reshape(n, 2) if h.m_UV0 else None
        # Tercer juego de UV (TEXCOORD2): lo usa la máscara animada de las partículas (luces del Darlok)
        uv3 = getattr(h, "m_UV2", None)
        uv3 = np.array(uv3, dtype=np.float32).reshape(n, 2) if uv3 else None
        tan = np.array(h.m_Tangents, dtype=np.float32).reshape(n, 4) if h.m_Tangents else None
        col = None
        if getattr(h, "m_Colors", None):
            col = np.array(h.m_Colors, dtype=np.float32).reshape(n, -1)[:, :4]
            if col.max() > 1.5:
                col = col / 255.0
        pos[:, 2] *= -1
        if nor is not None:
            nor[:, 2] *= -1
        if tan is not None:
            tan[:, 2] *= -1
            tan[:, 3] *= -1
        subs = []
        mats = mr_o.read().m_Materials
        for si, t in enumerate(h.get_triangles()):
            if not mats:
                break
            mp = mats[min(si, len(mats) - 1)]
            if mp.m_PathID == 0:
                continue
            mo = mp.deref()
            mk = (mo.assets_file.name, mo.path_id)
            if mk not in mat_index:
                info = material_props(mp, tex_dir, cache, max_lado=TEX_SALA)
                if info["shaderPath"] in SHADERS_INVISIBLES:
                    mat_index[mk] = None
                    continue
                mt = mo.read_typetree()
                info.update({"name": mt["m_Name"], "shader": info["shaderPath"], "diffuse": None, "normal": None,
                             "emissive": None, "specular": None, "color": info["colors"].get("_Color", [1, 1, 1, 1]),
                             "emissiveFactor": 0.0, "rimColor": [0, 0, 0, 1], "rimFactor": 0.0, "rimPower": 1.0,
                             "specularColor": [1, 1, 1, 1], "specularFactor": 0.0, "diffuseFactor": 1.0,
                             "subSurfaceColor": [0, 0, 0, 1], "subSurfaceFactor": 0.0, "transparent": False,
                             "floats": {(k if isinstance(k, str) else k["name"]): v
                                        for k, v in mt["m_SavedProperties"]["m_Floats"]}})
                if "ToonShader" in info["shaderPath"]:
                    # El toon de la sala (anillos Psilon, trono Gnolam) también tiene camino aproximado en la app
                    info["normal"] = (info["tex"].get("_NormalMap") or info["tex"].get("_BumpMap") or {}).get("path")
                mat_index[mk] = len(materiales)
                materiales.append(info)
            if mat_index[mk] is None:
                continue
            arr = np.array(t, dtype=np.uint32).reshape(-1, 3)[:, [0, 2, 1]]
            subs.append({"indices": b.add(arr.ravel(), "<u4"), "count": int(arr.size), "material": mat_index[mk]})
        if not subs:
            continue
        (props if nro < len(rigidos) else props_intro).append({
                      "name": go.m_Name, "node": node_idx, "vertexCount": n,
                      "positions": b.add(pos, "<f4"),
                      "normals": b.add(nor, "<f4") if nor is not None else None,
                      "uv": b.add(uv, "<f4") if uv is not None else None,
                      "uv3": b.add(uv3, "<f4") if uv3 is not None else None,
                      "tangents": b.add(tan, "<f4") if tan is not None else None,
                      "colors": b.add(col, "<f4") if col is not None else None,
                      "submeshes": subs})

    # Ambiente (RenderSettingsApply.Apply al abrir la audiencia) y color de fondo de la cámara
    escena = None
    try:
        from extraer_gnn import Raw, mono   # import tardío: extraer_gnn importa este módulo
        m = mono(root, "RenderSettingsApply")
        if m is not None:
            r = Raw(m)
            modo = r.i32(); fog = r.boolean(); fog_col = r.color(); fog_modo = r.i32(); dens = r.f32()
            ini = r.f32(); fin = r.f32(); amb = r.color()
            escena = {"ambientMode": modo, "ambient": amb[:3], "fog": fog, "fogMode": fog_modo, "fogColor": fog_col[:3],
                      "fogDensity": dens, "fogStart": ini, "fogEnd": fin}
    except Exception as e:
        print(f"  {raza}: sin RenderSettingsApply ({e})")

    # Cámara (la del plano del líder)
    camara = None
    if cams:
        go, c, idx = cams[0]
        ct = c.read_typetree()
        bg = ct["m_BackGroundColor"]
        camara = {"node": idx, "fov": ct["field of view"], "near": ct["near clip plane"], "far": ct["far clip plane"],
                  "clearFlags": ct["m_ClearFlags"], "background": [bg["r"], bg["g"], bg["b"]]}
        # FOVToCamera (Mrrshan, Klackon): en diplomacia fieldOfView = FOVObject.localPosition.y × FOVFactor cada cuadro,
        # y el Animator mueve ese nodo («Lens»)
        try:
            from extraer_gnn import Raw, mono
            m = mono(go, "FOVToCamera")
            if m is not None:
                r = Raw(m)
                _, lens = r.pptr(); factor = r.f32(); diplo = r.boolean()
                tr_lens = m.assets_file.objects[lens].read()
                n = by_tr.get((tr_lens.assets_file.name, lens))
                if n is not None and diplo:
                    camara["fovNode"] = n; camara["fovFactor"] = factor
        except Exception as e:
            print(f"  {raza}: FOVToCamera ilegible ({e})")

    # Luces del prefab que alumbran la capa del líder, en coordenadas del mundo del prefab
    luces, luces_intro = [], []

    def walk_lights(go, wpos, wrot, wscale):
        tr = transform(go)
        lp, lr, ls = v3(tr.m_LocalPosition), q4(tr.m_LocalRotation), v3(tr.m_LocalScale)
        p = qrot(wrot, (lp[0] * wscale[0], lp[1] * wscale[1], lp[2] * wscale[2]))
        npos = (wpos[0] + p[0], wpos[1] + p[1], wpos[2] + p[2])
        nrot = qmul(wrot, lr)
        nscale = (wscale[0] * ls[0], wscale[1] * ls[1], wscale[2] * ls[2])
        if not activo(go):
            return
        lo = comp(go, "Light")
        if lo is not None:
            lt = lo.read_typetree()
            if lt.get("m_Enabled", 1) and (lt["m_CullingMask"]["m_Bits"] >> layer) & 1:
                tipos = {0: "spot", 1: "directional", 2: "point"}
                col = lt["m_Color"]
                destino.append({"name": go.m_Name, "type": tipos.get(lt["m_Type"], "point"),
                              "color": [col["r"], col["g"], col["b"]], "intensity": lt["m_Intensity"],
                              "range": lt["m_Range"], "spotAngle": lt["m_SpotAngle"],
                              "t": rh_pos(npos), "r": rh_quat(nrot)})
        for ch in children(go):
            walk_lights(ch, npos, nrot, nscale)

    destino = luces
    walk_lights(root, (0, 0, 0), (0, 0, 0, 1), (1, 1, 1))
    if rigidos_intro:
        forzado = {k: not v for k, v in forzado.items()}
        destino = luces_intro
        walk_lights(root, (0, 0, 0), (0, 0, 0, 1), (1, 1, 1))

    # Clips idle
    animator = comp(anim_go, "Animator").read()
    ctrl = animator.m_Controller.deref().read()
    por_nombre = {}
    for p in ctrl.m_AnimationClips:
        o = p.deref()
        por_nombre.setdefault(o.read().m_Name, o)
    morph_by_hash = {}
    for mi, m in enumerate(mallas):
        path_hash = zlib.crc32(m["path"].encode())
        for ki, mo in enumerate(m["morphs"]):
            morph_by_hash[(path_hash, mo["hash"])] = (mi, ki)
    clips = {}
    idles, habla = clips_de_audiencia(raza, por_nombre)
    guardar_gestos(out_dir, por_nombre, {**idles, **habla})
    for tono, nombre in list(idles.items()) + list(habla.items()):
        o = por_nombre.get(nombre)
        if o is None:
            continue
        tt = o.read_typetree()
        dur = tt["m_MuscleClip"]["m_StopTime"] - tt["m_MuscleClip"]["m_StartTime"]
        # Los clips de habla van a 15 fps (la app interpola): a 30 el Trilarian pasaba de 70 MB
        fps = FPS if tono in IDLES else FPS / 2
        nf = max(2, int(round(dur * fps)) + 1)
        times = np.linspace(tt["m_MuscleClip"]["m_StartTime"], tt["m_MuscleClip"]["m_StopTime"], nf)
        vals, gbs = bake_clip(tt, times)
        pistas, sin_destino = [], 0
        for bnd, k, ncurv in bindings_layout(gbs):
            tid = bnd.get("classID", bnd.get("typeID"))
            v = vals[k:k + ncurv].T          # frames × curvas
            if tid == 4:
                node = by_hash.get(bnd["path"])
                if node is None:
                    sin_destino += 1
                    continue
                attr = bnd["attribute"]
                if attr == 1:
                    data, kind = v * [1, 1, -1], "t"
                elif attr == 2:
                    q = v / np.linalg.norm(v, axis=1, keepdims=True).clip(1e-9)
                    data, kind = q * [-1, -1, 1, 1], "r"
                elif attr == 3:
                    data, kind = v, "s"
                else:
                    sin_destino += 1
                    continue
                if np.ptp(data, axis=0).max() < 1e-6:
                    # Constante en todo el clip: se fija como pose (puede diferir de la del prefab)
                    pistas.append({"node": node, "kind": kind, "const": [float(x) for x in data[0]]})
                else:
                    pistas.append({"node": node, "kind": kind, "off": b.add(data, "<f4")})
            elif tid == 137:
                key = (bnd["path"], bnd["attribute"])
                if key not in morph_by_hash:
                    sin_destino += 1
                    continue
                mi, ki = morph_by_hash[key]
                w = v[:, 0] / 100.0
                if np.ptp(w) < 1e-6:
                    pistas.append({"mesh": mi, "morph": ki, "kind": "w", "const": [float(w[0])]})
                else:
                    pistas.append({"mesh": mi, "morph": ki, "kind": "w", "off": b.add(w, "<f4")})
            else:
                sin_destino += 1
        clips[tono] = {"name": nombre, "frames": nf, "fps": fps, "duration": float(dur), "tracks": pistas}
        if tono in IDLES:
            print(f"  {raza} {nombre}: {nf} frames, {len(pistas)} pistas, {sin_destino} curvas sin destino")

    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "personaje.bin"), "wb") as f:
        f.write(b.buf)
    manifest = {"race": raza, "root": root_idx, "nodes": nodes, "camera": camara, "lights": luces,
                "meshes": mallas, "props": props, "scene": escena, "materials": materiales, "clips": clips}
    if props_intro:
        manifest["intro"] = {"normal": nodo_normal, "props": props_intro, "lights": luces_intro}
    with open(os.path.join(out_dir, "personaje.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    tam = sum(os.path.getsize(os.path.join(dp, fn)) for dp, _, fns in os.walk(out_dir) for fn in fns)
    print(f"{raza}: {len(nodes)} nodos, {len(mallas)} mallas, {len(props)} mallas rígidas, {len(materiales)} materiales, "
          f"{len(luces)} luces, {len(clips)} clips ({len(habla)} de habla), {tam / 1e6:.1f} MB")
    return True


def extraer_holograma(env_res, container, raza):
    """Materiales del holograma de la pantalla de Diplomacia (ContentPrefabs/DiplomacyView/<raza>, shader
    Moo/Characters/Character_Hologram_2): por renderer (mismo nombre que la malla de la audiencia), sus propiedades.
    Va a <raza>/holograma.json y sus texturas a <raza>/tex_holo/ (sin tocar las de la audiencia)."""
    ruta = f"contentprefabs/diplomacyview/{raza}"
    if ruta not in container:
        print(f"{raza}: sin prefab de holograma")
        return
    af = next(iter(env_res.files.values()))
    root = af.objects[container[ruta]].read()
    out_dir = os.path.join(OUT_ROOT, raza)
    tex_dir = os.path.join(out_dir, "tex_holo")
    cache, mats = {}, {}

    def walk(go):
        for tipo in ("SkinnedMeshRenderer", "MeshRenderer"):
            r = comp(go, tipo)
            if r is None:
                continue
            lista = []
            for mp in r.read().m_Materials:
                if mp.m_PathID == 0:   # hueco sin material
                    lista.append(None)
                    continue
                props = material_props(mp, tex_dir, cache)
                for t in props["tex"].values():
                    t["path"] = "tex_holo/" + t["path"][4:]
                props["name"] = mp.deref().read_typetree()["m_Name"]
                props["floats"] = {(k if isinstance(k, str) else k["name"]): v
                                   for k, v in mp.deref().read_typetree()["m_SavedProperties"]["m_Floats"]}
                lista.append(props)
            mats[go.m_Name] = lista
        for ch in children(go):
            walk(ch)

    walk(root)
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "holograma.json"), "w") as f:
        json.dump({"source": ruta, "renderers": mats}, f, indent=1)
    print(f"{raza}: holograma con {len(mats)} renderers")


def ambiente_menu():
    """Escena del menú principal donde MainMenuController.LoadEmperors instancia a los emperadores (el nivel con
    EmperorContainter): ambiente plano y luces activas de la escena que alcanzan la capa Holographic (24), con su
    rotación relativa a EmperorContainter."""
    for f in sorted(os.listdir(DATA_DIR)):
        if not f.startswith("level") or f.endswith(".resS"):
            continue
        env = UnityPy.load(os.path.join(DATA_DIR, f))
        objs = list(env.objects)
        cont = next((o.read() for o in objs if o.type.name == "GameObject" and o.read().m_Name == "EmperorContainter"), None)
        if cont is None:
            continue

        def mundo(go):   # (rotación, activo en jerarquía)
            rot, activo, t = (0, 0, 0, 1), True, transform(go)
            while t is not None:
                g = t.m_GameObject.read()
                activo = activo and bool(g.m_IsActive)
                rot = qmul(q4(t.m_LocalRotation), rot)
                t = t.m_Father.read() if t.m_Father.path_id else None
            return rot, activo
        crot, _ = mundo(cont)
        luces = []
        for o in objs:
            if o.type.name != "Light":
                continue
            lt = o.read_typetree()
            go = o.read().m_GameObject.read()
            rot, activo = mundo(go)
            if not (activo and lt.get("m_Enabled", 1) and (lt["m_CullingMask"]["m_Bits"] >> 24) & 1):
                continue
            col = lt["m_Color"]
            luces.append({"name": go.m_Name, "type": {0: "spot", 1: "directional", 2: "point"}.get(lt["m_Type"], "point"),
                          "color": [col["r"], col["g"], col["b"]], "intensity": lt["m_Intensity"], "range": lt["m_Range"],
                          "spotAngle": lt["m_SpotAngle"], "renderMode": lt.get("m_RenderMode", 0),
                          "_rot": qmul((-crot[0], -crot[1], -crot[2], crot[3]), rot)})
        rs = next(o for o in objs if o.type.name == "RenderSettings").read_typetree()
        c, k = rs["m_AmbientSkyColor"], rs.get("m_AmbientIntensity", 1)
        return {"level": f, "ambientMode": rs["m_AmbientMode"], "ambient": [c["r"] * k, c["g"] * k, c["b"] * k],
                "_escena": luces}
    return None


def extraer_seleccion(env_res, container, raza, ambiente):
    """Luces del emperador de la selección de raza (ContentPrefabs/RaceSelection/<raza>, MainMenuController.LoadEmperors).
    El modelo es el mismo de la audiencia; cambian las luces y el ambiente (el del menú). Las luces van en el espacio del
    nodo con Animator (la app las pone sobre el líder de la audiencia, que está en otro lugar del mundo) y filtradas por
    la capa de las mallas del líder. LightFade sube cada luz por su curva hasta curva(fin) × IntensityFactor."""
    ruta = f"contentprefabs/raceselection/{raza}"
    if ruta not in container:
        print(f"{raza}: sin prefab de selección de raza")
        return
    from extraer_gnn import Raw, mono
    af = next(iter(env_res.files.values()))
    root = af.objects[container[ruta]].read()
    anim_go = find_animator(root)
    if anim_go is None:
        print(f"{raza}: la selección de raza no tiene líder con Animator")
        return

    def capa_mallas(go):
        if comp(go, "SkinnedMeshRenderer") is not None and go.m_IsActive:
            return go.m_Layer
        for ch in children(go):
            c = capa_mallas(ch)
            if c is not None:
                return c
        return None
    capa = capa_mallas(anim_go)
    capa = anim_go.m_Layer if capa is None else capa

    def qinv(q):
        return (-q[0], -q[1], -q[2], q[3])

    luces, ancla = [], []

    def walk(go, wpos, wrot, wesc, activo):   # escala uniforme (el grupo Lights de Human va a 1,923)
        tr = transform(go)
        p = qrot(wrot, tuple(wesc * x for x in v3(tr.m_LocalPosition)))
        npos = (wpos[0] + p[0], wpos[1] + p[1], wpos[2] + p[2])
        nrot = qmul(wrot, q4(tr.m_LocalRotation))
        nesc = wesc * v3(tr.m_LocalScale)[0]
        activo = activo and bool(go.m_IsActive)
        if go.object_reader.path_id == anim_go.object_reader.path_id:
            ancla.append((npos, nrot, nesc))
        lo = comp(go, "Light")
        if lo is not None and activo:
            lt = lo.read_typetree()
            if lt.get("m_Enabled", 1) and (lt["m_CullingMask"]["m_Bits"] >> capa) & 1:
                intensidad = lt["m_Intensity"]
                m = mono(go, "LightFade")
                if m is not None:   # IntensityFactor, WaitTime, curveIntensity (claves de 16 bytes)
                    r = Raw(m)
                    factor, _ = r.f32(), r.f32()
                    claves = [(r.f32(), r.f32(), r.f32(), r.f32()) for _ in range(r.i32())]
                    intensidad = factor * (claves[-1][1] if claves else 1)
                col = lt["m_Color"]
                luces.append({"name": go.m_Name, "type": {0: "spot", 1: "directional", 2: "point"}.get(lt["m_Type"], "point"),
                              "color": [col["r"], col["g"], col["b"]], "intensity": intensidad,
                              "range": lt["m_Range"], "spotAngle": lt["m_SpotAngle"], "renderMode": lt.get("m_RenderMode", 0),
                              "_w": (npos, nrot)})
        for ch in children(go):
            walk(ch, npos, nrot, nesc, activo)

    walk(root, (0, 0, 0), (0, 0, 0, 1), 1.0, True)
    apos, arot, aesc = ancla[0]
    ainv = qinv(arot)
    for l in luces:   # al espacio del Animator: posición y alcance en sus unidades (el líder va a 1,05² en Human)
        pos, rot = l.pop("_w")
        d = qrot(ainv, (pos[0] - apos[0], pos[1] - apos[1], pos[2] - apos[2]))
        l["t"] = rh_pos(tuple(x / aesc for x in d))
        l["r"] = rh_quat(qmul(ainv, rot))
        l["range"] /= aesc
    out = {"source": ruta, "layer": capa, "space": "animator", "lights": luces}
    if ambiente:   # luces de la escena (direccionales): el prefab cuelga de EmperorContainter sin rotación propia
        for e in ambiente["_escena"]:
            if capa != 24 or e["type"] != "directional":
                continue
            l = {k: v for k, v in e.items() if k != "_rot"}
            l["t"] = [0, 0, 0]
            l["r"] = rh_quat(qmul(ainv, qmul(q4(transform(root).m_LocalRotation), e["_rot"])))
            luces.append(l)
        out.update({k: v for k, v in ambiente.items() if k != "_escena"})
    os.makedirs(os.path.join(OUT_ROOT, raza), exist_ok=True)
    with open(os.path.join(OUT_ROOT, raza, "seleccion.json"), "w") as f:
        json.dump(out, f, indent=1)
    print(f"{raza}: selección de raza con {len(luces)} luces (capa {capa})")


def eventos_audiencia(rm, externos):
    """GameplayData/AudienceEvent (TextAsset YAML): [(evento, tipo, sonido, estado del Animator)] de cada frase con voz."""
    import re
    ptr = next(p for r, p in rm["m_Container"] if r == "gameplaydata/audienceevent")
    env = UnityPy.load(os.path.join(DATA_DIR, externos[ptr["m_FileID"] - 1]))
    t = next(iter(env.files.values())).objects[ptr["m_PathID"]].read().m_Script
    texto = t.decode("utf-8", "replace") if isinstance(t, (bytes, bytearray)) else t
    filas, evento, tipo, estado = [], None, None, None
    for linea in texto.splitlines():
        if linea.lstrip().startswith("#"):
            continue
        if m := re.match(r"\s+- key:\s*(\S+)", linea):
            evento = m.group(1)
        elif m := re.match(r"\s+- type:\s*(\S+)", linea):
            tipo, estado = m.group(1), None
        elif m := re.match(r"\s+animatorState:\s*(\S+)", linea):
            estado = m.group(1)
        elif m := re.match(r"\s+sound:\s*(.+?)\s*$", linea):
            filas.append((evento, tipo, m.group(1), estado))
    return filas


def extraer_voces(razas, force):
    """Voces de los emperadores (audio/emperors/<raza>/…, en inglés; el ruso va aparte en audio/russian) a
    <raíz>/extracted/audio/emperors/…, en AAC como tools/extraer_audio.py (misma ruta del juego en minúsculas)."""
    from extraer_audio import contenedor_audio, extraer_clips
    hechas = extraer_clips([e for e in contenedor_audio("audio/emperors/") if e[0].split("/")[1] in razas], force, "voces")
    print(f"[voces] listo: {len(hechas)} clips")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    force = "--force" in sys.argv
    if "--voces" in sys.argv:   # solo las voces (no toca los modelos)
        extraer_voces(set(args or RAZAS), force)
        return
    env_main = UnityPy.load(os.path.join(DATA_DIR, "mainData"))
    archivo = next(iter(env_main.files.values()))
    externos = [e.path for e in archivo.externals]
    rm = next(o for o in env_main.objects if o.type.name == "ResourceManager").read_typetree()
    filas = eventos_audiencia(rm, externos)
    ESTADOS_HABLA.update(e for _, _, _, e in filas if e)
    print(f"AudienceEvent: {len(filas)} frases con voz, {len(ESTADOS_HABLA)} estados de habla")
    container = {}
    for ruta, ptr in rm["m_Container"]:
        if ruta.startswith(("contentprefabs/audiences/", "contentprefabs/diplomacyview/", "contentprefabs/raceselection/")) \
                and externos[ptr["m_FileID"] - 1] == "resources.assets":
            container[ruta] = ptr["m_PathID"]
    # Con «unity default resources»: los Quad de varias salas (pantallas del Bulrathi) son mallas de Unity
    env_res = UnityPy.load(os.path.join(DATA_DIR, "resources.assets"),
                           rutas.RECURSOS_UNITY)
    ok, fallaron = [], []
    ambiente = ambiente_menu() if "--holograma" not in sys.argv else None
    for i, raza in enumerate(args or RAZAS):
        rutas.avance(i, len(args or RAZAS))
        try:
            if "--holograma" in sys.argv:   # solo holograma.json (rápido; no toca personaje.json)
                extraer_holograma(env_res, container, raza)
                continue
            if "--gestos" in sys.argv:   # solo gestos.json (efectos del cuerpo en la audiencia)
                extraer_gestos(env_res, container, raza)
                continue
            if "--seleccion" in sys.argv:   # solo seleccion.json (luces de la selección de raza)
                extraer_seleccion(env_res, container, raza, ambiente)
                continue
            if extraer(env_res, container, raza, force):
                extraer_holograma(env_res, container, raza)
                extraer_seleccion(env_res, container, raza, ambiente)
                ok.append(raza)
        except Exception as e:
            import traceback
            traceback.print_exc()
            print(f"{raza}: falló ({e})")
            fallaron.append(raza)
    print("listas:", " ".join(ok))
    if fallaron:
        print("fallaron:", " ".join(fallaron))
        sys.exit(1)


if __name__ == "__main__":
    main()
