"""Rebuild or check Aurora's bundled A/V sync fixture. No tools are needed at playback."""

import argparse
import array
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

CLIP = Path(__file__).resolve().parents[1] / "assets/clips/sync-test.mp4"
FPS, RATE, SECONDS = 60, 48_000, 10
BEATS = range(1, SECONDS)
FLASH_FRAMES = 3
SAMPLES_PER_FRAME = RATE // FPS


def picture():
    # Only regeneration needs Pillow (10.1+). The checker uses the standard library.
    from PIL import Image, ImageDraw, ImageFont

    white, muted, mint, gold = "#F4F7FF", "#ABBCD3", "#64EBDE", "#FFD374"
    base = Image.new("RGB", (1280, 720), "#0B1020")
    fonts = {n: ImageFont.load_default(size=n) for n in (28, 32, 36, 46, 74)}

    def label(draw, xy, text, size, color=white, anchor="mm"):
        draw.text(xy, text, font=fonts[size], fill=color, anchor=anchor)

    draw = ImageDraw.Draw(base)
    label(draw, (72, 65), "AURORA   /   SYNC TEST", 32, mint, "lm")
    label(draw, (1208, 65), "60 fps    /    48 kHz", 32, muted, "rm")
    draw.line((72, 111, 1208, 111), "#324159", 2)
    label(draw, (640, 162), "At the beep, read the marker.", 46)
    draw.rounded_rectangle((68, 290, 1212, 524), 26, "#151F34")
    draw.line((100, 392, 1180, 392), "#8496B1", 4)
    for step in range(-30, 31):
        x = 640 + step * 18
        major = step % 6 == 0
        if major:
            label(draw, (x, 474), str(step * 100 // 6), 28, white)
        draw.line((x, 392, x, 432 if major else 409), mint if step == 0 else muted, 4 if major else 2)
    draw.line((640, 304, 640, 432), mint, 6)
    label(draw, (90, 241), "AUDIO EARLY", 36, muted, "lm")
    label(draw, (1190, 241), "AUDIO LATE", 36, muted, "rm")
    label(draw, (640, 241), "IN SYNC", 36, mint)

    def frame(index):
        image = base.copy()
        draw = ImageDraw.Draw(image)
        beat = (index + FPS // 2) // FPS
        if beat not in BEATS:
            label(draw, (640, 618), "Get ready" if not beat else "Complete", 46, mint)
            return image.tobytes()
        delta = index - beat * FPS
        x = 640 + delta * 18
        if 0 <= delta < FLASH_FRAMES:
            draw.rounded_rectangle((492, 202, 788, 280), 22, white)
            label(draw, (640, 241), "IN SYNC", 36, "#0B1020")
        draw.polygon([(x - 22, 317), (x + 22, 317), (x, 349)], gold)
        draw.line((x, 344, x, 430), gold, 8)
        draw.ellipse((x - 14, 378, x + 14, 406), fill=gold)
        label(draw, (80, 617), f"PULSE   {beat} / {len(BEATS)}", 32, muted, "lm")
        offset = round(delta * 1000 / FPS)
        label(draw, (640, 617), f"{offset:+d} ms" if offset else "0 ms", 74, gold)
        label(draw, (1200, 617), "1 tick = 16.7 ms", 32, muted, "rm")
        return image.tobytes()

    return frame


def generate(ffmpeg):
    # PTS zero is shared. One video frame spans exactly 800 audio samples.
    pcm = array.array("h", [0]) * (SECONDS * RATE)
    length = RATE * 30 // 1000
    for beat in BEATS:
        start = beat * FPS * SAMPLES_PER_FRAME
        for i in range(length):
            wavelet = math.sin(2 * math.pi * 1000 * i / RATE)
            pcm[start + i] = round(5200 * wavelet * (1 - i / length) ** 2)
    if sys.byteorder == "big":
        pcm.byteswap()

    frame = picture()
    with tempfile.TemporaryDirectory() as tmp:
        sound = Path(tmp) / "pulses.wav"
        with wave.open(str(sound), "wb") as output:
            output.setparams((1, 2, RATE, 0, "NONE", "NONE"))
            output.writeframes(pcm.tobytes())
        command = [
            ffmpeg, "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24",
            "-s", "1280x720", "-r", str(FPS), "-i", "-", "-i", str(sound),
            "-c:v", "libx264", "-crf", "15", "-pix_fmt", "yuv420p", "-bf", "0",
            "-g", str(FPS), "-sc_threshold", "0", "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart", str(CLIP),
        ]
        with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
            for index in range(SECONDS * FPS):
                encoder.stdin.write(frame(index))
        if encoder.returncode:
            raise SystemExit("FFmpeg failed to encode the sync clip")


def check(ffmpeg):
    def decode(*options):
        return subprocess.check_output([ffmpeg, "-loglevel", "error", "-i", str(CLIP), *options, "-"])

    # The top edge of the centre label turns white for three frames at each beat.
    pixels = decode("-vf", f"fps={FPS}:start_time=0,crop=2:2:640:210,format=gray", "-f", "rawvideo")
    flashes = [i for i, luma in enumerate(pixels[::4]) if luma > 220]
    expected = [beat * FPS + k for beat in BEATS for k in range(FLASH_FRAMES)]
    if len(pixels) != SECONDS * FPS * 4 or flashes != expected:
        raise SystemExit(f"Unexpected visual marker frames: {flashes}")

    # Respect the MP4 edit list and stream timestamps when decoding AAC.
    pcm = array.array("h", decode("-af", "aresample=first_pts=0", "-ac", "1", "-ar", str(RATE), "-f", "s16le"))
    if sys.byteorder == "big":
        pcm.byteswap()
    onsets = []
    for i, sample in enumerate(pcm):
        if abs(sample) > 1000 and (not onsets or i - onsets[-1] > RATE // 25):
            onsets.append(i)
    if len(onsets) != len(BEATS):
        raise SystemExit(f"Unexpected audio marker samples: {onsets}")
    errors = [sample - frame * SAMPLES_PER_FRAME for sample, frame in zip(onsets, flashes[::FLASH_FRAMES])]
    if max(map(abs, errors)) > RATE // 1000:
        raise SystemExit(f"Audio marker offsets exceed 1 ms: {errors} samples")
    print(f"{len(onsets)} pulses checked. Audio onset minus flash in samples at {RATE} Hz: {errors}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ffmpeg", default="ffmpeg")
    parser.add_argument("--generate", action="store_true", help="replace the bundled clip, then check it")
    args = parser.parse_args()
    if args.generate:
        generate(args.ffmpeg)
    check(args.ffmpeg)
