#!/usr/bin/env python3
"""
Prepara los datos del port a partir del juego del jugador (contrato: docs/installer.md). Solo lectura sobre el juego.

  python -I -B tools/instalar/instalar.py [--game <app, carpeta o .pkg de GOG>] [--ucp <zip o carpeta>] --data <raíz>
         --patcher "<comando>" [--renderer "<comando>"] [--check] [--only <paso>]

- --patcher: se llama como <comando> <Managed> <salida>. --renderer: el ejecutable de MooMac, que dibuja los dos cuadros
  fijos de los antaranos (MOO_RENDER_PORTRAIT); sin él se omiten y la app usa el 3D.
- --mods y --mods-config (o MOO_MODS_DIR y MOO_MODS_CONFIG_FILE): carpeta de mods y mods.json, para pruebas.
- stdout: una línea JSON por aviso; stderr: registro.
- <raíz>/ucp guarda los archivos del UCP del jugador, para rehacer pasos sin volver a pedir la descarga.

Cada paso se arma en <raíz>/.install-*/<paso> y reemplaza solo lo suyo cuando está completo. install.json guarda por paso
su versión, la huella (tamaño y fecha) de lo que leyó y lo que dejó; --check compara eso, sin importar numpy ni UnityPy.
Al cambiar lo que produce un script (o el parchador), subir la versión de su paso.
"""
import argparse
import csv
import fcntl
import fnmatch
import glob
import hashlib
import io
import json
import os
import plistlib
import queue
import re
import resource
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CASA = os.path.expanduser("~")
MOD = "Unofficial Code Patch"
UCP_VERSION = "6.4b"
# sha256 de Assembly-CSharp.dll del UCP 6.4b en cada tienda
UCP_DLL = {"79983318e7bbf621125564254115f67f3ff0386fdf068bccf96827de23ba1be2": "gog",
           "21b01e29e201895e5b2e544346c359f7a3b67ba06a4585a3ae838521232c5db3": "steam"}
CARPETA_DLL = {"gog": "GOG-OSX", "steam": "STEAM-OSX"}
UNITY = ["Data/*", "Data/Resources/*", "unity default resources"]   # «Data/*»: solo el primer nivel (ver coincide)
LINKS = ["Data/StreamingAssets/LinkTables/*"]
RAZAS = ["human", "psilon", "alkari", "bulrathi", "darlok", "elerian", "gnolam", "klackon", "meklar", "mrrshan", "sakkra",
         "silicoid", "terran", "trilarian"]


class Paso:
    def __init__(self, version, entradas, salidas, trabajos, segundos, mb, antes=()):
        self.version, self.entradas, self.salidas = version, entradas, salidas
        self.trabajos = trabajos    # [(script y argumentos, unidades de avance)]
        self.segundos, self.mb = segundos, mb   # su peso en la barra y lo que ocupa
        self.antes = antes          # pasos cuya salida en extracted/ lee


def lotes(script, razas, n):
    return [([script, *razas[i::n], "--force"], len(razas[i::n])) for i in range(n)]


# En orden de partida: primero los largos (news es un solo trabajo: si parte tarde, al final queda solo él).
# Los de audio usan varios hilos (hilos_audio).
PASOS = {
    "news": Paso(1, UNITY, ["gnn", "audio/gnn", "audio/narrator"], [(["extraer_gnn.py", "--voces", "--force"], 1)], 100, 130),
    "characters": Paso(2, UNITY, ["personajes/*"], lotes("extraer_personajes.py", RAZAS + ["antaran"], 5), 180, 700),
    "council": Paso(1, UNITY, ["consejo"], lotes("extraer_consejo.py", RAZAS, 3), 45, 36),
    "resources": Paso(1, UNITY, ["Resources"], [(["extraer_recursos.py"], 1)], 2, 4),
    "voices": Paso(1, UNITY, ["audio/emperors"], [(["extraer_personajes.py", "--voces", "--force"], 1)], 110, 150),
    "sounds": Paso(2, UNITY + LINKS, ["audio/index.json", "audio/music", "audio/sfx", "audio/tactical", "audio/razas"],
                   [(["extraer_audio.py", "--force"], 1)], 70, 150),
    "advisor_voices": Paso(1, UNITY + LINKS, ["audio/advisors"], [(["extraer_asesor.py", "--force"], 1)], 50, 80,
                           antes=("resources",)),
    "advisors": Paso(1, UNITY, ["mentats/*"], lotes("extraer_mentat.py", RAZAS, 3), 100, 260),
    "colonization": Paso(2, UNITY, ["colonizacion/naves/*", "colonizacion/*", "audio/cutscenes"],
                         [(["extraer_colonizacion.py", "colonizationcinematic_", "--force"], 12),
                          (["extraer_colonizacion.py", "cinematics/ships/", "--force"], 14),
                          (["extraer_colonizacion.py", "--voces", "--force"], 2)], 40, 200),
    "victory": Paso(1, UNITY, ["victoria", "audio/victory"],
                    [(["extraer_victoria.py", "escenas"], 42), (["extraer_victoria.py", "--voces", "--force"], 2),
                     *((["extraer_victoria.py", "lideres", *RAZAS[i::3]], len(RAZAS[i::3])) for i in range(3))], 60, 115),
    # naves-extra (naves de un mod) vive en la misma carpeta: por eso las salidas van una por una
    "battles": Paso(1, UNITY + LINKS + ["Data/StreamingAssets/Tactical/*.swf"],
                    ["tactico/naves", "tactico/fx.json", "tactico/fx", "tactico/escena", "tactico/hud", "tactico/audio"],
                    [(["extraer_tactico_naves.py"], 331), (["extraer_tactico_fx.py"], 7)], 90, 325, antes=("resources",)),
    "structures": Paso(1, UNITY, ["assets/objetos_mapa"], [(["extraer_estructuras.py"], 1)], 25, 3),
    "planets": Paso(1, UNITY, ["assets/planets", "assets/stars", "assets/nebula", "assets/planet_globes",
                               "assets/manifest.json"], [(["extract_assets.py"], 1)], 12, 20),
    "system": Paso(1, UNITY, ["objetos_sistema"], [(["extraer_objetos_sistema.py"], 1)], 10, 13),
    "assault": Paso(1, UNITY, ["asalto"], [(["extraer_asalto.py"], 1)], 13, 35),
    "interface": Paso(1, ["Data/StreamingAssets/*.swf"], ["swf/*"], [(["extraer_swf.py"], 1)], 8, 30),
    "fonts": Paso(1, ["Data/StreamingAssets/fonts_common.swf"], ["fonts/*"],
                  [(["swf_fuentes_a_ttf.py", "{streaming}/fonts_common.swf", "{salida}/fonts"], 1)], 1, 1),
}
# Carpetas que se reemplazan enteras y donde también escriben otros (un mod con raza propia: los cuadros
# de --renderer): lo que el paso no hace se conserva, y en estos JSON también las claves que no son suyas
COMPARTIDAS = ("assets/objetos_mapa", "objetos_sistema", "personajes/antaran")
INDICES = {"assets/objetos_mapa/manifest.json": None, "objetos_sistema/objetos.json": "prefabs"}
CON_AUDIO = ("voices", "sounds", "news", "advisor_voices")
PATCHED = Paso(2, ["Data/Managed/*"], [], [], 4, 15)
TODOS = ["mirror", "patched", *PASOS, "mods"]


class Falla(Exception):
    def __init__(self, codigo, mensaje):
        super().__init__(mensaje)
        self.codigo = codigo


class Cancelado(BaseException):
    pass


def emitir(**d):
    print(json.dumps(d), flush=True)


def registro(*a):
    print(*a, file=sys.stderr, flush=True)


# ---------- el juego ----------

def buscar_data(ruta):
    """La carpeta Data de Unity (la que tiene mainData y Managed) dentro de una app o de una carpeta que la contiene."""
    base = os.path.abspath(ruta)
    for r, dirs, archivos in os.walk(base):
        if "mainData" in archivos and "Managed" in dirs:
            return r
        nivel = 0 if r == base else os.path.relpath(r, base).count("/") + 1
        # Sin bajar a otras apps ni a carpetas que no llevan al juego
        dirs[:] = sorted(d for d in dirs if nivel < 11 and not d.startswith(".") and d not in ("StreamingAssets", "Frameworks")
                         and (not d.endswith(".app") or "orion" in d.lower()))
    return None


def lugares():
    """Dónde suele estar: GOG en Aplicaciones y las bibliotecas de Steam."""
    yield "/Applications/Master of Orion.app"
    yield CASA + "/Applications/Master of Orion.app"
    steam = CASA + "/Library/Application Support/Steam"
    bibliotecas = [steam]
    try:
        with open(steam + "/steamapps/libraryfolders.vdf", encoding="utf-8") as f:
            bibliotecas += re.findall(r'"path"\s+"([^"]+)"', f.read())
    except OSError:
        pass
    for b in bibliotecas:
        yield from sorted(glob.glob(glob.escape(b) + "/steamapps/common/*[Oo]rion*"))


class Juego:
    def __init__(self, data):
        self.data = data
        self.unity = os.path.join(os.path.dirname(data), "unity default resources")
        partes = data.split("/")
        apps = ["/".join(partes[:i + 1]) for i, p in enumerate(partes) if p.endswith(".app")]
        self.ruta = apps[0] if apps else data
        self.config = os.path.join(os.path.dirname(apps[-1]), "config.cfg") if apps else None
        # La versión de GOG está en la app de afuera; la de adentro solo dice la de Unity
        self.version = None
        for app in apps:
            try:
                with open(app + "/Contents/Info.plist", "rb") as f:
                    v = str(plistlib.load(f).get("CFBundleShortVersionString", ""))
            except (OSError, ValueError):
                continue
            if re.match(r"\d", v):
                self.version = self.version or v.split()[0]
        self.dll = self.archivo("Managed/Assembly-CSharp.dll")
        self.ucp = None     # tienda del DLL del UCP que ya trae
        if os.path.exists(self.dll):
            with open(self.dll, "rb") as f:
                self.ucp = UCP_DLL.get(hashlib.file_digest(f, "sha256").hexdigest())
        if not os.path.exists(self.archivo(f"StreamingAssets/Localization/Frontend/{MOD} - Frontend.csv")):
            self.ucp = None
        self.tienda = self.ucp or self._tienda(partes)

    def archivo(self, rel):
        return os.path.join(self.data, rel)

    def _tienda(self, partes):
        if "steamapps" in partes:
            return "steam"
        for i in range(len(partes) - 1, max(1, len(partes) - 9), -1):   # goggame-*.info: en Resources de la app de GOG
            if glob.glob(glob.escape("/".join(partes[:i])) + "/goggame-*.info"):
                return "gog"
        return None

    def comprobar(self):
        faltan = [r for r in ("resources.assets", "resources.resource", "Managed/Assembly-CSharp.dll", "Managed/UnityEngine.dll",
                              "StreamingAssets/fonts_common.swf", "StreamingAssets/Localization/config.csv")
                  if not os.path.exists(self.archivo(r))]
        with open(self.archivo("mainData"), "rb") as f:
            unity = f.read(64)
        if faltan or b"5.2.1p4\0" not in unity or not os.path.exists(self.unity):
            registro("juego no compatible:", self.data, faltan, unity[20:32])
            raise Falla("game_unsupported", "This copy of Master of Orion is incomplete or is a version the setup does not know. "
                                            "Reinstall or update the game and try again.")
        if self.tienda is None:
            raise Falla("game_unsupported", "The setup could not tell whether this is the GOG or the Steam version of the game.")


class Paquete:
    """El instalador de GOG para Mac (.pkg), sin instalarlo. Trae la app dentro de «Scripts», un cpio comprimido, en payload/: se
    sacan de ahí los datos del juego a <raíz>/source y no se corre nada del paquete."""
    APP = "Master of Orion.app"
    # Solo lo que se lee: ni el ejecutable, ni los plugins, ni los manuales
    PARTES = ["./payload/Contents/Info.plist", "./payload/Contents/Resources/goggame-*.info",
              "./payload/Contents/Resources/game/MasterOfOrion.app/Contents/Info.plist",
              "./payload/Contents/Resources/game/MasterOfOrion.app/Contents/Resources"]
    MB, SEGUNDOS = 6800, 25
    data = ucp = None
    tienda = "gog"

    def __init__(self, ruta):
        self.ruta = ruta
        v = re.search(r"_(\d+)_(\d+)_(\d+)_", os.path.basename(ruta))
        self.version = v and ".".join(v.groups())

    @staticmethod
    def es(ruta):
        return ruta.lower().endswith(".pkg") and os.path.isfile(ruta)

    def valido(self):
        """La ficha de GOG viene al principio del paquete: se lee al instante."""
        p = subprocess.run(["/bin/sh", "-c", '/usr/bin/tar -xOf "$1" package.pkg/Scripts 2>/dev/null | '
                            '/usr/bin/tar -xOqf - "./payload/Contents/Resources/goggame-*.info" 2>/dev/null', "sh", self.ruta], capture_output=True)
        try:
            return json.loads(p.stdout)["name"] == "Master of Orion"
        except (ValueError, KeyError, TypeError):
            return False

    def firma(self):
        e = os.stat(self.ruta)
        return [e.st_size, e.st_mtime_ns]

    def desempacar(self, raiz, tmp, resto, mb):
        """Devuelve el Juego sacado del paquete. `resto` y `mb`: segundos y espacio de los pasos que vienen."""
        destino, sello = os.path.join(raiz, "source"), os.path.join(raiz, "source", ".package.json")
        try:
            with open(sello, encoding="utf-8") as f:
                listo = json.load(f) == self.firma()
        except (OSError, ValueError):
            listo = False
        if not listo:
            if falta := sin_espacio(raiz, self.MB + mb + 500):
                raise Falla(*falta)
            nuevo = os.path.join(tmp, "source")
            os.makedirs(nuevo)
            total, leido, aviso = os.path.getsize(self.ruta), 0, 0
            leer = subprocess.Popen(["/usr/bin/tar", "-xOf", self.ruta, "package.pkg/Scripts"], stdout=subprocess.PIPE)
            sacar = subprocess.Popen(["/usr/bin/tar", "-xf", "-", "--no-same-owner", "-C", nuevo, *self.PARTES], stdin=subprocess.PIPE)
            try:
                while trozo := leer.stdout.read(4 << 20):
                    sacar.stdin.write(trozo)
                    leido += len(trozo)
                    if leido - aviso > total / 100:
                        aviso = leido
                        emitir(step="unpack", done=leido, total=total, overall=round(min(1, leido / total) * self.SEGUNDOS / (self.SEGUNDOS + resto), 4))
                sacar.stdin.close()
                mal = sacar.wait() or leer.wait()
            except BrokenPipeError:   # sin espacio, o el paquete está cortado
                mal = True
            finally:
                for p in (leer, sacar):
                    if p.poll() is None:
                        p.kill()
                        p.wait()
            if mal:
                raise Falla("failed", "The game package could not be read. Download it again and try again.")
            os.rename(os.path.join(nuevo, "payload"), os.path.join(nuevo, self.APP))
            data = buscar_data(nuevo)
            if data is None:
                raise Falla("game_unsupported", "This package does not contain a version of Master of Orion that the setup knows.")
            Juego(data).comprobar()   # antes de guardarlo: uno que no sirve taparía al juego instalado
            with open(os.path.join(nuevo, ".package.json"), "w", encoding="utf-8") as f:
                json.dump(self.firma(), f)
            reemplazar([(nuevo, destino)], tmp)
        return Juego(buscar_data(destino))


def localizar(ruta, instalado, raiz):
    """El juego pedido o, sin pedido, el de install.json, el sacado de un paquete y después los lugares habituales."""
    if ruta and Paquete.es(ruta):
        paquete = Paquete(ruta)
        return paquete if paquete.valido() else None
    sacado = os.path.join(raiz, "source")
    candidatos = [ruta] if ruta else [instalado.get("game", {}).get("path"), sacado, *lugares()]
    for c in candidatos:
        data = c and os.path.exists(c) and buscar_data(c)
        real = data and os.path.realpath(data)
        if data and (real.startswith(os.path.realpath(sacado) + "/") or not real.startswith(os.path.realpath(raiz) + "/")):
            return Juego(data)
    return None


# ---------- el UCP ----------

def abrir_ucp(ruta, tmp):
    """Carpeta que contiene Common/ del paquete: la dada, una de adentro o la de un zip (o la de un zip dentro del zip)."""
    if os.path.isfile(ruta):
        if not zipfile.is_zipfile(ruta):
            return None
        destino = tempfile.mkdtemp(prefix="zip-", dir=tmp)
        with zipfile.ZipFile(ruta) as z:
            for i in z.infolist():
                p = z.extract(i, destino)
                if not i.is_dir():   # con su fecha: es parte de la huella
                    t = time.mktime((*i.date_time, 0, 0, -1))
                    os.utime(p, (t, t))
        ruta = destino
    zips = []
    for r, dirs, archivos in os.walk(ruta):
        if os.path.isdir(os.path.join(r, "Common/StreamingAssets")):
            return r
        zips += [os.path.join(r, a) for a in archivos if re.match(r"UnofficialCodePatch.*\.zip$", a, re.I)]
        if os.path.relpath(r, ruta).count("/") >= 3:
            dirs[:] = []
    return next((c for z in zips if (c := abrir_ucp(z, tmp))), None)


def guardar_ucp(ruta, tienda, raiz, tmp):
    paquete = abrir_ucp(ruta, tmp) if os.path.exists(ruta) else None
    if paquete is None or not os.path.isdir(os.path.join(paquete, "Common", MOD)):
        raise Falla("ucp_unsupported", "This is not the Unofficial Code Patch download. Choose the zip file or the unzipped folder.")
    if tienda_ucp(paquete, tienda) != tienda:
        raise Falla("ucp_unsupported", f"This version of the Unofficial Code Patch is not supported. Download version {UCP_VERSION}.")
    nuevo = os.path.join(tmp, "ucp")
    for sub in ("Common/StreamingAssets", "Common/" + MOD, CARPETA_DLL[tienda]):
        shutil.copytree(os.path.join(paquete, sub), os.path.join(nuevo, sub), ignore=shutil.ignore_patterns(".DS_Store"))
    reemplazar([(nuevo, os.path.join(raiz, "ucp"))], tmp)


def tienda_ucp(carpeta, tienda):
    try:
        with open(os.path.join(carpeta, CARPETA_DLL.get(tienda, "-"), "Assembly-CSharp.dll"), "rb") as f:
            return UCP_DLL.get(hashlib.file_digest(f, "sha256").hexdigest())
    except OSError:
        return None


def estado_ucp(juego, raiz, mods):
    """'game' (el juego ya lo trae y la carpeta del mod está), 'saved' (en <raíz>/ucp) o 'missing'."""
    if juego and juego.ucp and os.path.isdir(os.path.join(mods, MOD)):
        return "game"
    guardado = os.path.join(raiz, "ucp")
    if juego and juego.tienda and tienda_ucp(guardado, juego.tienda) and os.path.isdir(os.path.join(guardado, "Common", MOD)):
        return "saved"
    return "missing"


def leer_csv(ruta):
    """(filas, codificación): los del juego vienen en UTF-16 y los del UCP en UTF-8."""
    with open(ruta, "rb") as f:
        crudo = f.read()
    cod = "utf-16" if crudo[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig" if crudo[:3] == b"\xef\xbb\xbf" else "utf-8"
    return list(csv.reader(io.StringIO(crudo.decode(cod), newline=""))), cod


def recortar_csv(origen, destino, columnas):
    """Copia un CSV de Localization sin las columnas de más, con la fecha del original."""
    filas, cod = leer_csv(origen)
    with open(destino, "w", encoding=cod, newline="") as f:
        csv.writer(f).writerows(fila[:columnas] for fila in filas)
    shutil.copystat(origen, destino)


def columnas_del_juego(data):
    """ID, Column y un idioma por columna: los que declara config.csv, que es lo que lee el motor (Localization.LoadFile)."""
    return len(leer_csv(os.path.join(data, "StreamingAssets/Localization/config.csv"))[0][0]) + 1


# ---------- espejo ----------

def archivos_de(base):
    for r, _, archivos in os.walk(base):
        for a in archivos:
            if a != ".DS_Store":
                p = os.path.join(r, a)
                yield os.path.relpath(p, base), p


def hacer_espejo(juego, ucp, raiz, tmp):
    """game/: carpetas reales y un enlace por archivo; lo del UCP va copiado encima."""
    plan = {}   # ruta en minúsculas (el Mac no las distingue) → (ruta, origen, ¿copia?)
    for rel, p in archivos_de(juego.data):
        plan[rel.lower()] = (rel, p, False)
    if ucp:
        paquete = [("StreamingAssets/" + rel, p) for rel, p in archivos_de(os.path.join(ucp, "Common/StreamingAssets"))]
        paquete.append(("Managed/Assembly-CSharp.dll", os.path.join(ucp, CARPETA_DLL[juego.tienda], "Assembly-CSharp.dll")))
        for rel, p in paquete:
            plan[rel.lower()] = (plan.get(rel.lower(), (rel,))[0], p, True)
    columnas = columnas_del_juego(juego.data)
    nuevo = os.path.join(tmp, "game")
    for rel, origen, copia in plan.values():
        destino = os.path.join(nuevo, "Data", rel)
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        if fnmatch.fnmatch(rel, "StreamingAssets/Localization/*.csv") and MOD in rel and len(leer_csv(origen)[0][0]) > columnas:
            recortar_csv(origen, destino, columnas)
        elif copia:
            shutil.copy2(origen, destino)
        else:
            os.symlink(origen, destino)
    os.symlink(juego.unity, os.path.join(nuevo, "unity default resources"))
    if juego.config:   # aunque no exista: el juego lo crea al abrirse, y el motor tolera que falte
        os.symlink(juego.config, os.path.join(nuevo, "config.cfg"))
    reemplazar([(nuevo, os.path.join(raiz, "game"))], tmp)


def indice_espejo(raiz):
    """{ruta: [tamaño, fecha]} de lo que hay detrás del espejo, o None si no está o tiene un enlace roto."""
    base, indice = os.path.join(raiz, "game"), {}
    try:
        for rel, p in archivos_de(base):
            if rel != "config.cfg":   # el juego original lo reescribe
                e = os.stat(p)
                indice[rel] = [e.st_size, e.st_mtime_ns]
    except OSError:   # no está, enlace roto o sin permiso de lectura
        return None
    return indice if "Data/mainData" in indice else None


def huella(paso, indice):
    leidos = sorted((r, v) for r, v in indice.items() if any(coincide(r, p) for p in paso.entradas))
    return hashlib.sha256(json.dumps(leidos).encode()).hexdigest()


def coincide(ruta, patron):
    # En fnmatch el asterisco también cruza las barras
    return fnmatch.fnmatchcase(ruta, patron) and (patron != "Data/*" or ruta.count("/") == 1)


# ---------- mods ----------

def carpeta_mod(juego, raiz, mods):
    """La del jugador solo si su juego ya trae este UCP; si no, la nuestra: en ~/Master of Orion/Mods la activaría el juego original."""
    return os.path.join(mods if juego and juego.ucp and os.path.isdir(os.path.join(mods, MOD)) else os.path.join(raiz, "ucp-mod"), MOD)


def mods_al_dia(destino, config):
    return os.path.isdir(destino) and any(str(m.get("id", "")).lower() == MOD.lower() for m in leer_mods(config))


def leer_mods(config):
    try:
        with open(config, encoding="utf-8") as f:
            return json.load(f)["mods"] or []
    except (OSError, ValueError, KeyError, TypeError):
        return []


def instalar_mod(juego, ucp, destino, config):
    if not os.path.isdir(destino):
        mods = os.path.dirname(destino)
        os.makedirs(mods, exist_ok=True)
        columnas = columnas_del_juego(juego.data)
        with tempfile.TemporaryDirectory(prefix=".install-", dir=mods) as t:
            nuevo = os.path.join(t, MOD)
            shutil.copytree(os.path.join(ucp, "Common", MOD), nuevo, ignore=shutil.ignore_patterns(".DS_Store"))
            for p in glob.glob(glob.escape(nuevo) + "/*.csv"):
                recortar_csv(p, p, columnas)
            os.rename(nuevo, destino)
        registro("mod copiado a", destino)
    lista = leer_mods(config)
    if not mods_al_dia(destino, config):
        if os.path.exists(config) and not lista:
            shutil.copy2(config, config + ".bak")   # vacío o ilegible: se guarda por si acaso
        # Primero de la lista: los demás mods van sobre él
        lista.append({"id": MOD, "active": True, "priority": min([m.get("priority") or 0 for m in lista], default=1) - 1})
        os.makedirs(os.path.dirname(config), exist_ok=True)
        with open(config + ".tmp", "w", encoding="utf-8") as f:
            json.dump({"mods": lista}, f, indent=2, ensure_ascii=False)
        os.replace(config + ".tmp", config)
        registro("UCP activado en", config)


# ---------- ejecución ----------

def reemplazar(pares, tmp):
    """Pone cada carpeta nueva en su lugar. Un cancelar a mitad espera, y si algo falla vuelve la anterior."""
    global cambiando
    cambiando = True
    try:
        for nuevo, destino in pares:
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            viejo = tempfile.mkdtemp(prefix="old-", dir=tmp) + "/x"
            if os.path.lexists(destino):
                os.rename(destino, viejo)
            try:
                os.rename(nuevo, destino)
            except OSError:
                if os.path.lexists(viejo):
                    os.rename(viejo, destino)
                raise
    finally:
        cambiando = False
    if pendiente:
        raise Cancelado


def conservar(viejo, nuevo, rel):
    """Suma a la carpeta nueva lo que la anterior tenía y este paso no hace."""
    for r, p in archivos_de(viejo):
        destino = os.path.join(nuevo, r)
        clave = INDICES.get(rel + "/" + r, "")
        if not os.path.lexists(destino):
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            shutil.copy2(p, destino)
        elif clave != "":
            with open(p, encoding="utf-8") as f, open(destino, encoding="utf-8") as g:
                antes, ahora = json.load(f), json.load(g)
            a, b = (antes, ahora) if clave is None else (antes[clave], ahora[clave])
            if faltan := {k: v for k, v in a.items() if k not in b}:
                b.update(faltan)
                with open(destino, "w", encoding="utf-8") as f:
                    json.dump(ahora, f, indent=2 if clave is None else None, ensure_ascii=False)


SENALES = {signal.SIGTERM, signal.SIGINT}
cambiando = pendiente = False   # en medio de un reemplazo; llegó un cancelar entonces


class Avance:
    """Líneas de avance con «overall»: cada paso pesa los segundos que tarda."""

    def __init__(self, pesos):
        self.pesos, self.hecho, self.ultimo = pesos, dict.fromkeys(pesos, 0.0), {}

    def __call__(self, paso, hechos, total):
        self.hecho[paso] = hechos / max(total, 1)
        ahora = time.monotonic()
        if hechos < total and ahora - self.ultimo.get(paso, 0) < 0.2:
            return
        self.ultimo[paso] = ahora
        general = sum(self.pesos[p] * f for p, f in self.hecho.items()) / sum(self.pesos.values())
        emitir(step=paso, done=hechos, total=total, overall=round(general, 4))


class Procesos:
    """Programas externos, cada uno en su grupo para poder cortarlo con sus hijos (afconvert)."""

    def __init__(self):
        self.vivos, self.cerrojo, self.cerrado = set(), threading.Lock(), False

    def correr(self, orden, env, linea=lambda s: False):
        """Devuelve (código, última línea de error). `linea` recibe cada línea de stdout y dice si la consumió."""
        with self.cerrojo:
            if self.cerrado:
                return -1, ""
            p = subprocess.Popen(orden, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True, errors="replace", start_new_session=True)
            self.vivos.add(p)
        ultima = ""
        try:
            for s in p.stdout:
                if not linea(s):
                    registro(s.rstrip())
                    ultima = s.strip() or ultima
            return p.wait(), ultima
        finally:
            with self.cerrojo:
                self.vivos.discard(p)

    def cortar(self):
        with self.cerrojo:
            self.cerrado = True
            vivos = list(self.vivos)
        for p in vivos:
            try:
                os.killpg(p.pid, signal.SIGKILL)   # solo escriben en la carpeta temporal
            except ProcessLookupError:
                pass
            p.wait()


def entorno(**extra):
    env = {k: v for k, v in os.environ.items() if not k.startswith("MOO_")}   # sin las variables de prueba de los scripts
    return {**env, **extra}


def parchar(orden, raiz, tmp, procesos):
    if not orden:
        raise Falla("failed", "The setup needs the --patcher option to prepare the game's libraries.")
    nuevo = os.path.join(tmp, "patched")
    codigo, ultima = procesos.correr([*shlex.split(orden), os.path.join(raiz, "game/Data/Managed"), nuevo], entorno())
    if codigo or not all(os.path.exists(os.path.join(nuevo, d)) for d in ("Assembly-CSharp.dll", "UnityEngine.dll")):
        raise Falla("failed", f"The game's libraries could not be prepared: {ultima or 'the patcher wrote no files'}")
    reemplazar([(nuevo, os.path.join(raiz, "patched"))], tmp)


def dibujar_antaranos(orden, carpeta, procesos):
    """retrato.png y sala.png: los cuadros fijos de los antaranos, dibujados por la propia app (extraer_personajes.py)."""
    for clip, archivo, modo in (("09_victory_1_combats_idle", "retrato.png", "busto"),
                                ("01_first_contact_intro_idle", "sala.png", "sala")):
        codigo, _ = procesos.correr(shlex.split(orden), entorno(
            MOO_RENDER_PORTRAIT=f"{carpeta}|{clip}|900|{carpeta}/{archivo}|{modo}", MOO_MUTE="1"))
        if codigo:
            registro(f"{archivo}: no se pudo dibujar ({codigo}); la app usa el 3D")


def extraer(pasos, raiz, tmp, renderer, avance, procesos, terminado):
    """Corre los trabajos de todos los pasos con un tope de CPU y publica cada paso al completarse."""
    nucleos = os.cpu_count() or 4
    memoria = os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") / 2 ** 30
    cupos = max(2, min(nucleos - 1, int(memoria / 2)))   # hasta ~1,1 GB por trabajo: queda la mitad de la memoria libre
    hilos_audio = max(2, cupos // 3)
    eventos = queue.Queue()
    juego = os.path.join(raiz, "game/Data")
    listos = set(PASOS) - set(pasos)   # lo que no se rehace ya está en su lugar

    def hilos_de(n):
        return min(cupos, hilos_audio) if n in CON_AUDIO else 1
    cola = [(n, i, orden, hilos_de(n))
            for n in PASOS if n in pasos for i, (orden, _) in enumerate(PASOS[n].trabajos)]
    parcial = {n: [[0, t] for _, t in PASOS[n].trabajos] for n in pasos}
    quedan = {n: len(PASOS[n].trabajos) for n in pasos}

    def correr(n, i, orden, hilos):
        carpeta = os.path.join(tmp, n)
        salida = os.path.join(carpeta, "extracted")

        def linea(s):
            if not s.startswith("@avance "):
                return False
            eventos.put((n, i, [int(x) for x in s.split()[1:]], None))
            return True
        try:
            ruta = [o.format(streaming=juego + "/StreamingAssets", salida=salida) for o in orden]
            r = procesos.correr([sys.executable, "-I", "-B", os.path.join(TOOLS, ruta[0]), *ruta[1:]],
                                entorno(MOO_GAME_DATA=juego, MOO_DATA_DIR=carpeta, MOO_AVANCE="1", MOO_HILOS=str(hilos)), linea)
        except Exception as e:
            r = (1, str(e))
        eventos.put((n, i, None, r))

    libres = cupos
    while quedan:
        for t in list(cola):
            n, i, orden, hilos = t
            if hilos <= libres and listos.issuperset(PASOS[n].antes):
                os.makedirs(os.path.join(tmp, n, "extracted"), exist_ok=True)
                if i == 0:
                    for a in PASOS[n].antes:   # lo ya publicado que este paso lee
                        for s in PASOS[a].salidas:
                            os.symlink(os.path.join(raiz, "extracted", s), os.path.join(tmp, n, "extracted", s))
                cola.remove(t)
                libres -= hilos
                threading.Thread(target=correr, args=t, daemon=True).start()
        n, i, cuenta, fin = eventos.get()
        if cuenta:
            parcial[n][i] = cuenta
            hechos, total = (sum(x) for x in zip(*parcial[n]))
            avance(n, min(hechos, total - 1), total)   # el último avance va cuando ya está publicado
            continue
        codigo, ultima = fin
        if codigo:
            raise Falla("failed", f"The step “{n}” failed: {ultima or codigo}")
        libres += hilos_de(n)
        parcial[n][i][0] = parcial[n][i][1]
        quedan[n] -= 1
        if quedan[n]:
            hechos, total = (sum(x) for x in zip(*parcial[n]))
            avance(n, hechos, total)
            continue
        del quedan[n]
        nuevo = os.path.join(tmp, n, "extracted")
        if n == "characters" and renderer:
            dibujar_antaranos(renderer, os.path.join(nuevo, "personajes/antaran"), procesos)
        rutas = []
        for patron in PASOS[n].salidas:
            hallado = [p for p in glob.glob(os.path.join(glob.escape(nuevo), patron)) if os.path.relpath(p, nuevo) not in
                       ("colonizacion/naves",)]
            if not hallado:
                raise Falla("failed", f"The step “{n}” did not produce {patron}.")
            rutas += [os.path.relpath(p, nuevo) for p in hallado]
        for r in set(rutas).intersection(COMPARTIDAS):
            conservar(os.path.join(raiz, "extracted", r), os.path.join(nuevo, r), r)
        reemplazar([(os.path.join(nuevo, r), os.path.join(raiz, "extracted", r)) for r in rutas], tmp)
        listos.add(n)
        terminado(n, rutas)
        total = sum(t for _, t in parcial[n])
        avance(n, total, total)


# ---------- estado ----------

def leer_instalado(raiz):
    def leer(nombre):
        try:
            with open(os.path.join(raiz, nombre), encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return {}
    r = leer("install.json")
    if hechos := leer(".steps.json"):   # pasos terminados de una instalación cortada
        r["steps"] = {**r.get("steps", {}), **hechos}
    return r


def escribir_json(datos, ruta, tmp):
    nuevo = os.path.join(tmp, os.path.basename(ruta))
    with open(nuevo, "w", encoding="utf-8") as f:
        json.dump(datos, f, indent=1, ensure_ascii=False)
    os.replace(nuevo, ruta)


def pendientes(raiz, instalado, indice):
    """Pasos de parche y extracción que faltan o quedaron viejos."""
    def al_dia(nombre, paso):
        hecho = instalado.get("steps", {}).get(nombre)
        return (hecho and hecho["version"] == paso.version and (indice is None or hecho["inputs"] == huella(paso, indice))
                and all(os.path.exists(os.path.join(raiz, r)) for r in hecho["outputs"]))
    return [n for n, p in (("patched", PATCHED), *PASOS.items()) if not al_dia(n, p)]


def revisar(args, raiz, mods, config):
    instalado = leer_instalado(raiz)
    juego = localizar(args.game, instalado, raiz)
    indice = indice_espejo(raiz)
    ucp = estado_ucp(juego, raiz, mods)
    viejo = instalado.get("game", {}).get("data") != (juego and juego.data)
    pasos = (["mirror"] if indice is None or viejo else []) + pendientes(raiz, instalado, indice)
    if not mods_al_dia(carpeta_mod(juego, raiz, mods), config):
        pasos.append("mods")
    emitir(ok=bool(juego) and ucp != "missing" and not pasos, game=juego and juego.ruta, gameVersion=juego and juego.version,
           store=juego and juego.tienda, ucp=ucp, stale=pasos)


def instalar(args, raiz, mods, config, procesos):
    instalado = leer_instalado(raiz)
    juego = localizar(args.game, instalado, raiz)
    if juego is None:
        raise Falla("game_not_found", "Master of Orion was not found. Install the game or choose where it is.")
    if not isinstance(juego, Paquete):
        juego.comprobar()
    os.makedirs(raiz, exist_ok=True)
    with open(os.path.join(raiz, ".install.lock"), "w") as candado:
        try:
            fcntl.flock(candado, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Falla("failed", "Another setup is already running.") from None
        for resto in glob.glob(glob.escape(raiz) + "/.install-*"):   # de una instalación cortada
            shutil.rmtree(resto, ignore_errors=True)
        tmp = tempfile.mkdtemp(prefix=".install-", dir=raiz)
        try:
            if isinstance(juego, Paquete):
                if args.ucp:   # antes de sacar 7 GB, por si no sirve
                    guardar_ucp(args.ucp, juego.tienda, raiz, tmp)
                    args.ucp = None
                if estado_ucp(juego, raiz, mods) == "missing":
                    raise Falla("ucp_missing", f"The Unofficial Code Patch {UCP_VERSION} is needed. Download it and choose the zip file or its folder.")
                juego = juego.desempacar(raiz, tmp, *((0, 0) if args.only else (sum(p.segundos for p in PASOS.values()), sum(p.mb for p in PASOS.values()))))
                juego.comprobar()
            preparar(args, raiz, mods, config, procesos, instalado, juego, tmp)
        except OSError as e:
            raise Falla(*sin_espacio(raiz) or ("failed", f"The setup could not finish: {e}")) from e
        except Falla as e:
            if e.codigo == "failed" and (f := sin_espacio(raiz)):
                raise Falla(*f) from e
            raise
        finally:
            for s in SENALES:   # ya va de salida: otra señal no debe dejar la limpieza a medias
                signal.signal(s, signal.SIG_IGN)
            procesos.cortar()
            shutil.rmtree(tmp, ignore_errors=True)


def sin_espacio(raiz, necesita=100):
    libre = shutil.disk_usage(raiz).free / 1e6
    if libre < necesita:
        return "no_space", f"The setup needs {necesita / 1000:.1f} GB of free space and this disk has {libre / 1000:.1f} GB."
    return None


def preparar(args, raiz, mods, config, procesos, instalado, juego, tmp):
    solo = args.only
    # Un paso suelto daría por viejos los demás. «patched» sí se puede solo: build.sh compila el motor contra esas bibliotecas
    if solo not in (None, "patched") and not instalado:
        raise Falla("failed", "Run the complete setup once before you redo a single step.")
    if args.ucp:
        guardar_ucp(args.ucp, juego.tienda, raiz, tmp)
    estado = estado_ucp(juego, raiz, mods)
    if estado == "missing":
        raise Falla("ucp_missing", f"The Unofficial Code Patch {UCP_VERSION} is needed. Download it and choose the zip file or its folder.")
    ucp = os.path.join(raiz, "ucp") if estado == "saved" or tienda_ucp(os.path.join(raiz, "ucp"), juego.tienda) else None
    if solo in (None, "mirror") or args.ucp or indice_espejo(raiz) is None or instalado.get("game", {}).get("data") != juego.data:
        hacer_espejo(juego, ucp, raiz, tmp)
    # Lo sacado de un paquete ya no hace falta si el espejo apunta a un juego instalado; antes de medir el espacio
    if not juego.data.startswith(os.path.join(raiz, "source") + "/"):
        shutil.rmtree(os.path.join(raiz, "source"), ignore_errors=True)
    indice = indice_espejo(raiz)
    if indice is None:
        raise Falla("game_not_found", "Some files of the game are missing. Reinstall Master of Orion and try again.")
    viejos = pendientes(raiz, instalado, indice)
    if solo:
        # El paso pedido y, si no están, los que necesita
        viejos = [n for n in viejos if solo in PASOS and n in PASOS[solo].antes] + ([solo] if solo in PASOS or solo == "patched" else [])
    pasos = {n: PATCHED if n == "patched" else PASOS[n] for n in viejos}
    if falta := pasos and sin_espacio(raiz, sum(p.mb for p in pasos.values()) + 500):
        raise Falla(*falta)
    avance = Avance({"mirror": 1, **{n: p.segundos for n, p in pasos.items()}, "mods": 1})
    avance("mirror", 1, 1)

    hechos = dict(instalado.get("steps", {}))

    def terminado(nombre, salidas):
        paso = pasos[nombre]
        hechos[nombre] = {"version": paso.version, "inputs": huella(paso, indice), "outputs": salidas}
        escribir_json(hechos, os.path.join(raiz, ".steps.json"), tmp)

    if "patched" in pasos:
        parchar(args.patcher, raiz, tmp, procesos)
        terminado("patched", ["patched"])
        avance("patched", 1, 1)
    extraer([n for n in pasos if n != "patched"], raiz, tmp, args.renderer, avance, procesos,
            lambda n, rutas: terminado(n, ["extracted/" + r for r in rutas]))
    if solo in (None, "mods"):
        instalar_mod(juego, ucp, carpeta_mod(juego, raiz, mods), config)
    avance("mods", 1, 1)
    # Lo último: sin esto, --check pide repetir los pasos
    escribir_json({"game": {"path": juego.ruta, "data": juego.data, "version": juego.version, "store": juego.tienda},
                   "ucp": UCP_VERSION, "steps": hechos}, os.path.join(raiz, "install.json"), tmp)
    if os.path.exists(parcial := os.path.join(raiz, ".steps.json")):
        os.remove(parcial)


def main():
    ap = argparse.ArgumentParser(allow_abbrev=False)
    ap.add_argument("--game")
    ap.add_argument("--ucp")
    ap.add_argument("--data", required=True)
    ap.add_argument("--patcher")
    ap.add_argument("--renderer")
    ap.add_argument("--mods", default=os.environ.get("MOO_MODS_DIR") or CASA + "/Master of Orion/Mods")
    ap.add_argument("--mods-config", default=os.environ.get("MOO_MODS_CONFIG_FILE")
                    or CASA + "/Library/Application Support/Hatysa/mods.json")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--only", choices=TODOS)
    args = ap.parse_args()
    raiz, mods, config = (os.path.abspath(p) for p in (args.data, args.mods, args.mods_config))
    if args.check:
        revisar(args, raiz, mods, config)
        return 0

    # Una app abierta desde Finder parte con 256 archivos abiertos como máximo y UnityPy abre todos los del juego a la vez
    duro = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
    resource.setrlimit(resource.RLIMIT_NOFILE, (10240 if duro == resource.RLIM_INFINITY else min(10240, duro), duro))

    def cancelar(*_):
        global pendiente
        pendiente = True
        if not cambiando:
            raise Cancelado
    for s in SENALES:
        signal.signal(s, cancelar)
    try:
        instalar(args, raiz, mods, config, Procesos())
    except Cancelado:
        emitir(error="failed", message="The setup was cancelled.")
        return 1
    except Falla as e:
        emitir(error=e.codigo, message=str(e))
        return 1
    except Exception as e:
        import traceback
        traceback.print_exc()
        emitir(error="failed", message=f"The setup could not finish: {e}")
        return 1
    emitir(finished=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
