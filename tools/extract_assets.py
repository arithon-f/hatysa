#!/usr/bin/env python3
"""
Extracts visual textures (planet biomes, stars, black holes, nebulae/backdrops)
from Master of Orion (2016) Unity assets into ~/Builds/MOO2016/extracted/assets/.
Read-only against the game (input and output folders: tools/rutas.py).
"""
import json
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rutas  # noqa: E402
from PIL import Image  # noqa: E402
import UnityPy  # noqa: E402

DATA_DIR = rutas.DATA_DIR
OUT_ROOT = os.path.join(rutas.EXTRACTED, "assets")

def safe_name(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("_")

def main():
    for sub in ("planets", "stars", "nebula", "ui"):
        os.makedirs(os.path.join(OUT_ROOT, sub), exist_ok=True)

    # Scan resources.assets + sharedassets0..5 (galaxy view & planet view textures)
    candidates = ["resources.assets", "sharedassets0.assets", "sharedassets1.assets", "sharedassets2.assets", "sharedassets3.assets"]
    asset_files = [os.path.join(DATA_DIR, f) for f in candidates if os.path.exists(os.path.join(DATA_DIR, f))]

    extracted = {"planets": {}, "stars": {}, "nebula": {}, "ui": {}}

    for af in asset_files:
        env = UnityPy.load(af)
        for obj in env.objects:
            if obj.type.name != "Texture2D":
                continue
            try:
                tex = obj.read()
                name = tex.m_Name or ""
                nl = name.lower()
            except Exception:
                continue

            category = None
            # 1. Planet diffuse / galaxy planet icons (skip normal _N, specular _S, emissive _E, mask _M)
            if (nl.startswith("galaxy_planet_") and not nl.endswith("_e") and "emmramp" not in nl):
                category = "planets"
            elif (nl.startswith("planet_") and (nl.endswith("_d") or nl.endswith("_d1") or nl.endswith("_d2"))):
                category = "planets"
            elif nl.startswith("farstar_") or nl.startswith("blackhole_new") or nl in ("galaxynew_centralflare",):
                category = "stars"
            elif nl.startswith("nebula_") or nl in ("galaxyonly", "fargalaxy_backbloom", "galaxy_ref") or nl.startswith("skybox_"):
                category = "nebula"
            elif "asteroid" in nl and nl.endswith("_d"):
                category = "planets"

            if not category:
                continue

            fname = safe_name(name) + ".png"
            if fname in extracted[category]:
                continue

            dest = os.path.join(OUT_ROOT, category, fname)
            try:
                img = tex.image
                if img is None:
                    continue
                # Downscale huge 2048+ equirectangular planet diffuse maps to 256px for crisp UI thumbnails,
                # keep stars & galaxy_planet sprites at native size (or max 512)
                if category == "planets" and nl.startswith("planet_") and max(img.size) > 384:
                    img.thumbnail((384, 384))
                elif category == "nebula" and max(img.size) > 1024:
                    img.thumbnail((1024, 1024))
                img.save(dest, "PNG")
                extracted[category][fname] = {
                    "name": name,
                    "path": f"{category}/{fname}",   # desde assets/: el instalador arma en una carpeta temporal
                    "width": img.size[0],
                    "height": img.size[1],
                }
            except Exception as e:
                print(f"  [skip] {name}: {e}")

    # Build clean biome key -> PNG path lookup (preferring Galaxy_planet_* then Planet_*_D)
    planet_files = {k.lower(): v["path"] for k, v in extracted["planets"].items()}
    def find_planet(*keywords):
        for kw in keywords:
            for k, p in sorted(planet_files.items()):
                if k.startswith("galaxy_planet_") and kw in k:
                    return p
        for kw in keywords:
            for k, p in sorted(planet_files.items()):
                if kw in k:
                    return p
        return planet_files.get("planet_unknown_d.png")

    biome_map = {
        "biome_terran": find_planet("terran", "earth"),
        "biome_earth": find_planet("earth", "terran"),
        "biome_gaia": find_planet("gaia"),
        "biome_ocean": find_planet("ocean"),
        "biome_grassland": find_planet("grassland"),
        "biome_tropical": find_planet("tropical"),
        "biome_swamp": find_planet("swamp"),
        "biome_cavernous": find_planet("cavernous"),
        "biome_tundra": find_planet("tundra"),
        "biome_arid": find_planet("arid"),
        "biome_desert": find_planet("desert"),
        "biome_barren": find_planet("barren", "unknown"),
        "biome_toxic": find_planet("toxic"),
        "biome_radiated": find_planet("radiated"),
        "biome_volcanic": find_planet("volcanic", "inferno"),
        "biome_inferno": find_planet("inferno", "volcanic"),
        "biome_gas_giant": find_planet("gas-a", "gasgiant", "gas_giant"),
        "biome_asteroid": find_planet("asteroid", "barren"),
        "biome_orion": find_planet("orion", "gaia"),
        "biome_nazin": find_planet("nazin", "volcanic"),
        "default": find_planet("unknown", "barren", "terran"),
    }

    # Pre-bake 256x256 lit 3D spherical planet globes with atmospheric rim glow
    globes_dir = os.path.join(OUT_ROOT, "planet_globes")
    os.makedirs(globes_dir, exist_ok=True)
    atmo_colors = {
        "biome_terran": (90, 175, 255),
        "biome_earth": (90, 175, 255),
        "biome_gaia": (110, 235, 195),
        "biome_orion": (255, 215, 110),
        "biome_ocean": (70, 185, 255),
        "biome_grassland": (125, 210, 145),
        "biome_tropical": (85, 215, 180),
        "biome_swamp": (135, 185, 115),
        "biome_tundra": (165, 215, 255),
        "biome_arid": (235, 175, 115),
        "biome_desert": (245, 195, 125),
        "biome_barren": (150, 155, 165),
        "biome_toxic": (165, 235, 85),
        "biome_radiated": (185, 140, 255),
        "biome_volcanic": (255, 115, 55),
        "biome_inferno": (255, 95, 45),
        "biome_nazin": (255, 110, 65),
        "biome_gas_giant": (225, 180, 125),
        "biome_cavernous": (165, 140, 190),
    }

    globe_map = {}
    for bkey, src_path in biome_map.items():
        if not src_path or not os.path.exists(os.path.join(OUT_ROOT, src_path)):
            continue
        dst_globe = os.path.join(globes_dir, f"{bkey}.png")
        render_planet_globe(os.path.join(OUT_ROOT, src_path), dst_globe, atmo_colors.get(bkey, (130, 175, 220)), size=192)
        globe_map[bkey] = f"planet_globes/{bkey}.png"

    manifest = {
        "counts": {**{k: len(v) for k, v in extracted.items()}, "planet_globes": len(globe_map)},
        "biomeMap": biome_map,
        "globeMap": globe_map,
        "planets": extracted["planets"],
        "stars": extracted["stars"],
        "nebula": extracted["nebula"],
    }
    manifest_path = os.path.join(OUT_ROOT, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)

    print("Extracted assets summary:", manifest["counts"])
    print("Mapped biomes:", sum(1 for v in biome_map.values() if v), "/", len(biome_map))
    print("Rendered 3D globes:", len(globe_map))
    print("Manifest written to:", manifest_path)


def render_planet_globe(src_path: str, dst_path: str, atmo_rgb: tuple[int, int, int], size: int = 192):
    """Projects an equirectangular planet texture onto a lit 3D sphere with soft rim atmosphere."""
    src = Image.open(src_path).convert("RGB")
    sw, sh = src.size
    spix = src.load()
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    opix = out.load()

    # Light direction from upper-left-front
    lx, ly, lz = -0.58, -0.42, 0.70
    ar, ag, ab = atmo_rgb
    half = size * 0.5
    radius = size * 0.44

    for py in range(size):
        ny = (py + 0.5 - half) / radius
        ny2 = ny * ny
        for px in range(size):
            nx = (px + 0.5 - half) / radius
            r2 = nx * nx + ny2
            if r2 > 1.28:
                continue
            r = math.sqrt(r2)
            if r <= 1.0:
                nz = math.sqrt(max(0.0, 1.0 - r2))
                # Spherical UV mapping
                u = (0.5 + math.atan2(nx, nz) / (2.0 * math.pi) + 0.12) % 1.0
                v = max(0.0, min(0.999, 0.5 + math.asin(max(-1.0, min(1.0, ny))) / math.pi))
                tx = int(u * sw) % sw
                ty = int(v * sh) % sh
                sr, sg, sb = spix[tx, ty]

                # Soft Lambertian day/night shading + subtle ambient
                ndotl = nx * lx + ny * ly + nz * lz
                diffuse = max(0.0, ndotl)
                shade = 0.14 + 0.94 * (diffuse ** 0.82)

                # Fresnel atmospheric rim glow on sunlit hemisphere
                rim = ((1.0 - nz) ** 2.6) * (0.28 + 0.72 * max(0.0, ndotl + 0.35))
                rr = min(255, int(sr * shade + ar * rim * 0.75))
                gg = min(255, int(sg * shade + ag * rim * 0.75))
                bb = min(255, int(sb * shade + ab * rim * 0.75))

                # Smooth edge antialiasing
                aa = 1.0 if r < 0.97 else max(0.0, (1.0 - r) / 0.03)
                opix[px, py] = (rr, gg, bb, int(aa * 255))
            else:
                # Subtle outer atmospheric halo
                halo = max(0.0, 1.0 - (r - 1.0) / 0.14)
                if halo > 0.0:
                    glow = (halo ** 2.4) * 0.48
                    opix[px, py] = (ar, ag, ab, int(glow * 255))

    out.save(dst_path, "PNG")

if __name__ == "__main__":
    main()
