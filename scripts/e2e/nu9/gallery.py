"""Verify one recording run and build a public directory from approved files only."""

import argparse
import hashlib
import json
import re
import shutil
import subprocess
from html import escape
from pathlib import Path

from evidence import LOGO_FILTER, QR_STAGES, require, stem, verify
from qr_video import verify_code

HERE = Path(__file__).resolve().parent
# Each tuple gives the heading, purpose, poster stage and ordered still labels.
CASES = {
    1: (
        "A first payment with zero ZEC",
        "Bob shares an animated payment request. Vizor encodes the entire req-pqek URI as UR bytes. Alice checks its KeyDigest without a directory query. Bob spends the resulting note in case 05.",
        "request",
        "Animated request|Review|Sent|Received",
    ),
    2: (
        "A sponsored short address",
        "Bob keeps his first payment. The relay checks a 20-bit proof of work and funds two 1,188-byte ZKR1 actions. Vizor checks the directory privately and releases Bob’s 79-byte address at ten confirmations.",
        "unlock",
        "Registration|Accepted|Sent|Directory check|Short address",
    ),
    3: (
        "Pay a short address",
        "Alice uses one native P8 query at rank_index to verify Bob’s key through PKI PIR. A fresh ML-KEM ciphertext pads change. Bob finds and decrypts the incoming note through Discovery PIR.",
        "lookup",
        "Short address|Looking up|Verified|Review|Sent|Received",
    ),
    4: (
        "Three payments to Bob",
        "Alice reuses the saved key. Each payment has a different bilateral discovery tag and incurs no registry traffic. Bob finds all three credits privately.",
        "synced",
        "Review 1|Sent 1|Review 2|Sent 2|Review 3|Sent 3|Activity",
    ),
    5: (
        "A separate receiving address",
        "Alice derives a separate key and funds registration from her shielded balance. The transaction contains one ZKR1 action and one padding action. Bob pays the new address.",
        "register",
        "New address|Review fee|Registered|Short address|Review payment|Sent|Received",
    ),
    6: (
        "From gift card to wallet",
        "A new wallet redeems Alice’s gift card. The redemption moves the full value less the network fee into an independent wallet. A sponsor registers its fresh key in a separate transaction.",
        "claimed",
        "Create|Card ready|Review|Redeeming|Redeemed|Registration|Short address",
    ),
    7: (
        "Restore from a backup",
        "Eleven payments arrive after Morgan’s local wallet is deleted. Ten collide in one discovery row. The secret passphrase restores all notes across two spans with two P8 queries and one overflow fetch.",
        "history",
        "Backup|Deleted|First payment|Eleven payments|Restoring|Found|Activity",
    ),
    8: (
        "A payment changes during sync",
        "The two Ziggura nodes mine competing payments. Both map endpoints return HTTP 503 during replay. Sam’s balance excludes the pending credit. Vizor retries automatically as both publishers converge.",
        "rejoin",
        "Balance|Pending|Catching up|Confirmed",
    ),
    9: (
        "Vizor protects your payments",
        "Vizor ignores stale maps, a different key from a valid P8 lookup, corrupted row padding and a damaged hint MAC. A request missing its required payment key stops before broadcast.",
        "wrongKey",
        "Old data|Different key|Damaged reply|Missing key",
    ),
    10: (
        "Two recipients and the network fee",
        "ZIP 317 Rev 4 charges for the Ironwood payment, older address and shielded change. Each 1,120-byte delivery adds five actions to the base action. The sender pays 0.00018 TAZ for 18 actions.",
        "quote",
        "Review|Sent|Received",
    ),
}


def run(*args):
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, timeout=100).stdout


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def inspect_video(path):
    raw = run(
        "ffprobe",
        "-v",
        "error",
        "-show_entries",
        "stream=codec_name,codec_type,width,height,pix_fmt,nb_frames,duration,avg_frame_rate",
        "-of",
        "json",
        path,
    )
    (stream,) = json.loads(raw)["streams"]
    require(
        stream["codec_type"] == "video"
        and stream["codec_name"] == "h264"
        and stream["pix_fmt"] == "yuv420p",
        f"{path.name} codec",
    )
    require(
        (stream["width"], stream["height"], stream["avg_frame_rate"]) == (1620, 1080, "30/1"),
        f"{path.name} dimensions",
    )
    frames, duration = int(stream["nb_frames"]), float(stream["duration"])
    require(duration > 3 and abs(frames - duration * 30) < 1, f"{path.name} frame count")
    # Inspect top-level MP4 atoms, not substrings in encoded frame data.
    with path.open("rb") as stream:
        while True:
            header = stream.read(8)
            require(len(header) == 8, "moov atom missing")
            if header[4:] == b"moov":
                break
            require(header[4:] != b"mdat", f"{path.name} missing faststart")
            size = int.from_bytes(header[:4], "big")
            require(size >= 8, "invalid MP4 atom")
            stream.seek(size - 8, 1)
    decode = subprocess.run(
        [
            "ffmpeg",
            "-hide_banner",
            "-nostats",
            "-xerror",
            "-threads",
            "4",
            "-i",
            path,
            "-vf",
            f"blackdetect=d=0.03:pic_th=0.98:pix_th=0.06,{LOGO_FILTER}",
            "-f",
            "null",
            "-",
        ],
        stderr=subprocess.PIPE,
        check=True,
        timeout=100,
    )
    require(b"black_start:" not in decode.stderr, f"black frames in {path.name}")
    require(b"pblack:" not in decode.stderr, f"missing Vizor logo in {path.name}")
    require(
        re.search(rb"frame=\s*" + str(frames).encode() + rb"\s", decode.stderr),
        "incomplete video decode",
    )
    return {
        "file": path.name,
        "frames": frames,
        "seconds": round(duration, 3),
        "sha256": digest(path),
        "bytes": path.stat().st_size,
    }


def keyframe(video, image, event, until):
    # The screen stays visible at least three seconds. Capture after animation.
    run(
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-ss",
        str(event["time"] + 1.25),
        "-threads",
        "4",
        "-i",
        video,
        "-frames:v",
        "1",
        "-c:v",
        "libwebp",
        "-lossless",
        "1",
        "-pix_fmt",
        "bgra",
        image,
    )
    require(image.stat().st_size > 8000, f"empty still {image.name}")
    if event["stage"] in QR_STAGES:
        decoded = run("zbarimg", "--set", "qrcode.binary=1", "--raw", "--nodbus", "-q", image)
        require(decoded.endswith(b"\n"), f"undecodable poster {image.name}")
        return verify_code(video, event, decoded[:-1], until)


def measurements(number, events):
    """Public metrics from verified steps. Exclude wallet identifiers and raw inputs."""
    steps = {event["stage"]: event for event in events}
    last = events[-1]

    def amount(value):
        whole, fraction = divmod(value, 100_000_000)
        return f"{whole:,}.{fraction:08}".rstrip("0").rstrip(".") + " TAZ"

    match number:
        case 1:
            return {
                "Initial balance": amount(steps["request"]["balance"]),
                "Registry requests at paste": steps["paste"]["registryHttp"],
                "Spendable credit": amount(last["balance"]),
            }
        case 2:
            return {
                "Keys in batch": steps["batch"]["keys"],
                "Confirmations at lookup": steps["available"]["confirmations"],
                "Confirmations at QR unlock": last["confirmations"],
            }
        case 3:
            return {
                "PKI queries at first contact": steps["verified"]["registryRequests"],
                "Discovery queries": last["discoveryRequests"],
                "Received": amount(last["amount"]),
            }
        case 4:
            payments = events[1:-1:2]
            return {
                "Distinct tags": len({step["tag"] for step in payments}),
                "Registry requests": sum(step["registryHttp"] for step in payments),
                "Recurring credits": amount(last["amount"]),
            }
        case 5:
            return {
                "Registration fee": amount(steps["register"]["fee"]),
                "Padding actions": steps["register"]["padding"],
                "Received": amount(last["balance"]),
            }
        case 6:
            return {
                "Gift value": amount(steps["gift"]["amount"]),
                "Redemption fee": amount(steps["sweep"]["fee"]),
                "Permanent wallet credit": amount(steps["claimed"]["balance"]),
                "Keys in sponsored batch": steps["batch"]["keys"],
            }
        case 7:
            return {
                "Row entries": steps["burst"]["rowEntries"],
                "Overflow entries": steps["burst"]["overflowEntries"],
                "Notes restored": f"{last['notes']} of {last['expectedNotes']}",
                "Recovered balance": amount(last["balance"]),
            }
        case 8:
            return {
                "Last shared block": f"{steps['separate']['fork']:,}",
                "Registry and discovery": f"HTTP {steps['rejoin']['registry']}",
                "Orphaned payment": amount(steps["separate"]["pending"]),
                "Balance during replay": amount(steps["rejoin"]["balance"]),
                "Winning payment": amount(last["balance"]),
                "Publisher parity": "Byte-for-byte match" if last["parity"] else "Different",
            }
        case 9:
            return {
                "Checks passed": sum(step["rejected"] for step in events),
                "Wrong-key queries": steps["wrongKey"]["registryRequests"],
                "Unchanged balance": amount(steps["badHint"]["balance"]),
            }
        case 10:
            return {
                "Ironwood credit": amount(last["amount"]),
                "Older address credit": amount(steps["sendMixed"]["legacy"]),
                "Actions per output": steps["sendMixed"]["logical"]
                // steps["sendMixed"]["outputs"],
                "Logical actions": steps["sendMixed"]["logical"],
                "Fee paid": amount(steps["sendMixed"]["fee"]),
            }
        case _:
            raise ValueError("Unknown case")


def download_name(number, title, step=None):
    """Keep the original permalinks while saving with the presenter's labels."""
    slug = re.sub(r"[^a-z0-9]+", "-", title.lower()).strip("-")
    if step is None:
        return f"{number:02}-{slug}.mp4"
    return f"{number:02}-{step:02}-{slug}.webp"


def card(case):
    n = case["number"]
    title, summary, _, _ = CASES[n]
    thumbs = " ".join(
        f'<a class="thumb" href="{frame["file"]}" data-time="{frame["time"]:.3f}" '
        f'data-filename="{download_name(n, frame["label"], step)}" '
        f'target="_blank" rel="noopener">{escape(frame["label"])}</a>'
        for step, frame in enumerate(case["stills"], 1)
    )
    readings = "".join(
        f"<dt>{escape(label)}</dt><dd>{escape(str(value))}</dd>"
        for label, value in case["measurements"].items()
    )
    codes = ""
    for code in case["codes"]:
        animated = code["stage"] == "request"
        caption = "Reassembled request URI" if animated else "Short address text"
        timing = (
            f"{code['parts']} parts · {code['meanIntervalMs']:g} ms per part · "
            f"{code['cyclesVerified']} verified cycles · "
            if animated
            else "Still · "
        )
        codes += (
            f"<p>{timing}{code['framesChecked']} video frames checked in {code['secondsChecked']:.2f} s<br>"
            f"QR version {code['version']}-{code['level']} · {code['pitch']} px per module · "
            f"{code['pattern']} px pattern · {code['quietModules']}-module quiet zone</p>"
            f"<div>{caption} SHA-256<code>{code['sha256']}</code></div>"
        )
    return f"""
    <article class="card" id="flow-{n:02}" aria-labelledby="heading-{n:02}">
      <div class="card-head">
        <span class="badge">Pass</span>
        <span class="length">{case["seconds"]:.1f} s</span>
        <a class="direct" href="{case["file"]}" target="_blank" rel="noopener">Direct MP4 ↗</a>
        <a class="save" href="{case["file"]}" download="{download_name(n, title)}">Save MP4</a>
      </div>
      <h2 id="heading-{n:02}"><a href="#flow-{n:02}">{n:02}. {escape(title)}</a></h2>
      <p class="desc">{escape(summary)}</p>
      <video controls playsinline preload="none" width="1620" height="1080" aria-label="{escape(title)}"
          poster="{case["poster"]}">
        <source src="{case["file"]}" type="video/mp4">
        <a href="{case["file"]}">Download video</a>
      </video>
      <div class="thumbs" aria-label="Keyframes">{thumbs}</div>
      <details>
        <summary>Run details · block {case["height"]:,}</summary>
        <dl>{readings}</dl>
        {codes}
        <div>Block hash from both nodes<code>{case["block"]}</code></div>
        <div>MP4 SHA-256<code>{case["sha256"]}</code></div>
      </details>
    </article>"""


def render(source, dest):
    groups = verify(json.loads((source / "evidence.json").read_text()))
    dest.mkdir(mode=0o700, parents=True, exist_ok=False)
    (dest / "keyframes").mkdir()
    cases = []
    for number, events in groups.items():
        title, _, poster, names = CASES[number]
        video = source / (stem(number) + ".mp4")
        info = inspect_video(video)
        require(info["seconds"] > events[-1]["time"] + 2.45, f"{number} truncated end")
        shutil.copyfile(video, dest / video.name)
        stills = []
        codes = []
        stops = [e["time"] for e in events[1:]] + [info["frames"] / 30]
        for event, label, until in zip(events, names.split("|"), stops, strict=True):
            suffix = "" if event["stage"] == poster else "-" + event["stage"]
            name = f"keyframes/{stem(number)}{suffix}.webp"
            code = keyframe(video, dest / name, event, until)
            if code:
                codes.append(code)
            stills.append(
                {"file": name, "label": label, "time": event["time"], "sha256": digest(dest / name)}
            )
        require(
            len({frame["sha256"] for frame in stills}) == len(events),
            f"duplicate image in case {number}",
        )
        info.update(
            number=number,
            title=title,
            poster=f"keyframes/{stem(number)}.webp",
            stills=stills,
            codes=codes,
            height=events[-1]["tip"],
            block=events[-1]["tipHash"],
            measurements=measurements(number, events),
        )
        require((dest / info["poster"]).is_file(), "poster missing")
        cases.append(info)
        print(
            f"{number:02} PASS {info['seconds']:6.2f}s {info['frames']} frames, {len(stills)} verified stills",
            flush=True,
        )
    total = sum(item["seconds"] for item in cases)
    template = (HERE / "index.html.in").read_text()
    html = template.replace("{{cards}}", "".join(card(item) for item in cases))
    minutes, seconds = divmod(round(total), 60)
    html = html.replace("{{time}}", f"{minutes} min {seconds:02} s")
    html = html.replace("{{count}}", str(sum(len(item["stills"]) for item in cases)))
    html = html.replace("{{tip}}", f"{max(item['height'] for item in cases):,}")
    (dest / "index.html").write_text(html)
    for name in ("gallery.css", "gallery.js"):
        shutil.copyfile(HERE / name, dest / name)
    # Keep the source run, raw logs, control socket and wallet data out of the site.
    report = {
        "network": "Ziggura modern regtest",
        "activation": 256,
        "variant": 2,
        "video": "H.264 / yuv420p / 1620x1080 / 30 fps / faststart",
        "cases": cases,
    }
    (dest / "verification.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="completed run.sh output")
    parser.add_argument("destination", type=Path, help="new directory for static assets")
    args = parser.parse_args()
    render(args.source, args.destination)
