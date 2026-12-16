"""Drive the real desktop wallet on a dedicated Xvfb display. Never record the host desktop."""

import argparse
import json
import os
import queue
import signal
import subprocess
import threading
import time
from contextlib import ExitStack
from pathlib import Path

from evidence import LOGO_FILTER, stem, verify
from stack import live, stop

ROOT = Path(__file__).resolve().parents[3]
BUNDLE = ROOT / "build/linux/x64/debug/bundle"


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
        "30",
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
    return subprocess.Popen(
        capture()
        + [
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


def drive(services, args, folder, resources):
    if not os.environ.get("XAUTHORITY", "").startswith("/tmp/xvfb-run."):
        raise RuntimeError("must run in an isolated xvfb-run session")
    env = dict(
        os.environ, VIZOR_NU9_SOCKET=str(services.socket), TMPDIR=str(services.socket.parent)
    )
    for var in ["XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME"]:
        env[var] = str(services.socket.parent / var)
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
            elif line.startswith("NU9_DONE"):
                events.put(None)
            else:
                print(line.strip(), flush=True)
                if (
                    "NU9_FAILED" in line
                    or "EXCEPTION CAUGHT" in line
                    or "Unhandled Exception" in line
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
        print("Verified", case, index, event["stage"], "tip", event["tip"], flush=True)
        if index == 0:
            time.sleep(1.05)
            if not frames:
                wait_for_assets()
            if recording:
                video = begin(folder / (stem(case) + ".mp4"))
                resources.callback(stop, video)
            start = time.monotonic()
        else:
            time.sleep(0.85 if args.inspect else 0.55)
        event["time"] = round(time.monotonic() - start, 3)
        frames.append(event)
        if args.inspect:
            image = folder / f"{case:02d}-{index:02d}-{event['stage']}.png"
            subprocess.run(capture() + ["-frames:v", "1", str(image)], check=True, timeout=10)
        else:
            time.sleep(
                4
                if event["stage"]
                in (
                    "request",
                    "short",
                    "unlock",
                    "quote",
                    "rejoin",
                    "history",
                    "sendMixed",
                    "retry",
                )
                else 3.1
            )
            if event["last"]:
                end(video)
                video = None
        (folder / "evidence.json").write_text(json.dumps(frames, indent=2) + "\n")
        subprocess.run(["xdotool", "mousemove", "1044", "993", "click", "1"], check=True)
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
