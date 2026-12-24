"""Fingerprint Flutter build inputs and publish complete, per-key app bundles."""
from __future__ import annotations

import hashlib
import json
import os
import platform as host
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]


def sdk_identity(root: Path, platform: str = "macos") -> dict[str, str]:
    output = subprocess.check_output(
        ["fvm", "flutter", "--version", "--machine"], text=True, cwd=root, timeout=120,
    )
    version = json.loads(output[output.index("{"):])
    identity = {key: version[key] for key in (
        "flutterVersion", "frameworkRevision", "engineRevision", "dartSdkVersion",
    )}

    # Cargokit explicitly selects stable even when the shell defaults to nightly.
    toolchain = os.getenv("VIZOR_RUST_TOOLCHAIN") or "stable"
    sdk = "iphonesimulator" if platform == "ios" else "macosx"
    commands = {
        "rustc": ["rustup", "run", toolchain, "rustc", "-vV"],
        "cargo": ["rustup", "run", toolchain, "cargo", "-V"],
        "xcode": ["xcodebuild", "-version"],
        "sdk": ["xcrun", "--sdk", sdk, "--show-sdk-build-version"],
        "cocoapods": ["pod", "--version"],
    }
    for name, cmd in commands.items():
        value = subprocess.check_output(cmd, text=True, cwd=root, timeout=15, stderr=subprocess.PIPE)
        identity[name] = value.strip()
    identity["hostArch"] = host.machine()
    return identity


def native_build_environment(platform: str) -> dict[str, str]:
    # Hash build settings only. Job counts, cache locations and per-case ports
    # should not invalidate a binary shared across backends.
    keys = {
        "VIZOR_RUST_TOOLCHAIN", "RUSTC", "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS",
        "CARGO_BUILD_RUSTFLAGS", "CARGO_BUILD_RUSTC", "CARGO_BUILD_TARGET",
        "DEVELOPER_DIR", "SDKROOT", "TOOLCHAINS", "ARCHS", "EXCLUDED_ARCHS",
        "ONLY_ACTIVE_ARCH", "CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS",
        "IPHONEOS_DEPLOYMENT_TARGET" if platform == "ios" else "MACOSX_DEPLOYMENT_TARGET",
    }
    return {
        key: value for key, value in os.environ.items()
        if key in keys or key.startswith("CARGO_PROFILE_DEV_")
        or (key.startswith("CARGO_TARGET_") and key.endswith(("_RUSTFLAGS", "_LINKER")))
    }


def compute_source_fingerprint(root: Path, platform: str = "macos") -> str:
    """Hash the committed build inputs and the actual bytes of local edits."""
    paths = [
        "lib", "integration_test", "rust/src", "rust/build.rs", "rust/Cargo.toml",
        "rust/Cargo.lock", "rust_builder", "rust/cargokit.yaml", "cargokit_options.yaml",
        ".cargo/config", ".cargo/config.toml", "assets", "shaders", "l10n.yaml",
        "pubspec.yaml", "pubspec.lock", "pubspec_overrides.yaml", ".fvmrc", platform,
    ]
    try:
        tools = sdk_identity(root, platform)
        settings = native_build_environment(platform)
        if platform == "ios" and (override := os.getenv("XCODE_XCCONFIG_FILE")):
            # External overrides can change in place outside the tracked iOS tree.
            settings["XCODE_XCCONFIG_FILE"] = override
            settings["xcconfigDigest"] = hashlib.sha256((root / override).read_bytes()).hexdigest()
    except (OSError, subprocess.SubprocessError) as exc:
        # A first build can install missing tools. Never reuse an unverified app.
        print(f"[prebuilt] cannot verify build inputs, disabling reuse: {exc}", file=sys.stderr)
        return f"unverified-{time.time_ns()}"
    inputs = {"tools": tools, "environment": settings}
    h = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode())

    def git(*args):
        return subprocess.check_output(
            ["git", *args, "--", *paths], cwd=root, stderr=subprocess.DEVNULL,
        )

    try:
        h.update(git("ls-tree", "-r", "-z", "HEAD"))
        changed = git("diff", "--no-renames", "--name-only", "-z", "HEAD")
        untracked = git("ls-files", "-z", "--others", "--exclude-standard")
    except (OSError, subprocess.CalledProcessError):
        # Without verifiable source identity, never reuse a previous build.
        return f"no-git-{time.time_ns()}"

    for name in sorted(set((changed + untracked).split(b"\0"))):
        if not name or name == b"macos/Runner/Configs/FlavorOverrides.xcconfig":
            continue  # bundle_id is already part of the build key
        path = root / os.fsdecode(name)
        h.update(name + b"\0")
        if path.is_symlink():
            h.update(b"link:" + os.fsencode(os.readlink(path)))
        elif path.is_file():
            h.update(hashlib.sha256(path.read_bytes()).digest())
        else:
            h.update(b"deleted")
    return h.hexdigest()


def compute_build_key(
    *,
    target: str,
    bundle_id: str,
    defines: list[str],
    source_fingerprint: str = "",
) -> str:
    payload = json.dumps(
        {
            "target": target,
            "bundle_id": bundle_id,
            "defines": sorted(defines),
            "source_fingerprint": source_fingerprint,
        },
        sort_keys=True,
    ).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def should_skip_prebuilt_build(
    *, app_path: Path, stamp_path: Path, build_key: str, force_build: bool, skip_build: bool,
) -> bool:
    if force_build:
        return False
    if not app_path.is_dir():
        if skip_build:
            raise FileNotFoundError(f"--skip-build set, but {app_path} does not exist")
        return False
    try:
        stamp = json.loads(stamp_path.read_text())
    except (OSError, ValueError):
        stamp = None
    matches = isinstance(stamp, dict) and stamp.get("build_key") == build_key
    if skip_build and not matches:
        raise ValueError(f"--skip-build requires a matching build stamp: {stamp_path}")
    return matches


def write_build_stamp(stamp_path: Path, build_key: str, *, target: str, bundle_id: str) -> None:
    stamp_path.parent.mkdir(parents=True, exist_ok=True)
    stamp_path.write_text(
        json.dumps(
            {
                "build_key": build_key,
                "target": target,
                "bundle_id": bundle_id,
                "built_at": time.time(),
            },
            indent=2,
        )
        + "\n"
    )


def _cached_profile_app(platform: str, profile: str, build_key: str = "") -> Path:
    # Flutter simulator log filtering requires the original .app basename.
    name = "Runner.app" if platform == "ios" else "Vizor.app"
    return ROOT / "build" / platform / "e2e-cache" / profile / build_key / name


def _copy_app_bundle_cow(src: Path, dst: Path) -> None:
    result = subprocess.run(["cp", "-cR", str(src), str(dst)], capture_output=True)
    if result.returncode:
        # A partially copied destination would nest the bundle on retry.
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(src, dst, symlinks=True)


def publish_bundle(src: Path, app: Path, key: str, *, target: str, bundle_id: str) -> Path:
    """Atomically switch the key to a complete generation, including on force-build."""
    profile = app.parent.parent
    profile.mkdir(parents=True, exist_ok=True)
    generation = Path(tempfile.mkdtemp(prefix=f".{key}-", dir=profile))
    pointer = profile / (generation.name + ".link")
    try:
        _copy_app_bundle_cow(src, generation / app.name)
        write_build_stamp(generation / "stamp.json", key, target=target, bundle_id=bundle_id)
        pointer.symlink_to(generation.name, target_is_directory=True)
        pointer.replace(app.parent)
    except BaseException:
        pointer.unlink(missing_ok=True)
        shutil.rmtree(generation)
        raise
    # An in-flight drive keeps its own path if another build replaces the key.
    return generation / app.name
