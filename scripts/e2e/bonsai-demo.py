#!/usr/bin/env python3
"""Records a Bonsai demo run and writes its video and summary.

lib-bonsai.sh runs this when BONSAI_DEMO=1:

  record  waits for Flutter to finish building the app, then records the main
          screen with ffmpeg, or with --simulator that iOS simulator's display,
          until the stop file appears.
  finish  crops the recording to the app window from the test's first step to
          just after its last, puts a title card with the test's name in
          front, checks and screenshots each transaction on the block
          explorer, adds those screenshots to the end of the video, and writes
          summary.md and summary.json.
  page    builds the demo status page from integration_test/bonsai/demos.json,
          properties.json and the latest demo run of each case on each platform
          and account type, plus the latest Ledger and Keystone property results
          under --hardware: copies the page from scripts/e2e/demo-status/ and
          writes its status.json, videos and thumbnails.

The test reports steps, window bounds and transactions as `[e2e-demo] {json}`
lines in flutter.log (see integration_test/support/e2e_demo.dart). Recording
the screen needs macOS Screen Recording permission for the app that runs the
script.
"""

import argparse
import html
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

EXPLORERS = {"devnet": "https://pqnet.zecblock.com"}
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
# macOS prints the first, an iOS simulator build the second.
BUILT_MARKER = re.compile(r"^(✓ Built .*\.app|Xcode build done)", re.M)
DEMO_LINE = re.compile(r"\[e2e-demo\] (\{.*\})\s*$")
SLIDE_SECONDS = 5
TITLE_SECONDS = 3
# How long the video keeps showing the app after the last step's caption.
TAIL_SECONDS = 4
# An issue link starts this far before its caption, so the issue is on screen
# as the video plays into it rather than a moment before it moves on.
ISSUE_LEAD_SECONDS = 2


def log(message: str) -> None:
    print(f"[bonsai-demo] {message}", flush=True)


def screen_device(ffmpeg: str) -> str:
    """Returns the avfoundation index of the first screen capture device."""
    listing = subprocess.run(
        [ffmpeg, "-hide_banner", "-f", "avfoundation", "-list_devices", "true", "-i", ""],
        capture_output=True,
        text=True,
        timeout=30,
    ).stderr
    match = re.search(r"\[(\d+)\] Capture screen 0", listing)
    if not match:
        raise SystemExit(f"no screen capture device in ffmpeg's list:\n{listing}")
    return match.group(1)


def cmd_record(args: argparse.Namespace) -> int:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg and not args.simulator:
        raise SystemExit("ffmpeg is not installed; run `brew install ffmpeg`")
    stop = Path(args.stop_file)
    flutter_log = Path(args.flutter_log)
    # Recording starts once the app is built, so the video skips the build.
    deadline = time.time() + args.build_timeout
    while not stop.exists():
        if flutter_log.exists() and BUILT_MARKER.search(flutter_log.read_text(errors="replace")):
            break
        if time.time() > deadline:
            log("Flutter did not finish building; recording anyway")
            break
        time.sleep(0.5)
    if stop.exists():
        return 0
    out = Path(args.out)
    if args.simulator:
        # Records the simulator's own display, which needs no Screen Recording
        # permission or unlocked screen.
        cmd = ["xcrun", "simctl", "io", args.simulator, "recordVideo",
               "--codec=h264", "--force", str(out)]
    else:
        cmd = [
            ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "warning", "-y",
            "-f", "avfoundation", "-capture_cursor", "0", "-framerate", "30",
            "-i", f"{screen_device(ffmpeg)}:none",
            "-c:v", "h264_videotoolbox", "-b:v", "16M", "-pix_fmt", "yuv420p",
            str(out),
        ]
    started = time.time()
    proc = subprocess.Popen(cmd, stderr=open(out.with_suffix(".ffmpeg.log"), "w"))
    out.with_suffix(".json").write_text(json.dumps({"start": started, "pid": proc.pid}))
    log(f"recording screen to {out}")
    while proc.poll() is None and not stop.exists():
        time.sleep(0.5)
    if proc.poll() is None:
        # SIGINT makes ffmpeg and simctl finish the MP4 cleanly.
        proc.send_signal(signal.SIGINT)
        try:
            proc.wait(timeout=60)
        except subprocess.TimeoutExpired:
            proc.kill()
    log(f"recording stopped, recorder exited {proc.returncode}")
    return 0


def demo_events(flutter_log: Path) -> list:
    events = []
    for line in flutter_log.read_text(errors="replace").splitlines():
        match = DEMO_LINE.search(line)
        if match:
            events.append(json.loads(match.group(1)))
    return events


def demo_moments(log_dir: Path, steps: list) -> list:
    """Each step and detail caption of a run as (text, seconds into its video),
    from the run's flutter.log and its summary `steps`. A detail plays in the
    same kept span as its step, so it sits at the step's time plus the gap
    between the two events."""
    log = log_dir / "flutter.log"
    if not log.exists():
        return []
    moments = []
    summary_steps = iter(steps)
    base = None
    for event in demo_events(log):
        if event["event"] == "step":
            at = next(summary_steps, {}).get("at")
            base = (event["t"], at) if at is not None else None
            if base:
                moments.append((event["caption"], at))
        elif event["event"] == "detail" and base:
            moments.append((event["detail"], base[1] + (event["t"] - base[0]) / 1000))
    return moments


def properties(results: Path) -> list:
    if not results.exists():
        return []
    return [json.loads(line) for line in results.read_text().splitlines() if line.strip()]


def chrome(*args: str, timeout: int = 90) -> str:
    with tempfile.TemporaryDirectory() as profile:
        return subprocess.run(
            [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
             f"--user-data-dir={profile}", *args],
            capture_output=True, text=True, timeout=timeout,
        ).stdout


def check_page(url: str, must_show: str, timeout: float) -> bool:
    """Waits until the rendered page at `url` shows `must_show`."""
    deadline = time.time() + timeout
    while True:
        try:
            with urllib.request.urlopen(url, timeout=30) as response:
                ok = response.status == 200
        except Exception as error:  # noqa: BLE001 - any failure means not loaded yet
            log(f"{url}: {error}")
            ok = False
        if ok:
            dom = chrome("--virtual-time-budget=15000", "--dump-dom", url)
            if must_show in dom and "CONFIRMED" in dom.upper():
                return True
        if time.time() > deadline:
            return False
        time.sleep(10)


def screenshot(url: str, out: Path, size: tuple = (1280, 900)) -> None:
    width, height = size
    chrome(f"--window-size={width},{height}", "--virtual-time-budget=15000",
           f"--screenshot={out}", url)


def slide(title: str, subtitle: str, shot, out: Path, size: tuple) -> None:
    """Renders a card with `title` and `subtitle`, and `shot` under them if
    given, at the video's frame size."""
    page = out.with_suffix(".html")
    width, height = size
    page.write_text(f"""<!doctype html><meta charset="utf-8">
<style>
body {{ margin:0; width:{width}px; height:{height}px; background:#0b0d10; color:#fff;
  font-family:-apple-system,Helvetica,sans-serif; display:flex; flex-direction:column;
  align-items:center; {'' if shot else 'justify-content:center;'} }}
h1 {{ max-width:90%; text-align:center; font-size:{height // (24 if shot else 14)}px; margin:{height // 40}px 0 {height // 120}px; }}
p {{ max-width:90%; text-align:center; overflow-wrap:anywhere; font-size:{height // 48}px;
  color:#f4b728; margin:0 0 {height // 60}px; }}
img {{ flex:1; min-height:0; max-width:94%; object-fit:contain; border:2px solid #333; }}
</style>
<h1>{html.escape(title)}</h1><p>{html.escape(subtitle)}</p>
{f'<img src="{shot.name}">' if shot else ''}""")
    chrome(f"--window-size={width},{height}", f"--screenshot={out}", page.as_uri())


def ffprobe_size(video: Path) -> tuple:
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height", "-of", "csv=p=0", str(video)],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    width, height = out.split(",")[:2]
    return int(width), int(height)


def make_video(raw: Path, start: float, steps: list, cards: list, out: Path,
               trim_end: bool) -> float:
    """Crops `raw` to the app window from the first step on and joins it with
    `cards`: (image, seconds) pairs, where None stands for the recording. With
    `trim_end` the recording stops just after the last step; a failed run keeps
    the rest, which shows the failure. When a later test in the file restarts
    the step count, the relaunch between the two tests is cut out.

    Returns the kept spans of `raw` as (start, end) seconds, end None meaning
    the end of the recording.
    """
    last = steps[-1]
    x, y, w, h = last["window"]
    scale = last["devicePixelRatio"]
    raw_w, raw_h = ffprobe_size(raw)
    # Even pixel bounds inside the frame, as the H.264 encoder needs.
    cx, cy = max(0, int(x * scale)) // 2 * 2, max(0, int(y * scale)) // 2 * 2
    cw = min(int(w * scale), raw_w - cx) // 2 * 2
    ch = min(int(h * scale), raw_h - cy) // 2 * 2
    at = [s["t"] / 1000 - start for s in steps]
    spans = [[max(0.0, at[0] - 1.0), None]]
    for i in range(1, len(steps)):
        if steps[i]["n"] <= steps[i - 1]["n"]:
            spans[-1][1] = at[i - 1] + TAIL_SECONDS
            spans.append([max(spans[-1][1], at[i] - 1.0), None])
    if trim_end:
        spans[-1][1] = at[-1] + TAIL_SECONDS
    out_h = min(ch, 1080)
    out_w = int(cw * out_h / ch) // 2 * 2
    with tempfile.TemporaryDirectory() as tmp:
        body = []
        for index, (begin, end) in enumerate(spans):
            clip = Path(tmp) / f"body{index}.mp4"
            subprocess.run(
                ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{begin:.2f}",
                 "-i", str(raw), *(["-t", f"{end - begin:.2f}"] if end else []),
                 "-vf", f"crop={cw}:{ch}:{cx}:{cy},scale={out_w}:{out_h}",
                 "-r", "30", "-c:v", "libx264", "-preset", "medium", "-crf", "20",
                 "-pix_fmt", "yuv420p", str(clip)],
                check=True,
            )
            body.append(clip)
        parts = []
        for index, (image, seconds) in enumerate(cards):
            if image is None:
                parts += body
                continue
            clip = Path(tmp) / f"card{index}.mp4"
            subprocess.run(
                ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-loop", "1",
                 "-t", str(seconds), "-i", str(image),
                 "-vf", f"scale={out_w}:{out_h}:force_original_aspect_ratio=decrease,"
                        f"pad={out_w}:{out_h}:(ow-iw)/2:(oh-ih)/2:color=0x0b0d10",
                 "-r", "30", "-c:v", "libx264", "-preset", "medium", "-crf", "20",
                 "-pix_fmt", "yuv420p", str(clip)],
                check=True,
            )
            parts.append(clip)
        listing = Path(tmp) / "parts.txt"
        listing.write_text("".join(f"file '{part}'\n" for part in parts))
        subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "concat",
             "-safe", "0", "-i", str(listing), "-c", "copy", "-movflags", "+faststart",
             str(out)],
            check=True,
        )
    return [tuple(span) for span in spans]


def video_time(t: float, spans: list) -> float:
    """Maps `t`, seconds into the raw recording, to seconds into the recording
    part of the video made from `spans` (see `make_video`)."""
    kept = 0.0
    for begin, end in spans:
        if end is None or t < end:
            return kept + max(0.0, t - begin)
        kept += end - begin
    return kept


def cmd_finish(args: argparse.Namespace) -> int:
    log_dir = Path(args.log_dir)
    events = demo_events(log_dir / "flutter.log")
    steps = [e for e in events if e["event"] == "step"]
    test_name = next((e["name"] for e in events if e["event"] == "test"), args.scenario)
    proofs = [e for e in events if e["event"] == "proof"]
    props = properties(Path(args.results))
    explorer = os.environ.get("BONSAI_EXPLORER_URL", EXPLORERS.get(args.profile, ""))
    explorer = explorer.rstrip("/")

    proof_dir = log_dir / "explorer"
    proof_dir.mkdir(exist_ok=True)
    # A phone recording is portrait, so its explorer slides use the phone layout.
    portrait = bool(steps) and steps[-1]["window"][3] > steps[-1]["window"][2]
    shot_size = (430, 932) if portrait else (1280, 900)
    links = []
    for index, proof in enumerate(proofs, 1):
        link = dict(proof)
        if explorer:
            link["txUrl"] = f"{explorer}/tx/{proof['txid']}"
            if proof.get("height") is not None:
                link["blockUrl"] = f"{explorer}/block/{proof['height']}"
            link["loads"] = check_page(link["txUrl"], proof["txid"], args.explorer_timeout)
            shot = proof_dir / f"{index:02d}-tx-{proof['txid'][:12]}.png"
            screenshot(link["txUrl"], shot, shot_size)
            link["screenshot"] = str(shot.relative_to(log_dir))
            if "blockUrl" in link:
                block_shot = proof_dir / f"{index:02d}-block-{proof['height']}.png"
                screenshot(link["blockUrl"], block_shot, shot_size)
                link["blockScreenshot"] = str(block_shot.relative_to(log_dir))
            log(f"{link['txUrl']} loads={link['loads']}")
        links.append(link)

    passed = args.exit_status == 0 and all(p.get("status") == "pass" for p in props)
    raw = Path(args.raw)
    video = None
    start = 0.0
    spans = []
    if raw.exists() and steps:
        start = json.loads(raw.with_suffix(".json").read_text())["start"]
        size_probe = steps[-1]
        ch = min(int(size_probe["window"][3] * size_probe["devicePixelRatio"]), 1080) // 2 * 2
        cw = int(size_probe["window"][2] * ch / size_probe["window"][3]) // 2 * 2
        title = proof_dir / "00-title.png"
        slide(test_name[:1].upper() + test_name[1:], f"Vizor Bonsai demo on {args.profile}",
              None, title, (cw, ch))
        cards = [(title, TITLE_SECONDS), (None, 0)]
        if links and explorer:
            for index, link in enumerate(links, 1):
                card = proof_dir / f"{index:02d}-slide.png"
                slide(f"On chain: {link['label']}", link["txUrl"],
                      log_dir / link["screenshot"], card, (cw, ch))
                cards.append((card, SLIDE_SECONDS))
        video = log_dir / f"{args.scenario}-demo.mp4"
        spans = make_video(raw, start, steps, cards, video, trim_end=passed)
        if not args.keep_raw:
            raw.unlink()
        log(f"video {video}")
    elif not steps:
        log("flutter.log has no demo steps; was the app built with VIZOR_E2E_DEMO?")

    summary = {
        "scenario": args.scenario,
        "profile": args.profile,
        "platform": args.platform,
        "result": "pass" if passed else "fail",
        "testExitStatus": args.exit_status,
        # The checkout the run built, so a status page can link the exact code.
        "commit": subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True,
                                 text=True, cwd=ROOT).stdout.strip() or None,
        "dirty": bool(subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"],
                                     capture_output=True, text=True, cwd=ROOT).stdout.strip()),
        "recordedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "video": str(video.relative_to(log_dir)) if video else None,
        "steps": [
            {"n": s["n"], "caption": s["caption"],
             "at": TITLE_SECONDS + video_time(s["t"] / 1000 - start, spans) if video else None}
            for s in steps
        ],
        "properties": [{"id": p.get("property"), "status": p.get("status")} for p in props],
        "onChain": links,
    }
    (log_dir / "summary.json").write_text(json.dumps(summary, indent=1) + "\n")

    lines = [
        f"# Bonsai demo: {args.scenario} on {args.profile}",
        "",
        f"Result: **{summary['result']}** (test exit {args.exit_status})",
    ]
    if video:
        lines.append(f"Video: `{summary['video']}`")
    lines += ["", "## Steps", ""]
    for step in summary["steps"]:
        at = step["at"]
        stamp = f"{int(at // 60)}:{int(at % 60):02d} " if at is not None else ""
        lines.append(f"- {stamp}{step['caption']}")
    lines += ["", "## On chain", ""]
    if not links:
        lines.append("No transactions recorded.")
    elif not explorer:
        lines.append(f"{args.profile} run, no explorer: txids only.")
    for link in links:
        where = link.get("txUrl", link["txid"])
        state = "" if "loads" not in link else (
            " (checked: loads and shows confirmed)" if link["loads"] else " (**did not load**)")
        lines.append(f"- {link['label']}: {where}{state}")
        if link.get("blockUrl"):
            lines.append(f"  - block {link['height']}: {link['blockUrl']}")
        if link.get("screenshot"):
            lines.append(f"  - screenshot: `{link['screenshot']}`")
    lines += ["", "## Properties", ""]
    lines += [f"- {p['id']}: {p['status']}" for p in summary["properties"]] or ["None recorded."]
    (log_dir / "summary.md").write_text("\n".join(lines) + "\n")
    print((log_dir / "summary.md").read_text())
    return 0


def run_time(summary: dict, log_dir: Path) -> str:
    """When a demo run was recorded: its summary's time, else the log's mtime."""
    return summary.get("recordedAt") or time.strftime(
        "%Y-%m-%dT%H:%M:%SZ", time.gmtime((log_dir / "summary.json").stat().st_mtime))


def reason_for(reasons: dict, platform: str, account: str):
    """Returns the reason a demos.json map gives for a platform or an account type, if any."""
    return reasons.get(platform) or reasons.get(account)


DEVICES = {"ledger": "Ledger", "keystone": "Keystone"}
ROLES = {"release": "latest release", "nu8": "NU8 build"}


def hardware(catalog: dict, roots: list) -> dict:
    """The latest result for each device check and device firmware role, read from the
    results.jsonl of property runs under `roots` (Ledger in Speculos, Keystone host builds).
    Rows are the hardware-layer properties, then wallet properties some device run checked."""
    latest: dict = {}
    for root in roots:
        for path in root.glob("*/results.jsonl"):
            for line in path.read_text().splitlines():
                record = json.loads(line) if line.strip() else {}
                signer = record.get("signer")
                if signer not in DEVICES:
                    continue
                key = (record["property"], f'{signer}/{record.get("role", "nu8")}')
                if key not in latest or record["time"] > latest[key]["time"]:
                    latest[key] = record
    rows = []
    for prop in catalog["properties"]:
        cells = {
            column: {
                "status": "expected fail" if r["status"] == "fail" and r.get("expected") == "fail"
                else r["status"],
                "build": r["profile"],
                "detail": r.get("firmware") or "",
                "network": r.get("network", "local"),
                "time": r["time"],
            }
            for (prop_id, column), r in latest.items() if prop_id == prop["id"]
        }
        if prop["layer"] == "hardware" or cells:
            rows.append({"id": prop["id"], "statement": prop["statement"],
                         "group": "device" if prop["layer"] == "hardware" else "wallet",
                         "reason": prop["test"].get("reason", ""), "cells": cells})
    rows.sort(key=lambda row: row["group"] != "device")
    columns = [{"id": f"{d}/{r}", "label": f"{DEVICES[d]} {ROLES[r]}"} for d in DEVICES for r in ROLES]
    return {"columns": columns, "rows": rows}


def cmd_page(args: argparse.Namespace) -> int:
    manifest = json.loads((ROOT / "integration_test/bonsai/demos.json").read_text())
    catalog = json.loads((ROOT / "integration_test/bonsai/properties.json").read_text())
    logs = Path(args.logs)
    out = Path(args.out)
    (out / "videos").mkdir(parents=True, exist_ok=True)
    (out / "thumbs").mkdir(exist_ok=True)
    shutil.copy(ROOT / "scripts/e2e/demo-status/index.html", out / "index.html")

    runs: dict = {}
    for path in logs.glob("*/summary.json"):
        summary = json.loads(path.read_text())
        # Runs from before summaries named their commit can't be traced to code.
        if summary.get("video") and summary.get("commit"):
            # Summaries that name no platform or account came from Mac software runs.
            view = f'{summary.get("platform", "mac")}/{summary.get("account", "software")}'
            runs.setdefault((summary["scenario"], view), []).append(
                (run_time(summary, path.parent), path.parent, summary))
    for found in runs.values():
        found.sort(key=lambda run: run[0], reverse=True)

    views = [(p["id"], a["id"]) for p in manifest["platforms"] for a in manifest["accounts"]]
    cases = []
    for case in manifest["cases"]:
        scenario = case.get("scenario")
        case_id = case.get("id") or scenario
        entry = {
            "id": case_id,
            "title": case["title"],
            "note": case.get("note"),
            "plannedSteps": case.get("steps", []),
            "properties": [
                {"id": prop["id"], "statement": prop["statement"]}
                for prop in catalog["properties"]
                if (scenario and prop["test"].get("scenario") == scenario)
                or prop["id"] in case.get("properties", [])
            ],
            "issues": [issue for issue in manifest.get("issues", []) if case_id in issue["cases"]],
            "variants": {},
        }
        for platform, account in views:
            view = f"{platform}/{account}"
            not_for = reason_for(case.get("notFor", {}), platform, account)
            latest = runs.get((scenario, view), [])
            if not_for:
                entry["variants"][view] = {"status": "na", "reason": not_for}
                continue
            if not latest:
                blocked = reason_for(manifest.get("blocked", {}), platform, account)
                entry["variants"][view] = (
                    {"status": "blocked", "reason": blocked} if blocked else {"status": "planned"})
                continue
            recorded, log_dir, summary = latest[0]
            stamp = recorded.replace(":", "").replace("-", "")
            video = f"videos/{scenario}-{stamp}.mp4"
            shutil.copy(log_dir / summary["video"], out / video)
            # Every demo opens on its title card, which makes the thumbnail.
            thumb = f"thumbs/{scenario}-{stamp}.jpg"
            subprocess.run(
                ["ffmpeg", "-v", "error", "-y", "-i", str(out / video), "-frames:v", "1",
                 "-vf", "scale=640:-2", "-q:v", "4", str(out / thumb)],
                check=True)
            run = {
                "recordedAt": recorded,
                "commit": summary.get("commit"),
                "dirty": summary.get("dirty", False),
                "result": summary["result"],
                "video": video,
                "thumb": thumb,
                "duration": float(subprocess.run(
                    ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
                     str(out / video)], capture_output=True, text=True, check=True).stdout),
                "steps": summary["steps"],
                "onChain": [
                    {k: link.get(k) for k in ("label", "txid", "txUrl", "height", "blockUrl", "loads")}
                    for link in summary.get("onChain", [])
                ],
                "results": {p["id"]: p["status"] for p in summary.get("properties", [])},
            }
            # An issue's `at` names the caption on screen when it shows, for all
            # its cases or per case; the page jumps the video there.
            moments = demo_moments(log_dir, summary["steps"])
            run["issueAt"] = {}
            for issue in entry["issues"]:
                anchor = issue.get("at")
                if isinstance(anchor, dict):
                    anchor = anchor.get(case_id)
                if not anchor or view not in issue.get("variants", [view]):
                    continue
                at = next((t for text, t in moments if anchor.lower() in text.lower()), None)
                if at is None:
                    log(f"{case_id} {view}: no caption matches issue anchor {anchor!r}")
                else:
                    run["issueAt"][issue["title"]] = round(max(0.0, at - ISSUE_LEAD_SECONDS), 1)
            # An issue without views was seen in every view of its cases.
            seen = any(view in issue.get("variants", [view]) for issue in entry["issues"])
            entry["variants"][view] = {
                "status": "fail" if summary["result"] != "pass" else "issues" if seen else "pass",
                "run": run,
                "history": [
                    {"recordedAt": when, "result": s["result"], "commit": s.get("commit")}
                    for when, _, s in latest
                ],
            }
        cases.append(entry)

    checked_by: dict = {}
    for entry in cases:
        for prop in entry["properties"]:
            checked_by.setdefault(prop["id"], []).append(entry["id"])
    status = {
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "repo": args.repo,
        "network": "devnet",
        "explorer": EXPLORERS["devnet"],
        "platforms": manifest["platforms"],
        "accounts": manifest["accounts"],
        "cases": cases,
        "checks": [
            {"id": prop["id"], "statement": prop["statement"],
             "cases": checked_by.get(prop["id"], []), "reason": prop["test"].get("reason", "")}
            for prop in catalog["properties"] if prop["layer"] == "wallet"
        ],
        "hardware": {**hardware(catalog, [Path(d) for d in args.hardware]),
                     "note": manifest.get("hardwareNote")},
    }
    (out / "status.json").write_text(json.dumps(status, indent=1) + "\n")
    log(f"page in {out}: {len(cases)} cases")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    record = sub.add_parser("record")
    record.add_argument("--flutter-log", required=True)
    record.add_argument("--out", required=True)
    record.add_argument("--stop-file", required=True)
    record.add_argument("--build-timeout", type=float, default=1800)
    record.add_argument("--simulator", help="record this iOS simulator instead of the screen")
    finish = sub.add_parser("finish")
    finish.add_argument("--log-dir", required=True)
    finish.add_argument("--raw", required=True)
    finish.add_argument("--results", required=True)
    finish.add_argument("--scenario", required=True)
    finish.add_argument("--profile", required=True)
    finish.add_argument("--exit-status", type=int, required=True)
    finish.add_argument("--explorer-timeout", type=float, default=180)
    finish.add_argument("--keep-raw", action="store_true")
    finish.add_argument("--platform", default="mac", help="the demos.json platform id")
    page = sub.add_parser("page")
    page.add_argument("--out", required=True)
    page.add_argument("--logs", default=str(ROOT / ".bonsai-e2e-logs"))
    page.add_argument("--repo", default="chainapsis/vizor-wallet")
    page.add_argument("--hardware", nargs="*", default=[],
                      help="log directories whose property runs hold Ledger or Keystone results")
    args = parser.parse_args()
    return {"record": cmd_record, "finish": cmd_finish, "page": cmd_page}[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
