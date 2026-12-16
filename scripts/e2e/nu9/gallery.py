"""Verify one recording run and build a public directory from approved files only."""

import argparse
import hashlib
import json
import re
import shutil
import subprocess
from html import escape
from pathlib import Path

from evidence import LOGO_FILTER, QR_STAGES, check_qr, require, stem, verify

HERE = Path(__file__).resolve().parent
# Each tuple gives the heading, purpose, poster stage and ordered still labels.
CASES = {
    1: (
        "First payment with zero ZEC",
        "A new wallet shares its full ML-KEM-768 public key in a req-pqek URI. The sender pastes it, checks the 32-byte KeyDigest and pays without a registry lookup. The recipient spends this note in case 05.",
        "request",
        "Full-key QR|Verify request|Payment|Receipt",
    ),
    2: (
        "Sponsored registration and a 79-byte address",
        "Two wallets solve the relay’s 20-bit proof of work. The relay pays for two 1,188-byte ZKR1 actions. The wallet checks publication at depth two and unlocks its everyday QR at ten confirmations.",
        "unlock",
        "New wallet|Relay|Batch|P8 check|Short QR",
    ),
    3: (
        "First contact through PKI PIR",
        "The sender uses rank_index for one native P8 query and checks the key digest. A fresh throwaway ML-KEM ciphertext pads change. The recipient finds and decrypts the note through Discovery PIR.",
        "lookup",
        "Short QR|Key lookup|Payment|Discovery",
    ),
    4: (
        "Three payments on a private channel",
        "The sender reuses the verified key with zero registry HTTP requests. Counters 0, 1 and 2 produce distinct tags. The recipient finds the three payments and reconciles the balance.",
        "third",
        "Cached key|Tag 0|Tag 1|Tag 2|History",
    ),
    5: (
        "Self-funded diversified address",
        "The wallet derives an independent key at address index 1. Its shielded registration pays for one ZKR1 action and one non-registration pad. A second wallet pays the new address.",
        "register",
        "New key|Registration|Short QR|Lookup|Payment|Receipt",
    ),
    6: (
        "From a bearer gift to an independent wallet",
        "Vizor creates and parses a gift link in memory. The claimant sweeps the full note less the fee into a new wallet. After ten confirmations the relay registers the new key in a separate transaction.",
        "sweep",
        "Review|Gift|Open|Sweep|Receipt|Relay|Batch|Short QR",
    ),
    7: (
        "Seed recovery across two discovery spans",
        "The recipient removes its local database before two offline transactions. A ten-output burst fills a seven-entry row. Restoring the mnemonic recovers all 11 notes through two P8 queries and one overflow fetch.",
        "history",
        "Backup|Remove|First span|Overflow|Restore|History",
    ),
    8: (
        "Fork, retry and publisher convergence",
        "The two Ziggura nodes mine competing payments. Both map endpoints return HTTP 503 during replay. The wallet keeps the unsettled credit out of the balance and then accepts only the winning payment.",
        "rejoin",
        "Initial state|Fork|HTTP 503|Parity",
    ),
    9: (
        "Reject stale maps, wrong keys and corrupt hints",
        "Vizor checks both stale maps, a different key from a valid P8 lookup, corrupted row padding and a damaged hint MAC. Removing the required payment key stops the send before broadcast.",
        "badHint",
        "Stale maps|KeyDigest|Row and MAC|Downgrade",
    ),
    10: (
        "Mixed outputs and ZIP 317 Rev 4 fees",
        "A post-quantum payment, a legacy output and shielded change each carry 1,120 delivery bytes. Each costs one base action plus five delivery actions. The mined fee is 18,000 zatoshi.",
        "quote",
        "Recipient|Fee calculation|Three outputs|Receipt",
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


def keyframe(video, image, event):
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
        require(
            decoded.endswith(b"\n")
            and hashlib.sha256(decoded[:-1]).hexdigest() == event["qrSha256"],
            f"QR payload mismatch in {image.name}",
        )
        check_qr(decoded[:-1], event)


def measurements(number, events):
    """Public metrics from verified steps. Exclude wallet identifiers and raw inputs."""
    steps = {event["stage"]: event for event in events}
    last = events[-1]

    def amount(value):
        return f"{value:,} zat"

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
                "PKI queries at first contact": steps["lookup"]["registryRequests"],
                "Discovery queries": last["discoveryRequests"],
                "Received": amount(last["balance"]),
            }
        case 4:
            payments = events[1:-1]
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
                "Sweep fee": amount(steps["sweep"]["fee"]),
                "Permanent wallet credit": amount(steps["claimed"]["balance"]),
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
                "Last shared block": steps["separate"]["fork"],
                "Orphaned payment": amount(steps["separate"]["pending"]),
                "Balance during replay": amount(steps["rejoin"]["balance"]),
                "Winning payment": amount(last["balance"]),
            }
        case 9:
            return {
                "Rejected steps": sum(step["rejected"] for step in events),
                "Wrong-key queries": steps["wrongKey"]["registryRequests"],
                "Unchanged balance": amount(steps["badHint"]["balance"]),
            }
        case 10:
            return {
                "Post-quantum credit": amount(last["balance"]),
                "Legacy credit": amount(last["legacy"]),
                "Logical actions": steps["sendMixed"]["logical"],
                "Fee paid": amount(last["fee"]),
            }
        case _:
            raise ValueError("Unknown case")


def card(case):
    n = case["number"]
    title, summary, _, _ = CASES[n]
    thumbs = " ".join(
        f'<a class="thumb" href="{frame["file"]}" data-time="{frame["time"]:.3f}" '
        f'target="_blank" rel="noopener">{escape(frame["label"])}</a>'
        for frame in case["stills"]
    )
    readings = "".join(
        f"<dt>{escape(label)}</dt><dd>{escape(str(value))}</dd>"
        for label, value in case["measurements"].items()
    )
    return f"""
    <article class="card" id="flow-{n:02}" aria-labelledby="heading-{n:02}">
      <div class="card-head">
        <span class="badge">Pass</span>
        <span class="length">{case["seconds"]:.1f} s</span>
        <a class="direct" href="{case["file"]}" target="_blank" rel="noopener">Direct MP4 ↗</a>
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
        for event, label in zip(events, names.split("|"), strict=True):
            suffix = "" if event["stage"] == poster else "-" + event["stage"]
            name = f"keyframes/{stem(number)}{suffix}.webp"
            keyframe(video, dest / name, event)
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
