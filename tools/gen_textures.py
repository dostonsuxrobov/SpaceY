"""Generate every texture SpaceY needs.

Two sources:
  * OpenAI gpt-image  -> the equirectangular planet surface map (the one asset
    where hand-authored-looking detail really pays off).
  * ImageMagick       -> everything procedural: starfield, tileable metal,
    concrete, particle sprites, UI marks. Deterministic and offline.
"""
import base64
import json
import pathlib
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "game" / "assets" / "textures"
OUT.mkdir(parents=True, exist_ok=True)
MAGICK = "magick"


def im(*args, out_label=""):
    """Run an ImageMagick command, raising with useful context on failure."""
    p = subprocess.run([MAGICK, *[str(a) for a in args]], capture_output=True)
    if p.returncode != 0:
        raise RuntimeError(f"magick failed ({out_label}): {p.stderr.decode()[:400]}")


# --------------------------------------------------------------------------
# OpenAI: planet surface
# --------------------------------------------------------------------------
def openai_planet():
    dst = OUT / "planet_surface.png"
    if dst.exists() and dst.stat().st_size > 10000:
        print("[skip] planet_surface.png")
        return
    key = (ROOT / "key" / "openai_api.txt").read_text().strip()
    prompt = (
        "A seamless equirectangular world map texture of an Earth-like planet, "
        "viewed from orbit. Blue-green oceans, several large green and tan "
        "continents with mountain ranges, deserts, and white polar ice caps at "
        "the top and bottom edges. Satellite photography style, top-down, no "
        "clouds, no text, no labels, no grid lines, no borders. Evenly lit, "
        "flat lighting, high detail."
    )
    body = json.dumps({
        "model": "gpt-image-1",
        "prompt": prompt,
        "size": "1536x1024",
        "n": 1,
    }).encode()
    req = urllib.request.Request(
        "https://api.openai.com/v1/images/generations", data=body,
        headers={"Authorization": f"Bearer {key}",
                 "Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=420) as r:
            data = json.load(r)
        raw = base64.b64decode(data["data"][0]["b64_json"])
    except urllib.error.HTTPError as e:
        print(f"[FAIL] planet: HTTP {e.code} {e.read()[:300]!r} -> procedural fallback")
        return procedural_planet()
    except Exception as e:
        print(f"[FAIL] planet: {e} -> procedural fallback")
        return procedural_planet()

    tmp = OUT / "_planet_raw.png"
    tmp.write_bytes(raw)
    # Force a true 2:1 equirectangular ratio for correct spherical mapping.
    im(tmp, "-resize", "2048x1024!", "-modulate", "100,115,100", dst,
       out_label="planet resize")
    tmp.unlink(missing_ok=True)
    print(f"[ok] planet_surface.png ({dst.stat().st_size // 1024} KB, from OpenAI)")


def procedural_planet():
    """Plasma-noise continents if the image API is unavailable."""
    dst = OUT / "planet_surface.png"
    im("-size", "512x256", "plasma:fractal", "-blur", "0x2",
       "-colorspace", "gray", "-auto-level",
       "(", "-size", "1x256", "gradient:#12325a-#0a1c33", ")", "-delete", "1",
       "-resize", "2048x1024!", OUT / "_h.png", out_label="planet noise")
    im(OUT / "_h.png", "-auto-level",
       "-fill", "#123f6b", "-opaque", "black",
       "+level-colors", "#0b2a4a,#7ea564",
       "-modulate", "100,120,100", dst, out_label="planet color")
    (OUT / "_h.png").unlink(missing_ok=True)
    print("[ok] planet_surface.png (procedural)")


# --------------------------------------------------------------------------
# ImageMagick: everything else
# --------------------------------------------------------------------------
def starfield():
    dst = OUT / "stars.png"
    if dst.exists():
        print("[skip] stars.png")
        return
    # Sparse bright points on black, plus a faint milky-way band.
    im("-size", "4096x2048", "xc:black",
       "(", "-size", "4096x2048", "xc:black", "+noise", "Random",
       "-colorspace", "gray", "-threshold", "99.55%", ")",
       "-compose", "screen", "-composite",
       "(", "-size", "4096x2048", "xc:black", "+noise", "Random",
       "-colorspace", "gray", "-threshold", "99.9%", "-blur", "0x1.4",
       "-evaluate", "multiply", "3.0", ")",
       "-compose", "screen", "-composite",
       "(", "-size", "512x256", "plasma:fractal", "-colorspace", "gray",
       "-auto-level", "-evaluate", "pow", "3.2",
       "-resize", "4096x2048!", "-evaluate", "multiply", "0.16",
       "+level-colors", "black,#6b7fb8", ")",
       "-compose", "screen", "-composite",
       dst, out_label="stars")
    print("[ok] stars.png")


def metal_panel():
    dst = OUT / "metal_panel.png"
    if dst.exists():
        print("[skip] metal_panel.png")
        return
    # Tileable brushed metal: horizontal streak noise + faint panel lines.
    im("-size", "1024x1024", "xc:#b9bec6",
       "(", "-size", "1024x1024", "xc:gray50", "+noise", "Gaussian",
       "-colorspace", "gray", "-motion-blur", "0x18+0", "-auto-level",
       "-evaluate", "multiply", "0.30", "-evaluate", "add", "35%", ")",
       "-compose", "overlay", "-composite",
       "-stroke", "#8d939c", "-strokewidth", "3", "-fill", "none",
       "-draw", "line 0,256 1024,256", "-draw", "line 0,512 1024,512",
       "-draw", "line 0,768 1024,768",
       "-draw", "line 341,0 341,1024", "-draw", "line 682,0 682,1024",
       "-virtual-pixel", "tile", "-blur", "0x0.6",
       dst, out_label="metal")
    print("[ok] metal_panel.png")


def concrete():
    dst = OUT / "pad_concrete.png"
    if dst.exists():
        print("[skip] pad_concrete.png")
        return
    im("-size", "1024x1024", "xc:#6f6f6c",
       "(", "-size", "1024x1024", "xc:gray50", "+noise", "Gaussian",
       "-colorspace", "gray", "-blur", "0x1.2", "-auto-level",
       "-evaluate", "multiply", "0.45", "-evaluate", "add", "28%", ")",
       "-compose", "overlay", "-composite",
       "(", "-size", "256x256", "plasma:fractal", "-colorspace", "gray",
       "-resize", "1024x1024!", "-evaluate", "multiply", "0.25",
       "-evaluate", "add", "38%", ")",
       "-compose", "overlay", "-composite",
       "-virtual-pixel", "tile", "-blur", "0x0.4",
       dst, out_label="concrete")
    print("[ok] pad_concrete.png")


def particles():
    """Soft radial sprites for exhaust flame and smoke."""
    if not (OUT / "smoke.png").exists():
        im("-size", "256x256", "radial-gradient:white-black",
           "-alpha", "copy", "-fill", "white", "-colorize", "100",
           "-channel", "A", "-evaluate", "pow", "1.9", "+channel",
           OUT / "smoke.png", out_label="smoke")
        print("[ok] smoke.png")
    if not (OUT / "flame.png").exists():
        im("-size", "256x256", "radial-gradient:white-black",
           "-alpha", "copy",
           "(", "+clone", "-alpha", "off",
           "+level-colors", "#ff5a10,#fffceb", ")",
           "-compose", "copy_opacity", "-composite",
           "-channel", "A", "-evaluate", "pow", "2.4", "+channel",
           OUT / "flame.png", out_label="flame")
        print("[ok] flame.png")


def logo():
    dst = OUT / "logo.png"
    if dst.exists():
        print("[skip] logo.png")
        return
    im("-size", "1024x256", "xc:none", "-gravity", "center",
       "-font", "Arial-Bold", "-pointsize", "150",
       "-fill", "#e8eef7", "-annotate", "+0+0", "SPACE Y",
       "-bordercolor", "none", "-border", "10",
       dst, out_label="logo")
    print("[ok] logo.png")


def main():
    starfield()
    metal_panel()
    concrete()
    particles()
    try:
        logo()
    except RuntimeError as e:
        print(f"[warn] logo skipped: {e}")
    openai_planet()
    print(f"\nTextures in {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
