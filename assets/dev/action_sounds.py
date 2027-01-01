# Builds the placeholder sounds of steps, blasts, and falling snow from noise and a few low
# tones, so nothing here comes from a recording. Needs numpy and the flac tool.
# Run with
#   python3 assets/dev/action_sounds.py

import numpy as np

from weather_sounds import RATE, band, noise, save


def seconds_of(seconds):
    return np.arange(int(seconds * RATE)) / RATE


def burst(random, seconds, low, high, start, rise, decay):
    """Noise from `low` to `high` Hz that sets in at `start` and dies away in about `decay`, s."""
    times = seconds_of(seconds) - start
    loud = np.where(times < 0, 0, np.minimum(times / rise, 1) * np.exp(-np.maximum(times, 0) / decay))
    return noise(random, seconds, band(low, high)) * loud


def thump(seconds, start, hz, decay):
    """A low tone that falls as it dies away, as what is struck does."""
    times = np.maximum(seconds_of(seconds) - start, 0)
    phase = hz * (times + 0.35 * decay * (1 - np.exp(-times / decay)))
    return np.sin(2 * np.pi * phase) * np.exp(-times / decay)


def grains(random, seconds, count, start, end, low, high):
    """Many small crunches between `start` and `end`, s, most in the middle."""
    made = np.zeros(int(seconds * RATE))
    for _ in range(count):
        at = start + (end - start) * random.beta(2, 2.4)
        length = 0.002 + 0.006 * random.random()
        times = seconds_of(length * 5)
        grain = random.normal(size=len(times)) * np.exp(-times / length) * random.random() ** 2
        first = int(at * RATE)
        end_at = min(first + len(grain), len(made))
        made[first:end_at] += grain[: end_at - first]
    waves = np.fft.rfft(made) * band(low, high)(np.maximum(np.fft.rfftfreq(len(made), 1 / RATE), 1))
    made = np.fft.irfft(waves, len(made))
    return made / np.abs(made).max()


def finished(samples):
    fade = np.minimum(1, np.arange(len(samples))[::-1] / (0.01 * RATE))
    return samples * fade


def hard_step(random):
    toe = 0.055 + 0.03 * random.random()
    heel = 0.9 * thump(0.24, 0.002, 85 + 25 * random.random(), 0.028) + 0.6 * burst(random, 0.24, 450, 2800, 0.002, 0.001, 0.011)
    return heel + 0.35 * thump(0.24, toe, 130 + 30 * random.random(), 0.016) + 0.32 * burst(random, 0.24, 900, 5200, toe, 0.004, 0.022)


def snow_step(random):
    pressed = 0.9 * grains(random, 0.36, 170, 0.0, 0.17, 500, 4200) + 0.55 * grains(random, 0.36, 70, 0.13, 0.3, 700, 5200)
    return pressed + 0.35 * thump(0.36, 0.01, 60, 0.04) + 0.12 * burst(random, 0.36, 180, 700, 0.01, 0.03, 0.06)


def wet_step(random):
    made = 0.75 * hard_step(random)
    made = np.pad(made, (0, int(0.34 * RATE) - len(made)))
    made += 0.3 * burst(random, 0.34, 1300, 7000, 0.006, 0.008, 0.045)
    for _ in range(9):
        # A bubble's tone rises as it closes.
        start, hz = 0.02 + 0.2 * random.random(), 500 + 1700 * random.random()
        times = np.maximum(seconds_of(0.34) - start, 0)
        made += 0.13 * random.random() * np.sin(2 * np.pi * hz * times * (1 + 6 * times)) * np.exp(-times / 0.012)
    return made


def blast(random):
    length = 2.2
    crack = 2.2 * burst(random, length, 300, 9000, 0.0, 0.0006, 0.012)
    body = 1.5 * burst(random, length, 70, 900, 0.001, 0.003, 0.13) + 1.8 * thump(length, 0.001, 46, 0.2)
    roar = 0.55 * burst(random, length, 40, 260, 0.02, 0.05, 0.5)
    falls = 0.1 * grains(random, length, 240, 0.25, 1.9, 1200, 6000)
    return np.tanh(1.4 * (crack + body + roar)) + falls


def snow_slide(random):
    length = 1.7
    times = seconds_of(length)
    # Ever faster, until all is over the edge.
    swells = np.minimum((times / 1.15) ** 1.6, 1) * np.where(times < 1.15, 1, np.exp(-(times - 1.15) / 0.14))
    hiss = noise(random, length, band(300, 2600)) * swells
    rumble = noise(random, length, band(45, 220)) * swells
    return 0.7 * hiss + 0.8 * rumble + 0.35 * burst(random, length, 200, 1800, 0.0, 0.004, 0.05)


def snow_thump(random):
    length = 0.5
    body = 1.1 * thump(length, 0.002, 62, 0.06) + 0.6 * burst(random, length, 80, 600, 0.0, 0.006, 0.06)
    return body + 0.35 * grains(random, length, 160, 0.0, 0.32, 500, 4000)


def ice_shatter(random):
    length = 0.7
    # Ice is brittle and damps at once: cracks of noise, none of which rings as metal or glass does.
    made = burst(random, length, 900, 7000, 0.001, 0.0004, 0.009) + 0.35 * burst(random, length, 300, 900, 0.001, 0.001, 0.014)
    # Pieces that crack, first where it breaks and then as they skip on.
    for n in range(26):
        at = 0.002 + 0.012 * random.random() if n < 7 else 0.03 + 0.38 * random.random() ** 1.6
        loud = (0.6 if n < 7 else 0.4 * (1 - at)) * (0.3 + 0.7 * random.random())
        middle = 1300 * 4 ** random.random()
        made += loud * burst(random, length, 0.6 * middle, 1.7 * middle, at, 0.0003, 0.0015 + 0.0045 * random.random())
    made += 0.16 * grains(random, length, 90, 0.01, 0.4, 1500, 8000)
    return made


if __name__ == "__main__":
    random = np.random.default_rng(2)
    for name, make, loud in (("step_hard", hard_step, 0.1), ("step_snow", snow_step, 0.1), ("step_wet", wet_step, 0.1)):
        for i in range(4):
            save(f"{name}_{i + 1}", finished(make(random)), loud)
    save("blast", finished(blast(random)), 0.24)
    save("snow_slide", finished(snow_slide(random)), 0.12)
    save("snow_thump", finished(snow_thump(random)), 0.12)
    save("ice_shatter", finished(ice_shatter(random)), 0.08)
