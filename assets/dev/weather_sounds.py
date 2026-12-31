# Builds the placeholder sounds of weather: noise shaped by what it is made of,
# so nothing here comes from a recording. Rain and wind are loops without a seam:
# made of waves that go round a whole number of times. Needs numpy and the flac
# tool. Run with
#   python3 assets/dev/weather_sounds.py

import subprocess
import wave
from pathlib import Path

import numpy as np

RATE = 48000
FOLDER = Path(__file__).parent


def noise(random, seconds, shape):
    """Noise as loud at each frequency, Hz, as `shape` says."""
    count = int(seconds * RATE)
    frequencies = np.fft.rfftfreq(count, 1 / RATE)
    waves = random.normal(size=len(frequencies)) + 1j * random.normal(size=len(frequencies))
    waves[0] = 0
    made = np.fft.irfft(waves * shape(np.maximum(frequencies, 1)), count)
    return made / np.sqrt(np.mean(made**2))


def band(low, high, slope=2):
    """From `low` to `high` Hz, falling off on both sides."""
    return lambda f: 1 / np.sqrt((1 + (low / f) ** (2 * slope)) * (1 + (f / high) ** (2 * slope)))


def swells(random, seconds, slowest, depth):
    """How loud it is over time, with waves of `slowest` seconds and shorter; 1 on average."""
    times = np.arange(int(seconds * RATE)) / RATE
    rounds = int(round(seconds / slowest))
    made = sum(np.sin(2 * np.pi * (n * rounds * times / seconds + random.random())) / n for n in (1, 2, 3))
    return 1 + depth * made / 1.8


def drops(random, seconds, per_second, low, high, ring):
    """Single drops that land near: each a short tick that rings for about `ring` seconds."""
    count = int(seconds * RATE)
    made = np.zeros(count)
    length = int(ring * 6 * RATE)
    times = np.arange(length) / RATE
    for _ in range(int(per_second * seconds)):
        pitch = low * (high / low) ** random.random()
        # Most are far off and so faint.
        loud = random.random() ** 4
        tick = loud * np.sin(2 * np.pi * pitch * times + random.random() * 6) * np.exp(-times / (ring * (0.4 + random.random())))
        at = (int(random.random() * count) + np.arange(length)) % count
        made[at] += tick
    return made / np.sqrt(np.mean(made**2))


def claps(random, seconds, count, rise, fall, spread):
    """How loud it is over time: `count` claps, the later the fainter, each fading over about `fall` seconds."""
    times = np.arange(int(seconds * RATE)) / RATE
    made = np.zeros(len(times))
    for n in range(count):
        at = 0.02 + (0 if n == 0 else spread * random.random() ** 1.3)
        since = np.maximum(times - at, 0)
        loud = (1 if n == 0 else 0.25 + 0.7 * random.random()) * np.exp(-1.6 * at / spread)
        made += loud * np.minimum(since / rise, 1) * np.exp(-since / (fall * (0.6 + 0.8 * random.random())))
    return made * np.minimum((seconds - times) / 1.5, 1)


def save(name, samples, loud=0.16):
    """`loud` is the mean loudness, of the most there is."""
    samples = samples / np.sqrt(np.mean(samples**2)) * loud
    samples = np.tanh(samples)
    wav_path = FOLDER / f"{name}.wav"
    with wave.open(str(wav_path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes((samples * 32767).astype("<i2").tobytes())
    subprocess.run(["flac", "--force", "--best", "--silent", "--delete-input-file", str(wav_path)], check=True)


if __name__ == "__main__":
    random = np.random.default_rng(1)
    # Under the open sky: the hiss of thousands of drops, and those close by.
    save("rain_open", noise(random, 7, band(900, 5200, 1)) + 0.55 * drops(random, 7, 420, 1400, 6500, 0.0035) + 0.3 * drops(random, 7, 60, 500, 1500, 0.009))
    # From under a roof: the low roar that is left of it, and drips.
    save("rain_roof", noise(random, 7, band(110, 520, 1.5)) + 0.22 * drops(random, 7, 14, 380, 900, 0.012))
    # Air that passes the ear.
    save("wind_low", noise(random, 11, band(45, 210, 1.5)) * swells(random, 11, 5.5, 0.35))
    # Wind that edges and gaps sing in.
    howl = sum(noise(random, 13, band(centre * 0.94, centre * 1.06, 6)) * swells(random, 13, slowest, 0.8) for centre, slowest in ((390, 6.5), (520, 13 / 3), (735, 3.25)))
    save("wind_howl", howl + 0.7 * noise(random, 13, band(250, 1100, 1)))
    # Thunder, by how far off it is: a crack that tears, and what rolls on over the clouds.
    tear = noise(random, 3.5, band(500, 5000, 1)) * claps(random, 3.5, 14, 0.002, 0.045, 0.5)
    body = noise(random, 3.5, band(70, 420, 1.5)) * claps(random, 3.5, 7, 0.006, 0.4, 0.9)
    save("thunder_crack", tear + 1.1 * body, 0.13)
    for n, seconds in ((1, 11), (2, 13)):
        low = noise(random, seconds, band(28, 110, 1.5)) * claps(random, seconds, 11, 0.12, 1.1, seconds * 0.55)
        middle = noise(random, seconds, band(110, 330, 1.5)) * claps(random, seconds, 9, 0.05, 0.6, seconds * 0.4)
        save(f"thunder_roll_{n}", low + 0.45 * middle, 0.15)
