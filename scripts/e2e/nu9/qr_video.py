"""Verify the symbols in decoded H.264 frames independently of Flutter layout."""

import hashlib
import json
import math
import re
import subprocess
from dataclasses import dataclass
from itertools import groupby
from pathlib import Path

from evidence import check_qr, require

WORKER = Path(__file__).resolve().parents[3] / "build/nu9/target/debug/vizor-nu9"
FPS = 30
# A native-resolution window around the wallet content, never resampled.
WIDTH = 560
HEIGHT = 660
BINARY = bytes(255 if i >= 128 else 0 for i in range(256))
BRIGHT = re.compile(rb"[\xd1-\xff]{300,}")
UR = re.compile(rb"UR:BYTES/([1-9]\d*)-([1-9]\d*)/[A-Z]+")


@dataclass(frozen=True)
class Symbol:
    left: int
    top: int
    count: int
    pitch: int

    @property
    def size(self):
        return (self.count + 8) * self.pitch

    @property
    def version(self):
        return (self.count - 17) // 4

    def crop(self, frame):
        offset = (self.top - 4 * self.pitch) * WIDTH + self.left - 4 * self.pitch
        return b"".join(
            frame[i : i + self.size] for i in range(offset, offset + WIDTH * self.size, WIDTH)
        )


def locate(frame):
    """Use the first finder pattern to measure the actual module pitch."""
    surface = BRIGHT.search(frame)
    require(surface is not None, "white QR surface missing")
    y, x = divmod(surface.start(), WIDTH)
    width = len(surface[0])
    for top in range(y, y + 60):
        start = top * WIDTH + x
        row = frame[start : start + width].translate(BINARY)
        left = row.find(b"\0")
        if left < 0:
            continue
        run = row.index(b"\xff", left) - left
        require(run % 7 == 0 and run >= 35, "QR must have whole modules at least 5 px wide")
        pitch = run // 7
        length = row.rindex(b"\0") + 1 - left
        count, remainder = divmod(length, pitch)
        require(
            not remainder and 21 <= count <= 65 and count % 4 == 1, "invalid QR size or version"
        )
        code = Symbol(left + x, top, count, pitch)
        require(abs(width - code.size) <= 1, "QR quiet zone width")
        return code
    raise ValueError("QR finder not visible")


def validate_pattern(square, symbol):
    """Verify every module square, its four-module border and the format bits."""
    pitch, width, count = symbol.pitch, symbol.size, symbol.count
    require(len(square) == width * width, "clipped QR")
    rows = []
    for y in range(0, width, pitch):
        line = square[y * width : (y + 1) * width]
        modules = line[::pitch]
        if y // pitch < 4 or y // pitch >= count + 4:
            require(line == b"\xff" * width, "non-white quiet zone")
        else:
            require(modules[:4] + modules[-4:] == b"\xff" * 8, "missing quiet zone")
            rows.append(modules[4:-4])
        expected = b"".join(bytes([pixel]) * pitch for pixel in modules) * pitch
        require(square[y * width : (y + pitch) * width] == expected, "non-square QR modules")

    # Read the first format copy from least significant to most significant bit.
    points = [(8, i) for i in (*range(6), 7, 8)] + [(i, 8) for i in (7, *range(5, -1, -1))]
    bits = sum((rows[y][x] == 0) << bit for bit, (x, y) in enumerate(points))
    require((bits ^ 0x5412) >> 13 == 0, "QR error correction must be M")


def decode_image(square, symbol):
    validate_pattern(square, symbol)
    # PGM keeps exactly the raster that passed the module checks.
    pixels = f"P5\n{symbol.size} {symbol.size}\n255\n".encode() + square
    result = subprocess.run(
        ["zbarimg", "--set", "qrcode.binary=1", "--raw", "--nodbus", "-q", "-"],
        input=pixels,
        stdout=subprocess.PIPE,
        timeout=10,
        check=True,
    ).stdout
    require(result.endswith(b"\n") and result.count(b"\n") == 1, "expected one QR per frame")
    return result[:-1]


def samples(video, offset, frames):
    data = subprocess.run(
        [
            "ffmpeg",
            "-nostdin",
            "-v",
            "error",
            "-ss",
            str(offset),
            "-threads",
            "4",
            "-i",
            video,
            "-vf",
            f"crop={WIDTH}:{HEIGHT}:(iw-{WIDTH})/2:200,format=gray",
            "-frames:v",
            str(frames),
            "-f",
            "rawvideo",
            "-",
        ],
        stdout=subprocess.PIPE,
        check=True,
        timeout=60,
    ).stdout
    stride = WIDTH * HEIGHT
    require(len(data) == stride * frames, "insufficient QR video frames")
    for pos in range(0, len(data), stride):
        yield data[pos : pos + stride]


def recover(readings, event, worker):
    """Decode two independent, complete passes starting at the recorded phase."""
    runs = [(part, len(list(group))) for part, group in groupby(readings)]
    require(len(readings) >= 6 * FPS, "less than six seconds of animated QR")
    parts = {}
    sequence = []
    for value, _ in runs:
        match = UR.fullmatch(value)
        require(match, "expected multipart UR:BYTES")
        index, total = map(int, match.groups())
        require(total == 13 and 1 <= index <= total, "unexpected UR source fragment count")
        require(parts.setdefault(index, value) == value, "UR changed during playback")
        if sequence:
            require(index == sequence[-1] % total + 1, "skipped or reordered UR frame")
        sequence.append(index)

    # The first and last symbols can be partial. At 30 fps each interior hold
    # should last six frames, allowing capture jitter around the 200 ms clock.
    interior = runs[1:-1]
    require(len(interior) >= 2 * total, "less than two full UR cycles")
    require(all(4 <= length <= 8 for _, length in interior), "irregular QR playback")
    average = sum(n for _, n in interior) * 1000 / (FPS * len(interior))
    require(abs(average - 200) <= 5, "QR playback is not 5 fps")
    for start in (0, total):
        batch = [value.decode("ascii") for value, _ in interior[start : start + total]]
        uri = subprocess.run(
            [worker, "verify-ur"],
            input=json.dumps(batch).encode(),
            stdout=subprocess.PIPE,
            timeout=15,
            check=True,
        ).stdout
        check_qr(uri, event)
        require(
            hashlib.sha256(uri).hexdigest() == event["qrSha256"], "reassembled URI hash mismatch"
        )
    return {"parts": total, "cyclesVerified": 2, "meanIntervalMs": round(average, 2)}


def verify_code(video, event, poster, until, worker=WORKER):
    animated = event["stage"] == "request"
    # Check the whole time the code is visible, including the copy action
    # and its toast. The next step timestamp includes a short settling delay.
    frames = round(until * FPS) - math.ceil(event["time"] * FPS)
    require(0 < frames <= 30 * FPS, "invalid QR time window")
    cache = {}
    readings = []
    ended = False
    for frame in samples(video, event["time"], frames):
        if not readings:
            symbol = locate(frame)
            if animated:
                require(symbol.pitch * symbol.count >= 360, "request data pattern below 360 px")
        square = symbol.crop(frame).translate(BINARY)
        if square[: symbol.size].count(255) < symbol.size // 2:
            ended = True
            continue
        require(not ended, "QR vanished during playback")
        # Repeated raster frames share the same module and decoder checks.
        if square not in cache:
            cache[square] = decode_image(square, symbol)
        readings.append(cache[square])
    require(len(readings) >= (6 if animated else 3) * FPS, "QR was visible too briefly")
    require(poster in readings, "poster QR not found in video")
    result = {
        "stage": event["stage"],
        "framesChecked": len(readings),
        "secondsChecked": round(len(readings) / FPS, 3),
        "version": symbol.version,
        "level": "M",
        "pitch": symbol.pitch,
        "pattern": symbol.pitch * symbol.count,
        "quietModules": 4,
        "sha256": event["qrSha256"],
    }
    if animated:
        result.update(recover(readings, event, worker))
        print(f"URI reassembled twice from video · SHA-256 {event['qrSha256']}", flush=True)
    else:
        require(len(cache) == 1, "short address must be a single still code")
        check_qr(poster, event)
        require(hashlib.sha256(poster).hexdigest() == event["qrSha256"], "short QR hash mismatch")
    return result
