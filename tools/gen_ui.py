"""Generate UI textures: the navball sphere map and marker sprites."""
import math
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "game" / "assets" / "textures"
OUT.mkdir(parents=True, exist_ok=True)
MAGICK = "magick"


def im(args, label=""):
    p = subprocess.run([MAGICK, *[str(a) for a in args]], capture_output=True)
    if p.returncode != 0:
        raise RuntimeError(f"magick {label}: {p.stderr.decode()[:400]}")


def navball():
    """Equirectangular navball map, 2048x1024.

    u maps to heading 0..360, v maps to pitch +90 (top) .. -90 (bottom).
    Sky-blue above the horizon, earth-brown below, with pitch ladders every
    10 degrees and cardinal headings.
    """
    dst = OUT / "navball.png"
    W, H = 2048, 1024
    args = ["-size", f"{W}x{H}", "gradient:#4d8fd6-#1b3a63",
            "(", "-size", f"{W}x{H//2}", "gradient:#8a6a42-#2e2013", ")",
            "-gravity", "south", "-composite",
            # -draw uses absolute coordinates but -annotate honours gravity, so
            # reset it here or every label lands mirrored about the horizon.
            "-gravity", "NorthWest"]

    # Pitch ladder lines every 10 degrees.
    args += ["-stroke", "#ffffff", "-fill", "none"]
    for pitch in range(-80, 90, 10):
        y = int((90 - pitch) / 180.0 * H)
        if pitch == 0:
            continue
        width = 3 if pitch % 30 == 0 else 2
        # Dashed: draw a series of short segments so the ball reads as a sphere.
        seg = 46 if pitch % 30 == 0 else 30
        args += ["-strokewidth", str(width)]
        for x in range(0, W, 128):
            args += ["-draw", f"line {x},{y} {x + seg},{y}"]

    # Horizon.
    args += ["-strokewidth", "6", "-stroke", "#ffffff",
             "-draw", f"line 0,{H // 2} {W},{H // 2}"]

    # Heading meridians every 30 degrees.
    args += ["-strokewidth", "2", "-stroke", "#e8eef7cc"]
    for hdg in range(0, 360, 30):
        x = int(hdg / 360.0 * W)
        args += ["-draw", f"line {x},{int(H*0.10)} {x},{int(H*0.90)}"]

    # Cardinal letters and pitch numbers.
    args += ["-stroke", "none", "-fill", "#ffffff", "-font", "Arial-Bold"]
    for hdg, letter in ((0, "N"), (90, "E"), (180, "S"), (270, "W")):
        x = int(hdg / 360.0 * W)
        args += ["-pointsize", "78", "-annotate",
                 f"+{x - 26}+{H // 2 - 96}", letter]
    args += ["-pointsize", "40", "-fill", "#ffffffcc"]
    for pitch in (-60, -30, 30, 60):
        y = int((90 - pitch) / 180.0 * H)
        for x in (int(W * 0.25), int(W * 0.75)):
            args += ["-annotate", f"+{x}+{y - 16}", f"{pitch:+d}"]

    args += [dst]
    im(args, "navball")
    print("[ok] navball.png")


def marker(name, draw_cmds, size=128, color="#7ef2c8"):
    dst = OUT / f"{name}.png"
    if dst.exists():
        return
    args = ["-size", f"{size}x{size}", "xc:none",
            "-stroke", color, "-strokewidth", "6", "-fill", "none"] + draw_cmds + [dst]
    im(args, name)
    print(f"[ok] {name}")


def markers():
    c = 64
    # Prograde: circle with radial ticks and a centre dot.
    marker("m_prograde", [
        "-draw", f"circle {c},{c} {c},{c-26}",
        "-draw", f"line {c-26},{c} {c-46},{c}",
        "-draw", f"line {c+26},{c} {c+46},{c}",
        "-draw", f"line {c},{c-26} {c},{c-46}",
        "-fill", "#7ef2c8", "-draw", f"circle {c},{c} {c},{c-6}",
    ])
    # Retrograde: same, with a cross through it.
    marker("m_retrograde", [
        "-draw", f"circle {c},{c} {c},{c-26}",
        "-draw", f"line {c-26},{c} {c-46},{c}",
        "-draw", f"line {c+26},{c} {c+46},{c}",
        "-draw", f"line {c},{c-26} {c},{c-46}",
        "-draw", f"line {c-18},{c-18} {c+18},{c+18}",
        "-draw", f"line {c-18},{c+18} {c+18},{c-18}",
    ])
    # Manoeuvre / target heading.
    marker("m_target", [
        "-draw", f"circle {c},{c} {c},{c-30}",
        "-draw", f"line {c},{c-30} {c},{c-50}",
        "-draw", f"line {c},{c+30} {c},{c+50}",
        "-draw", f"line {c-30},{c} {c-50},{c}",
        "-draw", f"line {c+30},{c} {c+50},{c}",
    ], color="#ffd166")
    # Radial-out marker.
    marker("m_radial", [
        "-draw", f"circle {c},{c} {c},{c-14}",
        "-draw", f"line {c},{c-30} {c},{c-52}",
        "-draw", f"line {c},{c+30} {c},{c+52}",
        "-draw", f"line {c-30},{c} {c-52},{c}",
        "-draw", f"line {c+30},{c} {c+52},{c}",
    ], color="#8fb8ff")


def main():
    navball()
    markers()
    print(f"\nUI textures in {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
