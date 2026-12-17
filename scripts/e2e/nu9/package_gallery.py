"""Package verified Vizor videos without re-encoding or including private run files."""

import argparse
import json
import re
import subprocess
import tempfile
import textwrap
import zipfile
from pathlib import Path

from evidence import STAGES, require, stem
from serve import load_site

NAME = "vizor-ironwood-nu9"

# Each sentence describes just the current wallet owner's view.
CAPTIONS = {
    1: [
        "Bob can receive money before registering.",
        "Alice checks Bob’s address and the fee.",
        "Alice’s payment is complete.",
        "Bob finds his first payment privately.",
    ],
    2: [
        "A sponsor can cover Bob’s registration.",
        "The sponsor accepts Bob’s request.",
        "The sponsor sends the registration.",
        "Vizor finds Bob’s entry privately.",
        "Bob can now share one still code.",
    ],
    3: [
        "Bob copies his short address.",
        "Alice looks up the address privately.",
        "Vizor verifies the address for Alice.",
        "Alice reviews the payment and total.",
        "Alice sends the payment.",
        "Bob receives it privately.",
    ],
    4: [
        "Alice pays Bob using his saved address.",
        "Alice sees the first payment in Activity.",
        "Alice reviews the second payment.",
        "Two payments now appear in Activity.",
        "Alice reviews the third payment.",
        "The third payment is complete.",
        "Bob sees all three incoming payments.",
    ],
    5: [
        "Alice wants a separate receiving address.",
        "Alice checks the registration fee.",
        "Vizor registers the new address.",
        "Alice shares her new address with Bob.",
        "Bob checks the amount and address.",
        "Bob spends funds from his first payment.",
        "Alice receives the payment.",
    ],
    6: [
        "Alice checks the gift card and fee.",
        "Alice copies the gift card link.",
        "The new owner checks the gift card.",
        "Vizor redeems the gift card.",
        "The wallet receives the gift less the fee.",
        "A sponsor accepts the new wallet’s request.",
        "The sponsor sends a separate registration.",
        "The new owner gets a short address.",
    ],
    7: [
        "Morgan saves the secret passphrase.",
        "The wallet is removed from this device.",
        "A payment arrives while Morgan is offline.",
        "Ten more payments arrive.",
        "Morgan restores the wallet privately.",
        "Vizor finds all eleven payments.",
        "Morgan’s balance and activity are back.",
    ],
    8: [
        "Sam starts with an empty wallet.",
        "The pending payment cannot be spent.",
        "Vizor waits for the network to catch up.",
        "Only confirmed funds count toward the balance.",
    ],
    9: [
        "Old data leaves Sam’s balance unchanged.",
        "The wrong key stops the payment.",
        "Damaged data cannot change the balance.",
        "Vizor stops a request missing its key.",
    ],
    10: [
        "Alice checks both recipients and the network fee.",
        "Alice sees both payments on her receipt.",
        "Robin sees only the amount received.",
    ],
}

ASS_HEADER = """[Script Info]
Title: Ironwood wallet walkthrough
ScriptType: v4.00+
PlayResX: 1620
PlayResY: 1080
WrapStyle: 2
ScaledBorderAndShadow: yes

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Caption,DejaVu Sans,29,&H00C5EAA1,&H00C5EAA1,&H001E201B,&H001E201B,0,0,0,0,100,100,0,0,1,0,0,5,0,0,0,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""


def timestamp(centiseconds):
    total, hundredths = divmod(centiseconds, 100)
    minutes, seconds = divmod(total, 60)
    hours, minutes = divmod(minutes, 60)
    return f"{hours:02}:{minutes:02}:{seconds:02},{hundredths:02}0"


def captions(cases):
    srt, ass = [], [ASS_HEADER]
    offset = 0
    for case in cases:
        cues = CAPTIONS[case["number"]]
        times = [(offset / 30 + still["time"]) for still in case["stills"]]
        offset += case["frames"]
        times.append(offset / 30)
        for start, finish, text in zip(times[:-1], times[1:], cues, strict=True):
            # Leave room for the copy toast and the next screen transition.
            a = round(start * 100) + 4
            # At the chapter end there is a cut instead of a UI transition.
            margin = 12 if finish == times[-1] else 60
            b = min(a + 310, round(finish * 100) - margin)
            require(b - a >= 270 and len(text) * 100 <= 17 * (b - a), "caption would be too fast")
            begin, end = timestamp(a), timestamp(b)
            lines = textwrap.fill(text, width=41)
            srt.append(f"{len(srt) + 1}\n{begin} --> {end}\n{lines}\n\n")
            t1, t2 = (t[1:-1].replace(",", ".") for t in (begin, end))
            ass.append(f"Dialogue: 0,{t1},{t2},Caption,,0,0,0,,{{\\an5\\pos(810,126)}}{text}\n")
    return "".join(srt), "".join(ass)


def ffmpeg(*args):
    return subprocess.run(
        ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-n", *args],
        check=True,
        stdout=subprocess.PIPE,
        timeout=300,
    ).stdout


def frame_hashes(path):
    report = ffmpeg(
        "-threads",
        "4",
        "-i",
        path,
        "-map",
        "0:v:0",
        "-pix_fmt",
        "yuv420p",
        "-f",
        "framehash",
        "-hash",
        "sha256",
        "-",
    )
    return [
        line.rsplit(b",", 1)[1].strip() for line in report.splitlines() if not line.startswith(b"#")
    ]


def verify_reel(path, cases, frames, captioned):
    info = json.loads(
        subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-count_packets",
                "-show_streams",
                "-show_chapters",
                "-of",
                "json",
                path,
            ],
            timeout=30,
        )
    )
    offset = 0
    for chapter, case in zip(info["chapters"], cases, strict=True):
        require(abs(float(chapter["start_time"]) - offset / 30) < 0.002, "incorrect chapter start")
        require(chapter["tags"]["title"] == f"{case['number']:02}  {case['title']}", "chapter name")
        offset += case["frames"]
    video, *others = info["streams"]
    require(
        video["codec_name"] == "h264"
        and video["pix_fmt"] == "yuv420p"
        and video["avg_frame_rate"] == "30/1"
        and int(video["nb_read_packets"]) == offset,
        "movie format",
    )
    if captioned:
        (subtitle,) = others
        require(
            subtitle["codec_name"] == "ass"
            and subtitle["disposition"]["default"] == 1
            and int(subtitle["nb_read_packets"]) == sum(len(v) for v in CAPTIONS.values()),
            "subtitle track",
        )
    else:
        raw = path.read_bytes()
        require(raw.index(b"moov") < raw.index(b"mdat"), "movie fast start")
    require(
        len(frames) == offset and frame_hashes(path) == frames, "decoded movie differs from clips"
    )
    print(f"{path.name} · {len(cases)} chapters · {offset} matching decoded frames", flush=True)


def package(site, out):
    site = site.resolve()
    files = load_site(site)
    del files["/"]
    cases = json.loads(files["/verification.json"][0])["cases"]
    out.mkdir(mode=0o700, parents=True, exist_ok=False)
    tracks = out / "subtitles"
    tracks.mkdir()
    subtitles, positioned = captions(cases)
    track = tracks / (NAME + ".en.ass")
    track.write_text(positioned)
    (tracks / (NAME + ".en.srt")).write_text(subtitles)
    lines = ["ffconcat version 1.0"]
    meta = [";FFMETADATA1", "title=Vizor · Ironwood payments on NU9 regtest"]
    frames = []
    for case in cases:
        number = case["number"]
        name = case["file"]
        require(
            name == stem(number) + ".mp4" and len(STAGES[number].split()) == len(case["stills"]),
            "unexpected chapter",
        )
        lines.append(f"file 'site/{name}'")
        start = len(frames)
        chunk = frame_hashes(site / name)
        require(len(chunk) == case["frames"], "chapter frame count")
        frames.extend(chunk)
        title = case["title"]
        require(not re.search(r"[\\;=#\r\n]", title), "unsupported chapter title")
        meta.extend(
            [
                "[CHAPTER]",
                "TIMEBASE=1/30",
                f"START={start}",
                f"END={len(frames)}",
                f"title={number:02}  {title}",
            ]
        )
    movie = out / (NAME + ".mp4")
    mkv = out / (NAME + "-captioned.mkv")
    with tempfile.TemporaryDirectory() as work:
        temp = Path(work)
        (temp / "site").symlink_to(site, target_is_directory=True)
        playlist = temp / "clips.ffconcat"
        chapters = temp / "chapters.txt"
        playlist.write_text("\n".join(lines) + "\n")
        chapters.write_text("\n".join(meta) + "\n")
        ffmpeg(
            "-f",
            "concat",
            "-safe",
            "1",
            "-i",
            playlist,
            "-f",
            "ffmetadata",
            "-i",
            chapters,
            "-map",
            "0:v:0",
            "-map_chapters",
            "1",
            "-map_metadata",
            "1",
            "-codec",
            "copy",
            "-movflags",
            "+faststart",
            movie,
        )
    ffmpeg(
        "-i",
        movie,
        "-i",
        track,
        "-map",
        "0:v:0",
        "-map",
        "1:s:0",
        "-map_chapters",
        "0",
        "-map_metadata",
        "0",
        "-c",
        "copy",
        "-metadata:s:s:0",
        "language=eng",
        "-metadata:s:s:0",
        "title=English · Wallet walkthrough",
        "-disposition:s:0",
        "default",
        mkv,
    )
    verify_reel(movie, cases, frames, False)
    verify_reel(mkv, cases, frames, True)
    (out / "review-reel-frames.sha256").write_bytes(b"\n".join(frames) + b"\n")

    # Use the same strict allow-list as the server. No worker files or raw
    # run logs, even if they are inadvertently copied into the source folder.
    archive = out / (NAME + "-qa.zip")
    with zipfile.ZipFile(archive, "x", compression=zipfile.ZIP_DEFLATED) as z:
        for name, (data, _, _) in sorted(files.items()):
            z.writestr(name.removeprefix("/"), data)
    with zipfile.ZipFile(archive) as z:
        require(
            z.testzip() is None and len(z.namelist()) == len(files), "offline archive integrity"
        )
        for name, (data, _, _) in files.items():
            require(z.read(name.removeprefix("/")) == data, "archive differs from site")
    print(f"{archive.name} · {len(files)} verified public files")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path, help="gallery directory with verification.json")
    parser.add_argument("output", type=Path, help="new directory outside the site")
    options = parser.parse_args()
    require(
        not options.output.resolve().is_relative_to(options.site.resolve()),
        "keep bundles outside site",
    )
    package(options.site, options.output)
