"""Regression tests for the static gallery. No node, wallet or network needed."""

import base64
import hashlib
import json
import os
import queue
import shutil
import subprocess
import tempfile
import threading
import unittest
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlencode

from check_public import check, fetch
from evidence import LOGO_FILTER, NAMES, OWNERS, STAGES, check_bundle, check_qr, verify
from gallery import CASES, download_name
from package_gallery import CAPTIONS, captions, timestamp
from qr_video import recover
from record import (
    begin,
    check_clipboard,
    check_details,
    click,
    copy_and_check,
    park_pointer,
    prepare_camera,
    share_and_check,
    wait_for_assets,
)
from serve import Gallery, interval, load_site
from share_probe import DESKTOP, digest_public_qr, install_share_probe


class GalleryTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "requires FFmpeg")
    def test_a_missing_capture_tick_keeps_the_duration_and_frame_clock(self):
        # A two-second source with frame 15 missing and all timestamps intact.
        source = [
            "ffmpeg",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=s=160x90:r=30:d=2,select='not(eq(n,15))'",
        ]
        with tempfile.TemporaryDirectory() as folder, patch("record.capture", return_value=source):
            output = Path(folder) / "clock.mp4"
            with begin(output) as encoder:
                self.assertEqual(encoder.wait(timeout=15), 0)
            info = subprocess.check_output(
                [
                    "ffprobe",
                    "-v",
                    "error",
                    "-of",
                    "json",
                    "-show_entries",
                    "stream=avg_frame_rate,nb_frames,duration",
                    output,
                ],
                timeout=15,
            )
        (stream,) = json.loads(info)["streams"]
        self.assertEqual(stream["avg_frame_rate"], "30/1")
        self.assertEqual(int(stream["nb_frames"]), 60)
        self.assertEqual(float(stream["duration"]), 2)

    @patch.dict(os.environ, DISPLAY=":99")
    @patch("record.subprocess.run")
    @patch("record.time.sleep")
    def test_waits_for_the_first_complete_frame(self, sleep, run):
        run.side_effect = [
            subprocess.CompletedProcess([], 0, stderr=b"frame:0 pblack:100"),
            subprocess.CompletedProcess([], 0, stderr=b"frame=1"),
        ]
        wait_for_assets()
        sleep.assert_called_once()
        self.assertEqual(run.call_count, 2)
        for call in run.call_args_list:
            self.assertIn(LOGO_FILTER, call.args[0])
            self.assertIn(":99+0,0", call.args[0])

    @patch.dict(os.environ, DISPLAY=":99")
    @patch("record.time.monotonic", side_effect=[0, 0, 16])
    @patch("record.subprocess.run")
    def test_missing_assets_stop_the_recording(self, run, _clock):
        run.return_value = subprocess.CompletedProcess([], 0, stderr=b"frame:0 pblack:100")
        with self.assertRaisesRegex(RuntimeError, "logo did not render"):
            wait_for_assets()
        run.assert_called_once()

    @patch("check_public.subprocess.run")
    def test_public_dns_requires_an_external_peer_even_for_a_valid_response(self, run):
        url = "https://gallery.example:8443/"
        resolver = "https://dns.example/query"
        for peer in ("127.0.0.1", "100.64.0.5", "fd7a:115c:a1e0::1"):
            result = f"hello\n200\ttext/html; charset=utf-8\t{peer}".encode()
            run.return_value = subprocess.CompletedProcess([], 0, stdout=result)
            self.assertEqual(fetch(url, "text/html"), b"hello")
            self.assertNotIn("--doh-url", run.call_args.args[0])
            with self.assertRaisesRegex(ValueError, "non-public"):
                fetch(url, "text/html", doh_url=resolver)
        run.return_value = subprocess.CompletedProcess(
            [], 0, stdout=b"ok\n206\tvideo/mp4\t2606:4700:4700::1111"
        )
        self.assertEqual(fetch(url, "video/mp4", 206, "--range", "0-1", doh_url=resolver), b"ok")
        args = run.call_args.args[0]
        self.assertEqual(args[args.index("--doh-url") + 1], resolver)
        self.assertEqual(args[args.index("--range") + 1], "0-1")

    def test_resolver_requires_a_valid_https_url(self):
        for resolver in ("", "http://dns.example/query", "https:///query"):
            with self.assertRaisesRegex(ValueError, "HTTPS URL"):
                check(None, "https://gallery.example", resolver)

    def test_poster_and_step_labels_match_all_scenarios(self):
        self.assertEqual(len(STAGES), len(NAMES))
        self.assertEqual(len(STAGES), 10)
        self.assertEqual(sum(len(s.split()) for s in STAGES.values()), 54)
        self.assertEqual(STAGES.keys(), CASES.keys())
        for case, stages in STAGES.items():
            _, _, poster, labels = CASES[case]
            self.assertEqual(len(OWNERS[case].split()), len(stages.split()))
            self.assertIn(poster, stages.split())
            self.assertEqual(len(labels.split("|")), len(stages.split()))

    def test_incomplete_run_has_no_pass_badge(self):
        with self.assertRaisesRegex(ValueError, "wrong number of frames"):
            verify([])

    def test_static_server_accepts_the_recorder_sequence_and_no_extra_files(self):
        with tempfile.TemporaryDirectory() as work:
            site = Path(work).resolve()
            (site / "keyframes").mkdir()

            def asset(name):
                data = name.encode()
                (site / name).write_bytes(data)
                return {"file": name, "sha256": hashlib.sha256(data).hexdigest()}

            for name in ("index.html", "gallery.js", "gallery.css", "evidence.json"):
                asset(name)
            cases = []
            for n, stages in STAGES.items():
                stills = [asset(f"keyframes/{n:02}-{step}.webp") for step in stages.split()]
                cases.append({**asset(f"{n:02}-test.mp4"), "number": n, "stills": stills})
            manifest = site / "verification.json"
            manifest.write_text(json.dumps({"cases": cases}))
            files = load_site(site)
            self.assertNotIn("/evidence.json", files)
            self.assertEqual(len(files), 1 + 4 + 10 + 54)
            # One missing screen must fail even if another case has an extra one.
            cases[5]["stills"].append(cases[6]["stills"].pop())
            manifest.write_text(json.dumps({"cases": cases}))
            with self.assertRaisesRegex(ValueError, "Incomplete recording set"):
                load_site(site)

    def test_presenter_gallery_and_downloads_use_the_same_titles(self):
        source = Path(__file__).resolve().parents[3] / "lib/src/features/nu9/copy.json"
        strings = json.loads(source.read_text())
        scenarios = "full relay contact recurring diversified gift restore reorg checks mixed"
        for case, key in enumerate(scenarios.split(), 1):
            title, _, _, labels = CASES[case]
            self.assertEqual(strings[key]["en"], title)
            self.assertRegex(download_name(case, title), rf"^{case:02}-[a-z0-9-]+\.mp4$")
            for step, label in enumerate(labels.split("|"), 1):
                self.assertRegex(
                    download_name(case, label, step), rf"^{case:02}-{step:02}-[a-z0-9-]+\.webp$"
                )

    def test_share_receiver_accepts_only_recipient_free_public_data(self):
        address = "A" * 106
        url = "mailto:?" + urlencode({"body": address})
        self.assertEqual(digest_public_qr(url), hashlib.sha256(address.encode()).hexdigest())
        for invalid in (
            url.replace("mailto:", "mailto:user@example.invalid"),
            url + "&bcc=",
            url + "&body=" + address,
            url.replace(address, "https://example.invalid/payment-links/open"),
            url.replace("mailto:", "https:"),
        ):
            with self.assertRaises(ValueError):
                digest_public_qr(invalid)

    @patch("share_probe.subprocess.run")
    @patch("share_probe.subprocess.check_output")
    def test_share_probe_refuses_another_mail_client(self, handlers, update):
        with tempfile.TemporaryDirectory() as work:
            handlers.return_value = f"Default: {DESKTOP}\n  {DESKTOP}\n  another.desktop\n"
            env = {"TMPDIR": work}
            with self.assertRaisesRegex(RuntimeError, "not isolated"):
                install_share_probe(env)
            update.assert_called_once()
            self.assertTrue(Path(env["XDG_DATA_HOME"]).is_relative_to(work))
            self.assertFalse((Path(env["XDG_DATA_DIRS"]) / "applications").exists())

    @patch("record.click")
    def test_share_requires_a_fresh_matching_receipt(self, press):
        with tempfile.TemporaryDirectory() as work:
            receipt = Path(work) / "share"
            event = {"case": 1, "stage": "request", "share": [900, 810], "qrSha256": "b" * 64}
            with self.assertRaises(ValueError):
                share_and_check(event, receipt)
            event["clipboardVerified"] = True
            with self.assertRaises(ValueError):
                share_and_check(dict(event, case=6, stage="gift"), receipt)
            receipt.write_text(event["qrSha256"])
            with self.assertRaisesRegex(RuntimeError, "previous"):
                share_and_check(event, receipt)
            press.assert_not_called()
            receipt.unlink()
            press.side_effect = lambda _: receipt.write_text("a" * 64)
            with self.assertRaisesRegex(ValueError, "differ"):
                share_and_check(event, receipt)
            self.assertNotIn("shareVerified", event)
            receipt.unlink()
            press.side_effect = lambda _: receipt.write_text(event["qrSha256"])
            share_and_check(event, receipt)
            self.assertTrue(event["shareVerified"])
            self.assertFalse(receipt.exists())

    @patch("record.click")
    def test_share_checks_all_five_public_codes_and_never_the_gift(self, press):
        with tempfile.TemporaryDirectory() as work:
            receipt = Path(work) / "share"
            for case, stage in [
                (1, "request"),
                (2, "unlock"),
                (3, "short"),
                (5, "unlock"),
                (6, "unlock"),
            ]:
                row = {
                    "case": case,
                    "stage": stage,
                    "qrSha256": hashlib.sha256(stage.encode()).hexdigest(),
                    "share": [900, 810],
                    "clipboardVerified": True,
                }
                press.side_effect = lambda _, value=row["qrSha256"]: receipt.write_text(value)
                share_and_check(row, receipt)
                self.assertTrue(row["shareVerified"])
                self.assertFalse(receipt.exists())
            for case, stage in [(6, "gift"), (6, "open"), (1, "unlock"), (9, "short")]:
                with self.assertRaises(ValueError):
                    share_and_check(dict(row, case=case, stage=stage), receipt)
            self.assertEqual(press.call_count, 5)

    @patch("record.time.sleep")
    @patch("record.click")
    def test_disclosure_must_open_then_return_to_the_same_position(self, press, sleep):
        event = {"stage": "wrongKey", "details": [810, 790]}
        events = queue.Queue()
        for closed in ([810, 600], event["details"]):
            events.put({"open": True, "control": [810, 580]})
            events.put({"open": False, "control": closed})
        with self.assertRaisesRegex(RuntimeError, "original position"):
            check_details(event, events)
        self.assertNotIn("detailsChecked", event)
        check_details(event, events)
        self.assertTrue(event["detailsChecked"])
        self.assertEqual(press.call_args.args[0], [810, 580])

    def test_caption_cues_match_the_reviewed_steps_and_reject_rushed_cuts(self):
        cases = []
        for case, stages in STAGES.items():
            count = len(stages.split())
            self.assertEqual(len(CAPTIONS[case]), count)
            cases.append(
                {
                    "number": case,
                    "stills": [{"time": i * 4} for i in range(count)],
                    "frames": count * 4 * 30,
                }
            )
        srt, ass = captions(cases)
        self.assertEqual(timestamp(366102), "01:01:01,020")
        self.assertEqual(srt.count(" --> "), 54)
        self.assertEqual(ass.count("Dialogue: "), 54)
        cases[1]["stills"][1]["time"] = 1
        with self.assertRaisesRegex(ValueError, "too fast"):
            captions(cases)

    def test_qr_requires_one_full_key_and_the_regtest_network(self):
        key = base64.urlsafe_b64encode(bytes(1184)).rstrip(b"=")
        uri = b"zcash:uregtest1receiver?req-pqek=" + key
        event = {"stage": "request", "keyBytes": 1184}
        check_qr(uri, event)
        for bad in (
            uri[:-1],
            uri + b"=",
            uri + b"&req-pqek=" + key,
            uri.replace(b"uregtest1", b"u1"),
        ):
            with self.assertRaises(ValueError):
                check_qr(bad, event)

    @patch("record.subprocess.check_output")
    def test_only_public_qr_text_is_read_back_from_the_clipboard(self, read):
        check_clipboard({"stage": "gift"})
        read.assert_not_called()
        address = base64.urlsafe_b64encode(bytes(79)).rstrip(b"=")
        event = {
            "stage": "unlock",
            "bytes": 79,
            "rank": 0,
            "qrSha256": hashlib.sha256(address).hexdigest(),
        }
        read.return_value = base64.urlsafe_b64encode(b"a" + bytes(78)).rstrip(b"=")
        with self.assertRaisesRegex(ValueError, "clipboard"):
            check_clipboard(event)
        self.assertNotIn("clipboardVerified", event)
        read.return_value = address
        check_clipboard(event)
        self.assertTrue(event["clipboardVerified"])
        self.assertIn("UTF8_STRING", read.call_args.args[0])

    @patch("record.time.sleep")
    @patch("record.park_pointer")
    @patch("record.click")
    @patch("record.subprocess.check_output")
    def test_preflight_cannot_verify_the_filmed_copy_or_touch_a_gift(
        self, read, press, park, sleep
    ):
        events = queue.Queue()
        request = b"zcash:uregtest1receiver?req-pqek=" + base64.urlsafe_b64encode(
            bytes(1184)
        ).rstrip(b"=")
        read.return_value = request
        event = {
            "stage": "request",
            "keyBytes": 1184,
            "qrSha256": hashlib.sha256(request).hexdigest(),
            "copy": [700, 800],
        }
        with self.assertRaisesRegex(RuntimeError, "public request"):
            prepare_camera({"stage": "gift"}, events)
        press.assert_not_called()
        events.put("NU9_COPIED request")
        prepare_camera(event, events)
        park.assert_called_once()
        sleep.assert_called_once()
        self.assertNotIn("clipboardVerified", event)
        self.assertNotIn("copied", event)
        events.put("NU9_COPIED short")
        with self.assertRaisesRegex(RuntimeError, "did not confirm"):
            copy_and_check(event, events)
        events.put("NU9_COPIED request")
        copy_and_check(event, events)
        self.assertEqual(read.call_count, 2)
        self.assertTrue(event["clipboardVerified"])
        self.assertTrue(event["copied"])

    def test_short_qr_carries_the_confirmed_rank_in_wire_order(self):
        event = {"stage": "unlock", "bytes": 79, "rank": 258}
        payload = bytes(75) + (258).to_bytes(4, "little")
        text = base64.urlsafe_b64encode(payload).rstrip(b"=")
        check_qr(text, event)
        for bad in (
            payload,
            text[:-1],
            text + b"==",
            base64.urlsafe_b64encode(bytes(75) + (258).to_bytes(4, "big")).rstrip(b"="),
        ):
            with self.assertRaises(ValueError):
                check_qr(bad, event)

    @patch("record.subprocess.check_output")
    def test_hover_or_clipping_stops_recording(self, position):
        position.return_value = b"X=1000\nY=972\n"
        with self.assertRaisesRegex(RuntimeError, "pointer"):
            park_pointer()
        position.return_value = b"X=1\nY=1\n"
        park_pointer()
        with self.assertRaisesRegex(ValueError, "clipped"):
            click([800, 1081])

    @patch("qr_video.subprocess.run")
    def test_ur_requires_two_complete_passes_and_the_original_uri(self, run):
        request = b"zcash:uregtest1receiver?req-pqek=" + base64.urlsafe_b64encode(
            bytes(1184)
        ).rstrip(b"=")
        run.return_value = subprocess.CompletedProcess([], 0, stdout=request)
        event = {
            "stage": "request",
            "keyBytes": 1184,
            "qrSha256": hashlib.sha256(request).hexdigest(),
        }
        parts = [f"UR:BYTES/{i % 13 + 1}-13/ABC".encode() for i in range(6, 39)]
        frames = [p for p in parts for _ in range(6)]
        report = recover(frames, event, "worker")
        self.assertEqual(run.call_count, 2)
        self.assertEqual(report, {"parts": 13, "cyclesVerified": 2, "meanIntervalMs": 200.0})
        for bad in (
            frames[:165],
            [parts[0]] * 198,
            frames[:30] + frames[36:],
            frames[:25] + [b"UR:BYTES/11-13/CHANGED"] + frames[26:],
            [p for p in parts for _ in range(8)],
            # A copy action that interrupts the clock after two good cycles.
            frames + [parts[-1]] * 9 + [b"UR:BYTES/2-13/ABC"] * 6,
        ):
            with self.assertRaises(ValueError):
                recover(bad, event, "worker")
        with self.assertRaisesRegex(ValueError, "hash mismatch"):
            recover(frames, dict(event, qrSha256="0" * 64), "worker")

    def test_receipt_requires_variant_and_charges_for_change(self):
        row = {
            "stage": "pay",
            "variant": 2,
            "txid": "ab" * 32,
            "height": 263,
            "tip": 263,
            "bytes": 1120,
            "outputs": 2,
            "extra": 10,
            "logical": 12,
            "fee": 12000,
            "marginal": 1000,
        }
        check_bundle(row, "ordinary")
        for bad in (
            dict(row, fee=6000),
            dict(row, outputs=1),
            dict(row, extra=5),
            dict(row, variant=1),
        ):
            with self.assertRaises(ValueError):
                check_bundle(bad, "partial")
        del row["variant"]
        with self.assertRaises(ValueError):
            check_bundle(row, "incomplete")

    def test_recovered_receipts_require_their_own_block_height(self):
        for stage in ("retry", "badHint"):
            row = {"stage": stage, "txid": "ef" * 32, "tip": 3726}
            with self.assertRaisesRegex(ValueError, "inclusion height"):
                check_bundle(row, stage)
            with self.assertRaisesRegex(ValueError, "inclusion height"):
                check_bundle(dict(row, height=3727), stage)
            check_bundle(dict(row, height=3716), stage)

    def test_intervals(self):
        for value, expected in {
            "bytes=0-0": (0, 1),
            "bytes=3-": (3, 10),
            "bytes=-4": (6, 10),
            "bytes=5-12": (5, 10),
            "bytes=10-": None,
            "bytes=9-3": None,
            "bytes=-0": None,
            "bytes=-": None,
            "bytes=1-2,4-6": None,
        }.items():
            self.assertEqual(interval(value, 10), expected)

    def test_full_and_partial_playback_with_conditional_requests(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Gallery)
        self.addCleanup(server.server_close)
        server.files = {"/video.mp4": (b"0123456789", "video/mp4", '"version"')}
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        conn = HTTPConnection(*server.server_address, timeout=5)
        self.addCleanup(conn.close)

        def get(status, data, method="GET", **headers):
            conn.request(method, "/video.mp4", headers=headers)
            response = conn.getresponse()
            self.assertEqual(response.status, status)
            self.assertEqual(response.read(), data)
            return response

        self.assertEqual(get(200, b"", "HEAD").getheader("Content-Length"), "10")
        self.assertEqual(get(200, b"0123456789").getheader("Accept-Ranges"), "bytes")
        self.assertEqual(
            get(206, b"34", Range="bytes=3-4").getheader("Content-Range"), "bytes 3-4/10"
        )
        get(206, b"89", Range="bytes=-2")
        get(200, b"0123456789", Range="bytes=3-", **{"If-Range": '"earlier"'})
        get(304, b"", **{"If-None-Match": '"version"'})
        self.assertEqual(get(416, b"", Range="bytes=20-").getheader("Content-Range"), "bytes */10")
        conn.request("GET", "/evidence.json")
        self.assertEqual(conn.getresponse().status, 404)


if __name__ == "__main__":
    unittest.main()
