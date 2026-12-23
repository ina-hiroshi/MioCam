#!/usr/bin/env python3
"""ループ再生用の CAF を生成する。"""

import math
from pathlib import Path
import random
import shutil
import struct
import subprocess
import tempfile
import wave

RATE = 22050
OUTPUT = Path(__file__).resolve().parents[1] / "MioCam" / "Resources"


def lullaby():
    # ブラームスの子守歌（作品49の4）。音高は MIDI 番号、長さは拍数。
    notes = [
        (64, .5), (64, .5), (67, 1.5), (64, .5), (64, 1),
        (67, 2), (64, .5), (67, .5), (72, 1), (71, 1), (69, 1),
        (69, 1), (67, 1), (62, .5), (64, .5), (65, 1), (62, 1),
        (62, .5), (64, .5), (65, 2), (62, .5), (65, .5),
        (71, .5), (69, .5), (67, 1), (71, 1), (72, 3),
        (60, 1), (60, 1), (72, 2), (69, 1), (65, 1), (67, 2),
        (64, 1), (60, 1), (65, 1), (67, .5), (69, .5),
        (67, 2), (60, 1), (60, 1), (72, 2), (69, 1), (65, 1),
        (67, 2), (64, 1), (60, 1), (65, 1), (64, 1), (62, 1), (60, 3),
    ]
    beat = 0.68
    length = round(sum(beats for _, beats in notes) * beat * RATE)
    samples = [0.0] * length
    start = 0.0
    for pitch, beats in notes:
        frequency = 440 * 2 ** ((pitch - 69) / 12)
        duration = beats * beat + 0.2
        offset = round(start * RATE)
        for frame in range(round(duration * RATE)):
            t = frame / RATE
            attack = min(1, t / 0.045)
            release = min(1, (duration - t) / 0.2)
            phase = math.tau * frequency * t
            tone = math.sin(phase) + 0.16 * math.sin(2 * phase)
            samples[(offset + frame) % length] += 0.25 * attack * release * math.exp(-2.5 * t) * tone
        start += beats * beat
    return samples


def white_noise():
    rng = random.Random(300)
    noise = [rng.uniform(-1, 1) for _ in range(16 * RATE)]
    alpha = 1 - math.exp(-math.tau * 1500 / RATE)
    first = second = 0.0
    samples = []
    # 1周目でフィルタを定常状態にしてから、2周目を保存する。
    for repeat in range(2):
        for sample in noise:
            first += alpha * (sample - first)
            second += alpha * (first - second)
            if repeat == 1:
                samples.append(0.36 * second)
    return samples


def write_caf(destination, samples):
    pcm = struct.pack(f"<{len(samples)}h", *(round(sample * 32767) for sample in samples))
    converter = shutil.which("afconvert")
    if converter:
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "source.wav"
            converted = Path(directory) / "output.caf"
            with wave.open(str(source), "wb") as audio:
                audio.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
                audio.writeframes(pcm)
            result = subprocess.run([converter, "-f", "caff", "-d", "ima4", str(source), str(converted)],
                                    capture_output=True, check=False)
            if result.returncode == 0 and converted.is_file():
                shutil.copyfile(converted, destination)
                return
    # CAF の LPCM はフラグ 2 でリトルエンディアン。
    desc = struct.pack(">d4sIIIII", RATE, b"lpcm", 2, 2, 1, 1, 16)
    with destination.open("wb") as audio:
        audio.write(struct.pack(">4sHH4sq", b"caff", 1, 0, b"desc", len(desc)))
        audio.write(desc)
        audio.write(struct.pack(">4sqI", b"data", len(pcm) + 4, 0))
        audio.write(pcm)


if __name__ == "__main__":
    write_caf(OUTPUT / "lullaby.caf", lullaby())
    write_caf(OUTPUT / "white_noise.caf", white_noise())
