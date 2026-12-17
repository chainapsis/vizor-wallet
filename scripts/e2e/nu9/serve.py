"""Loopback-only static server for the existing Tailscale Funnel.

Load the verified gallery once. Only those bytes are available to HTTP clients,
including during a later rebuild of the gallery directory. No directory listing,
uploads, dynamic pages, wallet APIs or live test processes are needed.
"""

import argparse
import hashlib
import json
import re
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

TYPES = {
    ".mp4": "video/mp4",
    ".webp": "image/webp",
    ".json": "application/json",
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
}


def load_site(folder):
    files = {}

    def add(name, expected_hash=None):
        path = folder / name
        if (
            not path.is_file()
            or path.is_symlink()
            or path.resolve().parent not in (folder, folder / "keyframes")
        ):
            raise ValueError(f"Missing regular file {name}")
        data = path.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        if expected_hash is not None and digest != expected_hash:
            raise ValueError(f"Media hash mismatch in {name}")
        files["/" + name] = (data, TYPES[path.suffix], '"' + digest + '"')

    for static in ("index.html", "verification.json", "gallery.js", "gallery.css"):
        add(static)
    manifest = json.loads(files["/verification.json"][0])
    for case in manifest["cases"]:
        if not re.fullmatch(r"[0-9]{2}-[a-z0-9-]+\.mp4", case["file"]):
            raise ValueError("Invalid movie name")
        add(case["file"], case["sha256"])
        for still in case["stills"]:
            if not re.fullmatch(r"keyframes/[0-9]{2}-[a-zA-Z0-9-]+\.webp", still["file"]):
                raise ValueError("Invalid poster name")
            add(still["file"], still["sha256"])
    counts = [4, 5, 6, 7, 7, 7, 7, 4, 4, 3]
    if (
        len(files) != 4 + len(counts) + sum(counts)
        or [case["number"] for case in manifest["cases"]] != list(range(1, 11))
        or [len(case["stills"]) for case in manifest["cases"]] != counts
    ):
        raise ValueError("Incomplete recording set")
    files["/"] = files["/index.html"]
    return files


def interval(header, size):
    """Return a single byte range as [start, end), or reject invalid requests."""
    match = re.fullmatch(r"bytes=(\d{0,16})-(\d{0,16})", header)
    if not match or not any(match.groups()):
        return None
    lo, hi = match.groups()
    if lo:
        start = int(lo)
        end = min(int(hi) + 1, size) if hi else size
    else:
        start = max(0, size - int(hi))
        end = size
    return (start, end) if start < end else None


class Gallery(BaseHTTPRequestHandler):
    server_version = "VizorQA"
    sys_version = ""
    timeout = 25

    def log_message(self, fmt, *args):
        # Do not keep visitor addresses or request parameters in the journal.
        pass

    def do_GET(self):
        try:
            self.reply(send_body=True)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            return

    def do_HEAD(self):
        self.reply(send_body=False)

    def reply(self, send_body):
        file = self.server.files.get(urlsplit(self.path).path)
        if file is None:
            self.send_error(HTTPStatus.NOT_FOUND)
            return
        data, mime, etag = file
        size = len(data)
        start, end = 0, size
        header = self.headers.get("Range")
        if self.headers.get("If-Range", etag) != etag:
            header = None
        if self.headers.get("If-None-Match") == etag:
            self.send_response(HTTPStatus.NOT_MODIFIED)
            self.send_header("ETag", etag)
            self.end_headers()
            return
        if header is not None:
            span = interval(header, size)
            if span is None:
                self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end = span
            self.send_response(HTTPStatus.PARTIAL_CONTENT)
            self.send_header("Content-Range", f"bytes {start}-{end - 1}/{size}")
        else:
            self.send_response(HTTPStatus.OK)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(end - start))
        self.send_header("ETag", etag)
        self.send_header("Cache-Control", "public, max-age=60, must-revalidate")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Robots-Tag", "noindex, nofollow, noarchive")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'",
        )
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        if send_body:
            self.wfile.write(memoryview(data)[start:end])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path)
    parser.add_argument("--port", default=8001, type=int)
    args = parser.parse_args()
    assets = load_site(args.site.resolve())
    with ThreadingHTTPServer(("127.0.0.1", args.port), Gallery) as server:
        server.files = assets
        server.serve_forever()
