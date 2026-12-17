"""Drive the real desktop wallet on a dedicated Xvfb display. Never record the host desktop."""

import argparse
import hashlib
import json
import os
import queue
import signal
import subprocess
import threading
import time
from contextlib import ExitStack
from pathlib import Path

from evidence import LOGO_FILTER, QR_STAGES, STAGES, check_qr, stem, verify
from qr_video import FPS
from share_probe import install_share_probe
from stack import live, stop

ROOT = Path(__file__).resolve().parents[3]
BUNDLE = ROOT / "build/linux/x64/profile/bundle"


def capture(loglevel="error"):
    return [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        loglevel,
        "-y",
        "-f",
        "x11grab",
        "-draw_mouse",
        "0",
        "-framerate",
        str(FPS),
        "-video_size",
        "1620x1080",
        "-i",
        os.environ["DISPLAY"] + "+0,0",
    ]


def wait_for_assets():
    # endOfFrame can precede the asynchronous SVG paint, especially during
    # a cold build. Check the actual X11 surface before starting the timer.
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        probe = subprocess.run(
            capture("info") + ["-vf", LOGO_FILTER, "-frames:v", "1", "-f", "null", "-"],
            stdin=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=5,
            check=True,
        )
        if b"pblack:" not in probe.stderr:
            return
        time.sleep(0.1)
    raise RuntimeError("Vizor logo did not render on the Xvfb display")


def begin(path):
    # X11 can miss a sampling tick while another process is busy. Keep the
    # wall-clock timestamps and hold the last frame for that tick. The QR
    # verifier checks for missing parts and long holds in the actual movie.
    return subprocess.Popen(
        capture()
        + [
            "-r:v",
            str(FPS),
            "-fps_mode:v",
            "cfr",
            "-c:v",
            "libx264",
            "-threads",
            "6",
            "-crf",
            "14",
            "-preset",
            "veryfast",
            "-pix_fmt",
            "yuv420p",
            "-movflags",
            "+faststart",
            str(path),
        ],
        stdin=subprocess.PIPE,
    )


def end(process):
    process.stdin.write(b"q\n")
    process.stdin.close()
    if process.wait(timeout=45):
        raise RuntimeError("ffmpeg failed")


def park_pointer():
    position = subprocess.check_output(
        ["xdotool", "mousemove", "1", "1", "getmouselocation", "--shell"], timeout=5
    )
    if not {b"X=1", b"Y=1"}.issubset(position.splitlines()):
        raise RuntimeError("pointer did not leave the wallet")


def click(point):
    x, y = point
    if not (0 < x < 1620 and 0 < y < 1080):
        raise ValueError(f"control clipped at {point}")
    # Release the pointer outside the wallet immediately after each action.
    # Hiding the pointer in ffmpeg alone still leaves Flutter's hover state.
    subprocess.run(
        [
            "xdotool",
            "mousemove",
            str(x),
            str(y),
            "mousedown",
            "1",
            "mouseup",
            "1",
            "mousemove",
            "1",
            "1",
        ],
        check=True,
        timeout=5,
    )


def check_clipboard(event):
    """Read back public QR text on the disposable X display. Never read a gift."""
    if event["stage"] not in QR_STAGES:
        return
    data = subprocess.check_output(
        ["xclip", "-selection", "clipboard", "-out", "-target", "UTF8_STRING"], timeout=5
    )
    check_qr(data, event)
    if hashlib.sha256(data).hexdigest() != event["qrSha256"]:
        raise ValueError("clipboard and displayed address differ")
    event["clipboardVerified"] = True


def copy_and_check(event, events):
    click(event["copy"])
    if events.get(timeout=10) != "NU9_COPIED " + event["stage"]:
        raise RuntimeError("wallet did not confirm the copy")
    check_clipboard(event)
    event["copied"] = True


def share_and_check(event, receipt):
    """Verify a new local Share handoff against the QR and clipboard digest."""
    if (
        event["stage"] not in QR_STAGES
        or event["stage"] not in STAGES.get(event["case"], "").split()
        or event.get("clipboardVerified") is not True
    ):
        raise ValueError("only a verified public request or address can be shared")
    if receipt.exists():
        raise RuntimeError("unexpected previous Share receipt")
    click(event["share"])
    deadline = time.monotonic() + 10
    while not receipt.exists():
        if time.monotonic() >= deadline:
            raise RuntimeError("no local Share receipt")
        time.sleep(0.03)
    if receipt.read_text() != event["qrSha256"]:
        raise ValueError("Share and displayed QR differ")
    receipt.unlink()
    event["shareVerified"] = True


def snapshot(path):
    subprocess.run(capture() + ["-frames:v", "1", str(path)], check=True, timeout=10)


def check_details(event, events, image=None):
    """The control can move as the receipt scrolls. Use its rendered position."""
    point = event["details"]
    for opened in (True, False):
        click(point)
        change = events.get(timeout=10)
        if not isinstance(change, dict) or change.get("open") is not opened:
            raise RuntimeError("wrong disclosure state")
        point = change["control"]
        if not opened and point != event["details"]:
            raise RuntimeError("receipt did not return to its original position")
        if image is not None:
            time.sleep(0.35)
            snapshot(image.with_name(("open-" if opened else "closed-") + image.name))
        else:
            time.sleep(3.8 if opened else 1.0)
    if event["stage"] == "wrongKey":
        event["detailsChecked"] = True


def prepare_camera(event, events):
    """Check clipboard support and warm the first animated toast before filming.

    On a cold Xvfb software renderer the first fade can block presentation
    for several hundred milliseconds. Exercise only the public request and
    discard this probe. The recorded copy must pass the same checks again.
    """
    if event["stage"] != "request":
        raise RuntimeError("expected the public request first")
    copy_and_check(event.copy(), events)
    park_pointer()
    time.sleep(3.2)  # let the initial toast enter, rest and leave


def dwell(stage):
    if stage == "request":
        return 7.2  # two entire 13-part cycles plus decoder/recording margin
    if stage in (
        "short",
        "unlock",
        "history",
        "retry",
        "sendMixed",
        "quote",
        "stale",
        "wrongKey",
        "badHint",
        "downgrade",
        "newKey",
        "claimed",
    ):
        return 4.3
    return 3.3


def drive(services, args, folder, resources):
    if not os.environ.get("XAUTHORITY", "").startswith("/tmp/xvfb-run."):
        raise RuntimeError("must run in an isolated xvfb-run session")
    park_pointer()
    env = dict(
        os.environ, VIZOR_NU9_SOCKET=str(services.socket), TMPDIR=str(services.socket.parent)
    )
    env["XDG_CACHE_HOME"] = str(services.socket.parent / "XDG_CACHE_HOME")
    receipt = install_share_probe(env)
    app = subprocess.Popen(
        [BUNDLE / "vizor"],
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        bufsize=1,
    )
    resources.callback(stop, app)
    events = queue.Queue()

    def collect():
        for line in app.stdout:
            if line.startswith("NU9_FRAME "):
                events.put(json.loads(line.removeprefix("NU9_FRAME ")))
            elif line.startswith("NU9_COPIED "):
                events.put(line.strip())
            elif line.startswith("NU9_FEE "):
                events.put(json.loads(line.removeprefix("NU9_FEE ")))
            elif line.startswith("NU9_DETAILS "):
                events.put(json.loads(line.removeprefix("NU9_DETAILS ")))
            elif line.startswith("NU9_DONE"):
                events.put(None)
            else:
                print(line.strip(), flush=True)
                if (
                    "NU9_FAILED" in line
                    or "EXCEPTION CAUGHT" in line
                    or "Unhandled Exception" in line
                    # The Linux single-instance guard can open a blocking
                    # dialog before Flutter starts. Leave its owner alone.
                    or "is already running in another session." in line
                    or "could not safely open wallet storage." in line
                ):
                    events.put(False)
        events.put(False)

    threading.Thread(target=collect, daemon=True).start()
    frames = []
    video = None
    recording = not args.inspect
    while True:
        event = events.get(timeout=190)
        if event is False:
            raise RuntimeError("desktop wallet failed")
        if event is None:
            break
        case, index = event["case"], event["step"]
        park_pointer()
        event["pointerParked"] = True
        print("Verified", case, index + 1, event["stage"], "tip", event["tip"], flush=True)
        if index == 0:
            time.sleep(1.05)
            if not frames:
                wait_for_assets()
                if recording:
                    prepare_camera(event, events)
            if recording:
                video = begin(folder / (stem(case) + ".mp4"))
                resources.callback(stop, video)
            start = time.monotonic()
        else:
            time.sleep(0.45)
        event["time"] = round(time.monotonic() - start, 3) if index else 0
        frames.append(event)
        image = folder / f"{case:02d}-{index + 1:02d}-{event['stage']}.png"
        if args.inspect:
            snapshot(image)
        elif "action" in event:
            time.sleep(dwell(event["stage"]))
        if "copy" in event:
            copy_and_check(event, events)
            if "share" in event:
                time.sleep(3.2 if recording else 0.35)
                share_and_check(event, receipt)
                time.sleep(2.2 if recording else 0.5)
                if args.inspect:
                    snapshot(image.with_name("share-" + image.name))
            else:
                time.sleep(1.9 if recording else 0.25)
        if "details" in event and (args.inspect or event["stage"] == "wrongKey"):
            check_details(event, events, image if args.inspect else None)
        if "feeInfo" in event:
            click(event["feeInfo"])
            action = events.get(timeout=10)
            if not isinstance(action, list):
                raise RuntimeError("fee breakdown did not open")
            event["action"] = action
            event["feeOpened"] = True
            time.sleep(3.2 if recording else 0.25)
            if args.inspect:
                snapshot(image.with_name("open-" + image.name))
        if recording and event["last"]:
            end(video)
            video = None
        (folder / "evidence.json").write_text(json.dumps(frames, indent=2) + "\n")
        if "action" in event:
            click(event["action"])
    verify(frames)
    if video is not None:
        raise RuntimeError("incomplete run")
    if app.wait(timeout=20):
        raise RuntimeError("Vizor exited abnormally")
    print(f"PASS: {len(frames)} verified wallet states across all ten cases")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ziggura", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument(
        "--inspect", action="store_true", help="capture every state as a PNG instead of recording"
    )
    args = parser.parse_args()
    args.output.mkdir(mode=0o700, parents=True, exist_ok=False)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    with (
        live(args.ziggura.resolve(), BUNDLE / "libexec/vizor-nu9") as services,
        ExitStack() as resources,
    ):
        drive(services, args, args.output, resources)


if __name__ == "__main__":
    main()
