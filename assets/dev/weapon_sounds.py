# Builds the placeholder weapon sounds: filtered noise with a sharp attack, so
# nothing here comes from a recording. Needs the flac tool. Run with
#   python3 assets/dev/weapon_sounds.py

import math
import random
import struct
import subprocess
import wave
from pathlib import Path

RATE = 48000
FOLDER = Path(__file__).parent


def shot(seconds, decay, low_pass, body_hz, seed):
    random.seed(seed)
    samples = []
    smoothed = 0.0
    for i in range(int(seconds * RATE)):
        t = i / RATE
        smoothed += low_pass * (random.uniform(-1, 1) - smoothed)
        body = math.sin(2 * math.pi * body_hz * t) * math.exp(-t * decay * 2)
        fade = min(1.0, (seconds - t) * 100)
        samples.append((smoothed * 2.2 + body * 0.7) * math.exp(-t * decay) * fade)
    peak = max(abs(s) for s in samples)
    return [s / peak * 0.9 for s in samples]


def save(name, samples):
    wav_path = FOLDER / f"{name}.wav"
    with wave.open(str(wav_path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(b"".join(struct.pack("<h", int(s * 32767)) for s in samples))
    subprocess.run(["flac", "--force", "--best", "--silent", "--delete-input-file", str(wav_path)], check=True)


save("shot_rifle", shot(0.35, 16, 0.5, 110, 1))
save("shot_pistol", shot(0.25, 22, 0.7, 170, 2))
save("swing_knife", shot(0.18, 18, 0.12, 0, 3))
