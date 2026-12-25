#!/usr/bin/env python3
"""Update the bundled mainnet PIR document and its SHA-256 pin together.

--check verifies the checked-in bytes offline. --probe checks for a change
without installing the verifier. Updating a changed document requires the
wallet-pir-config CLI from the app's zakura-pir-config release.
"""

import argparse
import hashlib
import http.client
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "static-wallet-pir-config.json"
ASSET = ROOT / "assets/config" / NAME
DART = ROOT / "lib/src/services/wallet_pir/wallet_pir_config.dart"
PIN = re.compile(r"const _productionStaticSha256 =\s*'([0-9a-f]{64})';")
HOST = "valargroup.github.io"
LIMIT = 256 * 1024


def fetch(path):
    # Fixed origin, no redirects. Never fetch URLs supplied by the document.
    connection = http.client.HTTPSConnection(HOST, timeout=20)
    try:
        connection.request("GET", f"/wallet-pir-config/{path}/{NAME}",
                           headers={"Cache-Control": "no-cache"})
        response = connection.getresponse()
        if response.status != 200:
            raise ValueError(f"HTTP {response.status} for {path}/{NAME}")
        data = response.read(LIMIT + 1)
        if len(data) > LIMIT or response.length:
            raise ValueError("Oversized or incomplete PIR configuration")
        return data
    finally:
        connection.close()


def verify(data, digest):
    # Exercise the wallet's mainnet schema and attestation policy offline.
    # An empty list is valid and keeps server churn out of static pin updates.
    with tempfile.TemporaryDirectory() as directory:
        anchor = Path(directory) / NAME
        anchor.write_bytes(data)
        dynamic = Path(directory) / "empty.json"
        dynamic.write_text('{"config_version":1,"network":"mainnet","servers":[]}')
        subprocess.run([
            "wallet-pir-config", "verify", "--network", "mainnet",
            "--static-config", str(anchor), "--dynamic-config", str(dynamic),
            "--source-url", f"https://{HOST}/wallet-pir-config/pins/prod/{digest}/{NAME}",
        ], check=True, stdout=subprocess.DEVNULL)


def update(check=False, probe=False):
    source = DART.read_text(encoding="utf-8")
    pin = PIN.search(source)
    current = ASSET.read_bytes()
    if not pin or hashlib.sha256(current).hexdigest() != pin[1]:
        raise ValueError("Bundled PIR config does not match its Dart SHA-256 pin")
    if check:
        return

    latest = fetch("prod")
    if probe:
        print("true" if latest != current else "false")
        return
    if latest == current:
        return
    digest = hashlib.sha256(latest).hexdigest()
    if latest != fetch(f"pins/prod/{digest}"):
        raise ValueError("Published PIR document differs from its immutable copy")
    verify(latest, digest)
    ASSET.write_bytes(latest)
    DART.write_text(source[:pin.start(1)] + digest + source[pin.end(1):], encoding="utf-8")
    print(f"Updated PIR static SHA-256 from {pin[1]} to {digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--probe", action="store_true")
    update(**vars(parser.parse_args()))
