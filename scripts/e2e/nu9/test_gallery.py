"""Regression tests for the static gallery. No node, wallet or network needed."""

import base64
import threading
import unittest
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer

from evidence import NAMES, STAGES, check_bundle, check_qr, verify
from gallery import CASES
from serve import Gallery, interval


class GalleryTests(unittest.TestCase):
    def test_poster_and_step_labels_match_all_scenarios(self):
        self.assertEqual(len(STAGES), len(NAMES))
        self.assertEqual(len(STAGES), 10)
        self.assertEqual(sum(len(s.split()) for s in STAGES.values()), 50)
        self.assertEqual(STAGES.keys(), CASES.keys())
        for case, stages in STAGES.items():
            _, _, poster, labels = CASES[case]
            self.assertIn(poster, stages.split())
            self.assertEqual(len(labels.split("|")), len(stages.split()))

    def test_incomplete_run_has_no_pass_badge(self):
        with self.assertRaisesRegex(ValueError, "wrong number of frames"):
            verify([])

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

    def test_short_qr_carries_the_confirmed_rank_in_wire_order(self):
        event = {"stage": "unlock", "bytes": 79, "rank": 258}
        payload = bytes(75) + (258).to_bytes(4, "little")
        check_qr(payload, event)
        for bad in (payload[:-1], bytes(75) + (258).to_bytes(4, "big")):
            with self.assertRaises(ValueError):
                check_qr(bad, event)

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
