"""Generate desktop preview build settings from a saved NU8 fork manifest."""

import argparse
import json
import sys
from pathlib import Path
from urllib.parse import urlsplit

RELEASE_CONFIG = Path(__file__).parent / "release-config" / "bonsai.json"


def https_endpoint(url):
    parts = urlsplit(url)
    if (parts.scheme != "https" or not parts.hostname or parts.username is not None
            or parts.password is not None or parts.path not in ("", "/")
            or parts.query or parts.fragment):
        raise ValueError("fork endpoints must be HTTPS origins")
    # Accessing port also checks its syntax and range.
    if parts.port == 0:
        raise ValueError("fork endpoints require a valid port")
    return parts


def build_settings(manifest, expected_name):
    network = manifest["network"]
    if (manifest["schemaVersion"] != 1 or network["kind"] != "testnet-fork"
            or network["chain"] != "test" or network["name"] != expected_name):
        raise ValueError("expected a Testnet fork manifest matching the requested name")
    height = network["nu8Height"]
    if type(height) is not int or not 0 < height <= 0xFFFFFFFF:
        raise ValueError("NU8 activation height must be a positive block height")
    if [u["height"] for u in network["upgrades"] if u["name"] == "NU8"] != [height]:
        raise ValueError("NU8 activation height disagrees with the upgrade schedule")

    grpc = https_endpoint(manifest["endpoints"]["grpc"])
    explorer = https_endpoint(manifest["endpoints"]["explorer"])
    settings = json.loads(RELEASE_CONFIG.read_text())
    settings.update(
        VIZOR_BONSAI_LIGHTWALLETD_URL=f"https://{grpc.netloc}",
        VIZOR_BONSAI_EXPLORER_HOST=explorer.netloc,
        ZCASH_TESTNET_BONSAI_ACTIVATION_HEIGHT=str(height),
    )
    return settings


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--network", required=True, help="expected fork name")
    args = parser.parse_args(argv)
    try:
        settings = build_settings(json.loads(args.manifest.read_text()), args.network)
    except (KeyError, TypeError, ValueError, OSError) as error:
        parser.error(str(error))
    json.dump(settings, sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
