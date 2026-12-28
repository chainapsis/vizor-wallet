"""Build and verify local simulator cache entries for run.sh."""
import fcntl
import hashlib
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path


def source_key(root):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root)

    head = git("rev-parse", "HEAD").strip()
    digest = hashlib.sha256(head)
    digest.update(git("diff", "--binary", "--no-ext-diff", "HEAD", "--"))
    for name in sorted(git("ls-files", "--others", "--exclude-standard", "-z").split(b"\0")):
        if not name:
            continue
        path = root / os.fsdecode(name)
        data = os.readlink(os.fsencode(path)) if path.is_symlink() else path.read_bytes()
        digest.update(name + b"\0" + str(path.lstat().st_mode).encode() + b"\0")
        digest.update(hashlib.sha256(data).digest())
    return head.decode() + "-" + digest.hexdigest()


def regular(path):
    try:
        mode = path.lstat().st_mode
    except FileNotFoundError:
        return False
    if not stat.S_ISREG(mode):
        raise ValueError(f"Not a regular cache file: {path}")
    return True


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verified(entry):
    binary = entry / "vault-sim"
    receipt = entry / "vault-sim.sha256"
    has_binary = regular(binary)
    has_receipt = regular(receipt)
    return (has_binary and has_receipt and os.access(binary, os.X_OK)
            and receipt.stat().st_size == 65
            and receipt.read_bytes() == (checksum(binary) + "\n").encode())


def build(root, target):
    subprocess.run(["cargo", "build", "--locked", "-j", "2", "-q",
                    "--target-dir", target, "-p", "vizor-vault-simulator"], cwd=root, check=True)


def ensure_simulator(root, cache):
    key = source_key(root)
    entry = cache / ("sim-" + key)
    entry.mkdir(exist_ok=True)
    if entry.is_symlink():
        raise ValueError("Refusing symlinked simulator entry")
    # Serialize same-key readers and writers. Different keys never share
    # Cargo output, even between Cargo releasing its lock and our copy.
    with open(entry / ".lock", "a", opener=lambda path, flags: os.open(path, flags | os.O_NOFOLLOW)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not verified(entry):
            target = entry / "target"
            output = target / "debug" / "vault-sim"
            if target.is_symlink() or output.parent.is_symlink():
                raise ValueError("Refusing symlinked simulator target")
            regular(output)
            build(root, target)
            if not regular(output) or not os.access(output, os.X_OK):
                raise ValueError("Missing executable simulator build")
            with tempfile.TemporaryDirectory(dir=entry) as tmp:
                staged = Path(tmp) / "vault-sim"
                shutil.copy(output, staged)
                receipt = Path(tmp) / "vault-sim.sha256"
                receipt.write_text(checksum(staged) + "\n")
                if source_key(root) != key:
                    raise ValueError("Vault source changed during build")
                staged.replace(entry / staged.name)
                receipt.replace(entry / receipt.name)
            if not verified(entry):
                raise ValueError("Simulator cache installation failed")
        elif source_key(root) != key:
            raise ValueError("Vault source changed during cache lookup")
    return key


if __name__ == "__main__":
    tree = Path(sys.argv[1])
    print(source_key(tree) if len(sys.argv) == 2 else ensure_simulator(tree, Path(sys.argv[2])))
