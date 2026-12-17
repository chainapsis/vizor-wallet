"""An isolated Linux Share receiver for the two public QR demonstrations.

share_plus on Linux opens mailto: with an empty recipient. Only our private
XDG application directory may receive it. This process has no mail client,
saves only a digest, and never needs access to a gift or any wallet file.
"""

import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

RECEIPT = "public-qr.sha256"
DESKTOP = "vizor-qr-check.desktop"
MIME = "x-scheme-handler/mailto"


def install_share_probe(env):
    """Run before starting Vizor, inside the recorder's disposable TMPDIR."""
    root = Path(env["TMPDIR"])
    script = root / "share_probe.py"
    if not re.fullmatch(r"[/a-zA-Z0-9._-]+", str(script)) or not root.is_absolute():
        raise ValueError("unsafe temporary path for desktop entry")
    config = root / "XDG_CONFIG_HOME"
    data = root / "XDG_DATA_HOME"
    apps = data / "applications"
    apps.mkdir(parents=True)
    config.mkdir(exist_ok=True)
    # Keep GTK resources, excluding the host's applications and MIME defaults.
    system = root / "gtk-data"
    system.mkdir()
    for name in ("icons", "fonts", "mime", "glib-2.0", "themes", "fontconfig"):
        resource = Path("/usr/share") / name
        if resource.is_dir():
            (system / name).symlink_to(resource, target_is_directory=True)
    env.update(
        XDG_DATA_HOME=str(data),
        XDG_CONFIG_HOME=str(config),
        XDG_DATA_DIRS=str(system),
        XDG_CONFIG_DIRS=str(config),
        GTK_USE_PORTAL="0",
    )
    shutil.copyfile(__file__, script)
    (apps / DESKTOP).write_text(
        f"[Desktop Entry]\nType=Application\nName=Local address digest\n"
        f"Exec=/usr/bin/python3 -I -B {script} %u\nNoDisplay=true\n"
        f"Terminal=false\nMimeType={MIME};\n"
    )
    (config / "mimeapps.list").write_text(
        f"[Default Applications]\n{MIME}={DESKTOP};\n[Added Associations]\n{MIME}={DESKTOP};\n"
    )
    subprocess.run(["update-desktop-database", apps], check=True, env=env, timeout=10)
    handlers = subprocess.check_output(["gio", "mime", MIME], env=env, text=True, timeout=10)
    if not handlers.partition("\n")[0].endswith(" " + DESKTOP) or set(
        re.findall(r"\S+\.desktop", handlers)
    ) != {DESKTOP}:
        raise RuntimeError("Share receiver is not isolated")
    return root / RECEIPT


def digest_public_qr(uri):
    mail = urlsplit(uri)
    if mail.scheme != "mailto" or mail.netloc or mail.path or mail.fragment:
        raise ValueError("expected an empty recipient")
    fields = parse_qs(mail.query, strict_parsing=True, keep_blank_values=True, max_num_fields=1)
    if set(fields) != {"body"}:
        raise ValueError("expected only a message body")
    body = fields["body"][0]
    if not (
        re.fullmatch(r"[A-Za-z0-9_-]{106}", body)
        or (body.startswith("zcash:uregtest1") and "req-pqek=" in body)
    ):
        raise ValueError("expected a public regtest QR")
    return hashlib.sha256(body.encode("utf-8")).hexdigest()


if __name__ == "__main__":
    digest = digest_public_qr(sys.argv[1])
    receipt = Path(__file__).with_name(RECEIPT)
    pending = receipt.with_suffix(".pending")
    pending.write_text(digest)
    pending.replace(receipt)
