"""Compare a published QA gallery to the local, validated media set."""

import argparse
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlsplit

from serve import load_site


def fetch(url, expected_type, status=200, *options):
    result = subprocess.run(
        [
            "curl",
            "--fail",
            "--silent",
            "--show-error",
            "--connect-timeout",
            "10",
            "--max-time",
            "35",
            "--retry",
            "2",
            "--retry-delay",
            "1",
            "--write-out",
            "\\n%{http_code}\\t%{content_type}",
            *options,
            "--",
            url,
        ],
        stdout=subprocess.PIPE,
        check=True,
        timeout=120,
    )
    content, info = result.stdout.rsplit(b"\n", 1)
    code, mime = info.decode().split("\t", 1)
    if int(code) != status or mime.split(";")[0] != expected_type:
        raise ValueError(f"{url} returned HTTP {code} and {mime}")
    return content


def check(site, url):
    root = url.rstrip("/")
    if urlsplit(root).scheme not in {"https", "http"}:
        raise ValueError("Provide the URL of the published site")
    pages = load_site(site.resolve())
    del pages["/index.html"]  # Test the root URL, including its default-document handling.

    def verify(path):
        data, content_type, _ = pages[path]
        mime = content_type.split(";")[0]
        if path == "/" or path.endswith(".mp4"):
            fetch(root + path, mime, 200, "--head")
        if fetch(root + path, mime) != data:
            raise ValueError(f"Different content at {path}")
        if path.endswith(".mp4"):
            if fetch(root + path, mime, 206, "--range", "100-199") != data[100:200]:
                raise ValueError(f"Incorrect partial response at {path}")
            print(f"PASS 200 206 {path}")
        return len(data)

    with ThreadPoolExecutor(max_workers=4) as executor:
        lengths = list(executor.map(verify, pages))
    print(f"{root}/ {len(lengths)} verified files, {sum(lengths):,} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path)
    parser.add_argument("url")
    args = parser.parse_args()
    check(args.site, args.url)
