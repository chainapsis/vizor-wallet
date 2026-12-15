#!/usr/bin/env python3
"""Runs the NU8 property matrix across app refs (plan B6) and reports it.

  scripts/e2e/matrix.py run e2e/matrix/main.toml e2e/matrix/bonsai.toml
  scripts/e2e/matrix.py report ~/.cache/vizor-e2e/matrix/<run> [--diff main/rust bonsai/rust]
  scripts/e2e/matrix.py manifests --out DIR [--refs REF...]   # main, bonsai, open nu8 PRs

A manifest names one app ref and what to run against it:

  name = "bonsai"                  # column name; defaults to the file name
  [app]
  ref = "origin/bonsai"            # any commit-ish, or "worktree" for this checkout as is
  features = ["bonsai-regtest"]    # optional; added automatically when non-default
  overlay = "e2e/matrix/overlays/v0.0.69"   # optional; copied over the harness
  [app.patch]                      # optional cargo [patch.crates-io] paths
  zakura-client-sqlite = "/abs/path/to/zcash_client_sqlite"
  [rust.steps]                     # optional; replaces RUST_STEPS for this ref
  [env]                            # optional; extra environment for every layer
  NU8_REGTEST_WALLET_NU8 = "rpc"
  U-HOLD-A4 = ["A-4 send at tip \\d+: refused", "A-4 shield at tip \\d+: refused"]
  [chain]
  lane = 6                         # chain and desktop lane, 0-9
  nu63 = 2
  nu7 = 2
  nu8 = 300
  [run]
  layers = ["rust", "linux"]       # rust: nu8_regtest_upgrade; linux: NU8 smoke bundle

For each manifest the runner:

1. adds a detached worktree for the ref under ~/src/wallets/vizor-wallet.matrix/,
2. copies the harness from this checkout into it, so every ref runs the current
   scenarios, then the manifest's overlay: a ref whose API differs (an in-field
   tag) keeps its adapted test there,
3. writes an untracked rust/.cargo/config.toml for [app.patch],
4. runs each layer: the Rust crossing test, and the Linux smoke scenario from a
   bundle cached under ~/.cache/vizor-e2e/apps/<key>/,
5. writes results.jsonl with every pin in each record.

`report` merges the runs into one table: a row per property, a column per
(manifest, layer). `--diff A B` lists only the properties whose status differs.
Manifests run one after another; give them distinct lanes to rerun cells in parallel
by hand.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import tomllib
from pathlib import Path

HARNESS = Path(__file__).resolve().parents[2]
WORKTREES = Path(os.environ.get("VIZOR_E2E_WORKTREES", Path.home() / "src" / "wallets" / "vizor-wallet.matrix"))
CACHE = Path(os.environ.get("VIZOR_E2E_HOME", Path.home() / ".cache" / "vizor-e2e"))
MIN_FREE_GB = int(os.environ.get("VIZOR_E2E_MIN_FREE_GB", "40"))
# Files copied onto every ref. Directories copy whole.
HARNESS_FILES = [
    "scripts/nu8-regtest",
    "scripts/e2e/linux-lane.sh",
    "scripts/e2e/nu8-boundary-smoke.sh",
    "scripts/e2e/nu8-boundary-send.sh",
    "scripts/e2e/nu8-bundle-lanes.sh",
    "rust/tests/nu8_regtest",
    "rust/tests/nu8_regtest_upgrade.rs",
    "rust/tests/nu8_regtest_migration.rs",
    "integration_test/e2e",
]
SMOKE_TARGET = "integration_test/e2e/nu8_boundary_smoke_test.dart"
SMOKE_DEFINES = ["--dart-define=ZCASH_DEFAULT_NETWORK=regtest"]
# Step lines that rust/tests/nu8_regtest_upgrade.rs prints, mapped to properties.
# Unanchored: with --nocapture the first line follows cargo's "test ... " on one line.
RUST_STEPS = [
    ("U-FUND", r"nu8: funded at tip"),
    ("U-A12-SEND", r"nu8: A-12 send .* branch 0x77190ad9"),
    ("U-HOLD-A4", r"nu8: tip A-4: send and shielding refused"),
    ("U-HOLD-A3", r"nu8: tip A-3: send and shielding refused"),
    ("U-HOLD-A2", r"nu8: tip A-2: send and shielding refused"),
    ("U-A1-EDGE", r"nu8: A-1 send .* on branch 0x42e13092, mined in block A"),
    ("U-AFTER-A", r"nu8: A\+5 send .* on branch 0x42e13092"),
    ("U-RESYNC", r"nu8: re-sync kept balance"),
]


def sh(cmd, cwd=None, env=None, log=None, check=True):
    """Runs a command; with log, streams its output into that file."""
    if log:
        with open(log, "a") as out:
            out.write(f"$ {' '.join(map(str, cmd))}\n")
            out.flush()
            result = subprocess.run(cmd, cwd=cwd, env=env, stdout=out, stderr=subprocess.STDOUT)
    else:
        result = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if check and result.returncode != 0:
        detail = "" if log else (result.stderr or result.stdout).strip()
        raise RuntimeError(f"{' '.join(map(str, cmd))} failed ({result.returncode}) {detail}")
    return result


def git(*args, cwd=HARNESS):
    return sh(["git", *args], cwd=cwd).stdout.strip()


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        for block in iter(lambda: source.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def harness_digest():
    digest = hashlib.sha256()
    for item in HARNESS_FILES:
        root = HARNESS / item
        paths = sorted(p for p in root.rglob("*") if p.is_file()) if root.is_dir() else [root]
        for path in paths:
            if "__pycache__" in path.parts:
                continue
            digest.update(str(path.relative_to(HARNESS)).encode())
            digest.update(path.read_bytes())
    return digest.hexdigest()


def load_manifest(path):
    data = tomllib.loads(Path(path).read_text())
    data.setdefault("name", Path(path).stem)
    data.setdefault("app", {}).setdefault("ref", "worktree")
    chain = data.setdefault("chain", {})
    chain.setdefault("lane", 0)
    chain.setdefault("nu63", 2)
    chain.setdefault("nu7", 2)
    chain.setdefault("nu8", 300)
    data.setdefault("run", {}).setdefault("layers", ["rust"])
    return data


def prepare_worktree(manifest, log):
    ref = manifest["app"]["ref"]
    if ref == "worktree":
        return HARNESS, git("rev-parse", "HEAD") + "+harness"
    sha = git("rev-parse", f"{ref}^{{commit}}")
    path = WORKTREES / f"{manifest['name']}-{sha[:9]}"
    if not path.exists():
        WORKTREES.mkdir(parents=True, exist_ok=True)
        # A ref costs about 13 GB for the Rust layer and 30 GB with the Linux layer.
        free_gb = shutil.disk_usage(WORKTREES).free / 1e9
        if free_gb < MIN_FREE_GB:
            others = ", ".join(sorted(p.name for p in WORKTREES.iterdir())) or "none"
            raise RuntimeError(
                f"{free_gb:.0f} GB free, need {MIN_FREE_GB}; remove an old matrix worktree "
                f"with `git worktree remove --force` ({others})")
        sh(["git", "worktree", "add", "--detach", str(path), sha], cwd=HARNESS, log=log)
    elif git("rev-parse", "HEAD", cwd=path) != sha:
        raise RuntimeError(f"{path} is not at {sha}; remove it or rename the manifest")
    for item in HARNESS_FILES:
        source, target = HARNESS / item, path / item
        if source.is_dir():
            shutil.rmtree(target, ignore_errors=True)
            shutil.copytree(source, target, ignore=shutil.ignore_patterns("__pycache__"))
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    overlay = manifest["app"].get("overlay")
    if overlay:
        shutil.copytree(HARNESS / overlay, path, dirs_exist_ok=True)
    patch = manifest["app"].get("patch") or {}
    config = path / "rust" / ".cargo" / "config.toml"
    if patch:
        config.parent.mkdir(parents=True, exist_ok=True)
        lines = ["[patch.crates-io]"] + [f'{name} = {{ path = "{where}" }}' for name, where in patch.items()]
        config.write_text("\n".join(lines) + "\n")
    return path, sha


def cargo_features(path, manifest):
    features = list(manifest["app"].get("features") or [])
    cargo = tomllib.loads((path / "rust" / "Cargo.toml").read_text())
    declared = cargo.get("features", {})
    if "bonsai-regtest" in declared and "bonsai-regtest" not in declared.get("default", []):
        features.append("bonsai-regtest")
    return sorted(set(features))


def pins(manifest, sha, path, features):
    chain = manifest["chain"]
    zakurad = os.environ.get("ZAKURAD", str(Path.home() / "src/valar/zakura.e2e/target/release/zakurad"))
    ztreamerd = os.environ.get("ZTREAMERD", str(Path.home() / "src/valar/ztreamer/target/release/ztreamerd"))
    flutter = sh(["fvm", "flutter", "--version", "--machine"], cwd=path, check=False).stdout
    try:
        flutter = json.loads(flutter[flutter.index("{"):]).get("frameworkVersion")
    except (ValueError, json.JSONDecodeError):
        flutter = None
    return {
        "manifest": manifest["name"],
        "app_ref": manifest["app"]["ref"],
        "app_sha": sha,
        "features": features,
        "patch": manifest["app"].get("patch") or {},
        "heights": {"nu63": chain["nu63"], "nu7": chain["nu7"], "nu8": chain["nu8"]},
        "lane": chain["lane"],
        "zakurad_sha256": sha256_file(zakurad) if Path(zakurad).exists() else None,
        "ztreamerd_sha256": sha256_file(ztreamerd) if Path(ztreamerd).exists() else None,
        "flutter": flutter,
        "harness_sha256": harness_digest(),
        "env": manifest.get("env") or {},
        "host": socket.gethostname(),
    }


def lane_env(manifest):
    chain = manifest["chain"]
    env = dict(os.environ)
    env.update({
        "NU8_REGTEST_LANE": str(chain["lane"]),
        "NU8_REGTEST_NU63_HEIGHT": str(chain["nu63"]),
        "NU8_REGTEST_NU7_HEIGHT": str(chain["nu7"]),
        "NU8_REGTEST_NU8_HEIGHT": str(chain["nu8"]),
    })
    env.update({key: str(value) for key, value in (manifest.get("env") or {}).items()})
    return env


def run_rust(manifest, path, features, log):
    args = ["scripts/nu8-regtest/run-rust-test.sh"]
    if features:
        args += ["--features", ",".join(features)]
    started = time.time()
    result = sh(args, cwd=path, env=lane_env(manifest), log=log, check=False)
    text = Path(log).read_text()
    records = []
    steps = (manifest.get("rust") or {}).get("steps")
    for prop, patterns in (steps.items() if steps else RUST_STEPS):
        patterns = [patterns] if isinstance(patterns, str) else patterns
        found = all(re.search(pattern, text, re.M) for pattern in patterns)
        records.append({"property": prop, "status": "pass" if found else "not_reached"})
    panic = re.search(r"panicked at ([^\n]+)\n([^\n]+)", text)
    overall = "pass" if re.search(r"^test result: ok\. 1 passed", text, re.M) else "fail"
    evidence = {"seconds": round(time.time() - started), "exit": result.returncode}
    if panic:
        evidence["panic"] = f"{panic.group(1)}: {panic.group(2)}"[:400]
    if overall == "fail":
        # A step after the failure never ran; the failing step is the first not reached.
        for record in records:
            if record["status"] == "not_reached":
                record["status"] = "fail"
                record["evidence"] = evidence
                break
    records.append({"property": "U-RUST-CROSSING", "status": overall, "evidence": evidence})
    sh([str(path / "scripts/nu8-regtest/down.sh"), "--reset"], cwd=path, env=lane_env(manifest), log=log, check=False)
    return records


def app_build_env(manifest, features):
    """Environment for the app build. cargokit builds default features, and bonsai's
    cargokit adds bonsai-regtest only when VIZOR_BONSAI_REGTEST=1."""
    env = lane_env(manifest)
    if "bonsai-regtest" in features:
        env["VIZOR_BONSAI_REGTEST"] = "1"
    return env


def bundle_key(path, sha, features, overlay=None):
    digest = hashlib.sha256()
    if "bonsai-regtest" in features:
        digest.update(b"VIZOR_BONSAI_REGTEST=1")
    if overlay:
        for file in sorted(p for p in (HARNESS / overlay).rglob("*") if p.is_file()):
            digest.update(str(file.relative_to(HARNESS)).encode())
            digest.update(file.read_bytes())
    tree = git("rev-parse", "HEAD^{tree}", cwd=path)
    dirty = sh(["git", "diff", "HEAD"], cwd=path).stdout
    flutter = sh(["fvm", "flutter", "--version"], cwd=path, check=False).stdout.splitlines()[:1]
    for part in [tree, dirty, harness_digest(), *flutter, SMOKE_TARGET, *SMOKE_DEFINES, *features]:
        digest.update(part.encode())
    return digest.hexdigest()[:20]


def run_linux(manifest, path, sha, features, log):
    key = bundle_key(path, sha, features, manifest["app"].get("overlay"))
    cached = CACHE / "apps" / key / "bundle"
    records = []
    if not cached.exists():
        started = time.time()
        sh(["fvm", "flutter", "pub", "get"], cwd=path, log=log, check=False)
        build = sh(["fvm", "flutter", "build", "linux", "--debug", "-t", SMOKE_TARGET, *SMOKE_DEFINES],
                   cwd=path, env=app_build_env(manifest, features), log=log, check=False)
        if build.returncode != 0:
            return [{"property": "L-BUILD-LINUX", "status": "fail",
                     "evidence": {"seconds": round(time.time() - started), "key": key}}]
        cached.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(path / "build/linux/x64/debug/bundle", cached, symlinks=True)
        (cached.parent / "key.json").write_text(json.dumps({"sha": sha, "features": features}) + "\n")
        records.append({"property": "L-BUILD-LINUX", "status": "pass",
                        "evidence": {"seconds": round(time.time() - started), "key": key, "cached": False}})
    else:
        records.append({"property": "L-BUILD-LINUX", "status": "pass", "evidence": {"key": key, "cached": True}})
    results = path / ".e2e-lanes" / "results"
    before = set(results.glob("bundle-*")) if results.exists() else set()
    lane = str(manifest["chain"]["lane"])
    sh(["scripts/e2e/nu8-bundle-lanes.sh", str(cached), lane], cwd=path, env=lane_env(manifest), log=log, check=False)
    new = sorted(set(results.glob("bundle-*")) - before)
    found = False
    for run in new:
        record_file = run / f"lane-{lane}" / "results.jsonl"
        if record_file.exists():
            for line in record_file.read_text().splitlines():
                record = json.loads(line)
                records.append({k: record[k] for k in ("property", "status", "evidence") if k in record})
                found = True
    if not found:
        records.append({"property": "U-SMOKE-01", "status": "fail", "evidence": {"reason": "no record from the app"}})
    sh([str(path / "scripts/nu8-regtest/down.sh"), "--reset"], cwd=path, env=lane_env(manifest), log=log, check=False)
    return records


def cmd_run(args):
    run_dir = Path(args.run_dir) if args.run_dir else CACHE / "matrix" / time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    for manifest_path in args.manifests:
        manifest = load_manifest(manifest_path)
        out = run_dir / manifest["name"]
        out.mkdir(parents=True, exist_ok=True)
        log = out / "run.log"
        print(f"{manifest['name']}: {manifest['app']['ref']} lane {manifest['chain']['lane']}; log {log}", flush=True)
        try:
            path, sha = prepare_worktree(manifest, log)
        except RuntimeError as error:
            print(f"  worktree: {error}", file=sys.stderr)
            continue
        features = cargo_features(path, manifest)
        common = pins(manifest, sha, path, features)
        with open(out / "results.jsonl", "a") as results:
            for layer in manifest["run"]["layers"]:
                runner = {"rust": lambda: run_rust(manifest, path, features, log),
                          "linux": lambda: run_linux(manifest, path, sha, features, log)}.get(layer)
                if runner is None:
                    print(f"  unknown layer {layer}", file=sys.stderr)
                    continue
                for record in runner():
                    record = {"time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                              "layer": layer, **record, "pins": common}
                    results.write(json.dumps(record) + "\n")
                    results.flush()
                    print(f"  {layer:5} {record['property']:16} {record['status']}", flush=True)
    print(f"run: {run_dir}")
    report(run_dir, None)


def load_runs(run_dir):
    cells = {}
    for results in sorted(Path(run_dir).glob("*/results.jsonl")):
        for line in results.read_text().splitlines():
            record = json.loads(line)
            column = f"{record['pins']['manifest']}/{record['layer']}"
            cells.setdefault(record["property"], {})[column] = record
    return cells


def report(run_dir, diff):
    cells = load_runs(run_dir)
    columns = sorted({column for row in cells.values() for column in row})
    if diff:
        columns = list(diff)
    lines = ["| Property | " + " | ".join(columns) + " |", "| --- |" + " --- |" * len(columns)]
    for prop in sorted(cells):
        statuses = [cells[prop].get(column, {}).get("status", "–") for column in columns]
        if diff and len(set(statuses)) == 1:
            continue
        lines.append(f"| {prop} | " + " | ".join(statuses) + " |")
    pins_lines = []
    for column in sorted({c for row in cells.values() for c in row}):
        record = next(row[column] for row in cells.values() if column in row)
        pin = record["pins"]
        pins_lines.append(
            f"- {column}: {pin['app_ref']} {pin['app_sha'][:12]} features={pin['features'] or '-'} "
            f"NU8={pin['heights']['nu8']} zakurad={str(pin['zakurad_sha256'])[:12]} "
            f"ztreamerd={str(pin['ztreamerd_sha256'])[:12]} flutter={pin['flutter']}")
    text = "\n".join(lines + ["", "Pins:", *pins_lines]) + "\n"
    if not diff:
        (Path(run_dir) / "report.md").write_text(text)
    print(text)


def cmd_manifests(args):
    """Writes one manifest per ref: main, bonsai and open same-repository PRs labelled nu8.

    Fork PRs are left out, so a self-hosted runner never builds code from outside the team.
    """
    refs = [(name, ref) for name, ref in (r.split("=", 1) if "=" in r else (re.sub(r"\W+", "-", r), r)
                                          for r in args.refs)] if args.refs else None
    if refs is None:
        git("fetch", "origin", "main", "bonsai")
        refs = [("main", "origin/main"), ("bonsai", "origin/bonsai")]
        listed = sh(["gh", "pr", "list", "--state", "open", "--label", "nu8", "--json",
                     "number,headRefOid,isCrossRepository"], cwd=HARNESS, check=False)
        prs = json.loads(listed.stdout or "[]") if listed.returncode == 0 else []
        for pr in prs:
            if pr["isCrossRepository"]:
                continue
            git("fetch", "origin", pr["headRefOid"])
            refs.append((f"pr-{pr['number']}", pr["headRefOid"]))
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    # Manifests run in turn, but distinct lanes let a person rerun cells side by side.
    lanes = [1, 6, 2, 3, 4, 5, 7, 8, 9]
    for index, (name, ref) in enumerate(refs):
        lane = lanes[index % len(lanes)]
        (out / f"{name}.toml").write_text(
            f'name = "{name}"\n\n[app]\nref = "{ref}"\n\n[chain]\nlane = {lane}\n'
            f'nu63 = 2\nnu7 = 2\nnu8 = 300\n\n[run]\nlayers = ["rust", "linux"]\n')
        print(out / f"{name}.toml")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run", help="run manifests")
    run.add_argument("manifests", nargs="+")
    run.add_argument("--run-dir", help="results directory (default: a new one under the cache)")
    rep = sub.add_parser("report", help="report a run")
    rep.add_argument("run_dir")
    rep.add_argument("--diff", nargs=2, metavar=("COLUMN_A", "COLUMN_B"))
    man = sub.add_parser("manifests", help="write manifests for main, bonsai and open nu8 PRs")
    man.add_argument("--out", required=True)
    man.add_argument("--refs", nargs="*", help="NAME=REF or REF; replaces the default set")
    args = parser.parse_args()
    if args.command == "run":
        cmd_run(args)
    elif args.command == "manifests":
        cmd_manifests(args)
    else:
        report(args.run_dir, args.diff)


if __name__ == "__main__":
    main()
