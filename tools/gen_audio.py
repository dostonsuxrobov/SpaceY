"""Generate SFX + music for SpaceY via the ElevenLabs sound-generation API.

Outputs OGG Vorbis into game/assets/audio (Godot imports .ogg natively and can
loop it seamlessly, which .mp3 handles less gracefully).
"""
import json
import os
import pathlib
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
KEY = (ROOT / "key" / "elevenlabs_api.txt").read_text().strip()
OUT = ROOT / "game" / "assets" / "audio"
OUT.mkdir(parents=True, exist_ok=True)

ENDPOINT = "https://api.elevenlabs.io/v1/sound-generation"

# name -> (prompt, duration_seconds, loop)
CLIPS = {
    "engine_stage1": (
        "Continuous deep powerful rocket engine roar, heavy low frequency rumble "
        "and crackling exhaust, seamless steady loop, no music, no voice",
        22.0, True),
    "engine_stage2": (
        "Smooth high altitude vacuum rocket engine hiss, steady mid frequency roar, "
        "thinner and cleaner than a sea level engine, seamless loop, no music",
        18.0, True),
    "ignition": (
        "Rocket engine ignition sequence, sharp igniter pop followed by a rapid "
        "swelling roar building to full thrust, one shot",
        4.0, False),
    "staging": (
        "Explosive bolt separation clunk, metallic bang and pneumatic hiss of a "
        "rocket stage separating, one shot",
        3.0, False),
    "orbit_chime": (
        "Clean uplifting synthesized success chime, bright bell arpeggio, "
        "spacecraft console confirmation tone, one shot",
        3.0, False),
    "click": (
        "Short soft mechanical switch click, spacecraft cockpit toggle, one shot",
        1.0, False),
    "warning": (
        "Repeating spacecraft master alarm beep, urgent electronic warning tone",
        3.0, True),
    "music_menu": (
        "Slow ambient orchestral space music, wide warm synth pads, gentle piano, "
        "hopeful and cinematic, calm and spacious, seamless loop",
        30.0, True),
    "music_flight": (
        "Driving cinematic ambient music for a rocket launch, pulsing low synth "
        "arpeggio, soft strings, building tension, seamless loop, no drums hits",
        30.0, True),
}


def have_ffmpeg() -> bool:
    try:
        subprocess.run(["ffmpeg", "-version"], capture_output=True, check=True)
        return True
    except Exception:
        return False


def generate(name: str, prompt: str, duration: float, loop: bool) -> bool:
    ogg = OUT / f"{name}.ogg"
    if ogg.exists() and ogg.stat().st_size > 2000:
        print(f"[skip] {name} already exists")
        return True

    body = json.dumps({
        "text": prompt,
        "duration_seconds": duration,
        "prompt_influence": 0.45,
    }).encode()
    req = urllib.request.Request(
        ENDPOINT, data=body,
        headers={"xi-api-key": KEY, "Content-Type": "application/json"},
        method="POST")
    try:
        with urllib.request.urlopen(req, timeout=300) as r:
            audio = r.read()
    except urllib.error.HTTPError as e:
        print(f"[FAIL] {name}: HTTP {e.code} {e.read()[:200]!r}")
        return False
    except Exception as e:
        print(f"[FAIL] {name}: {e}")
        return False

    mp3 = OUT / f"{name}.mp3"
    mp3.write_bytes(audio)

    if have_ffmpeg():
        # Normalise to a consistent perceived loudness so nothing blows out the
        # mix, then transcode to Vorbis.
        cmd = ["ffmpeg", "-y", "-loglevel", "error", "-i", str(mp3),
               "-af", "loudnorm=I=-18:TP=-2:LRA=11", "-c:a", "libvorbis",
               "-q:a", "5", str(ogg)]
        p = subprocess.run(cmd, capture_output=True)
        if p.returncode == 0 and ogg.exists():
            mp3.unlink(missing_ok=True)
            print(f"[ok] {name}.ogg ({ogg.stat().st_size // 1024} KB)")
            return True
        print(f"[warn] ffmpeg failed for {name}: {p.stderr[:200]!r}; keeping mp3")
    print(f"[ok] {name}.mp3 ({mp3.stat().st_size // 1024} KB)")
    return True


def main() -> int:
    ok = 0
    for name, (prompt, dur, loop) in CLIPS.items():
        if generate(name, prompt, dur, loop):
            ok += 1
    print(f"\n{ok}/{len(CLIPS)} clips ready in {OUT}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
