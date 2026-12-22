"""Run pre-NU6.3 fixtures on a fresh Zebra chain. Invoked by run-suite.sh."""
import argparse
from contextlib import contextmanager
from decimal import Decimal
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import threading
import uuid

from e2e_scenarios import FIRST_ACCOUNT_UA
from nu7_regtest_driver import DriverHandler
from regtest_chain import ROOT, Zebra, chain, rpc

RUST_CASES = ("migration", "confirmation-timing", "gift-card-claim")


def build(name, *options):
    output = subprocess.check_output(
        ["cargo", "build", "--quiet", "--locked", "--message-format=json-render-diagnostics",
         *options, name], text=True)
    for line in output.splitlines():
        item = json.loads(line)
        if item.get("executable") and item["target"]["name"] == name:
            return item["executable"]
    raise RuntimeError(f"Cargo did not produce {name}")


@contextmanager
def driver(env, url, gift_binary, gift_db):
    class Handler(DriverHandler):
        repo_root = ROOT
        activate_through = "NU6.3"
        lightwalletd_url = url
        gift_funder_binary = gift_binary
        gift_funder_db = gift_db

    Handler.env = env
    with ThreadingHTTPServer(("127.0.0.1", int(env.get("E2E_DRIVER_PORT") or 0)), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.1,))
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            thread.join()


def run_flutter(case, udid, env, gift_binary, private):
    def run(*args):
        subprocess.run(args, env=env, check=True)

    activation = env["VIZOR_E2E_NU63"]
    port = env["VIZOR_E2E_RPC_PORT"]
    url = "http://127.0.0.1:" + env["VIZOR_E2E_LWD_PORT"]
    gift_db = None
    addresses = [FIRST_ACCOUNT_UA]
    if case == "gift":
        gift_db = str(private / "funder.db")
        result = subprocess.check_output([gift_binary, "prepare", gift_db], env=env)
        addresses = json.loads(result)["addresses"]
        if len(addresses) != 3 or len(set(addresses)) != 3:
            raise ValueError("Gift onboarding needs three independent Orchard notes")
    amount = {"gift": 150_000_000, "restart": 123_000_000, "voting": 13_000_000}[case]
    run("scripts/nu7-regtest/fund-orchard.py", "--funder", env["VIZOR_E2E_ORCHARD_FUNDER"],
        "--amount-zatoshi", str(amount), "--confirmations", "10", *addresses)
    if case == "gift":
        run("scripts/nu7-regtest/mine.sh", str(int(activation) - rpc(port, "getblockcount")))
        if rpc(port, "getblockcount") != int(activation):
            raise RuntimeError("Gift onboarding requires an active Ironwood chain")

    with driver(env, url, gift_binary, gift_db) as driver_url:
        defines = {
            "VIZOR_FORM_FACTOR": "desktop" if case == "voting" else "mobile",
            "ZCASH_DEFAULT_NETWORK": "regtest",
            "ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT": activation,
            "ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT": env["VIZOR_E2E_NU7"],
            "ZCASH_E2E_LIGHTWALLETD_URL": url,
            "ZCASH_E2E_DRIVER_URL": driver_url,
            "ZCASH_E2E_ZCASHD_RPC_URL": f"http://127.0.0.1:{port}",
            "ZCASH_E2E_BIRTHDAY_HEIGHT": "2",
            "VIZOR_E2E_HIDDEN_WINDOW": env.get("VIZOR_E2E_HIDDEN_WINDOW", "true"),
        }

        def test(name, *args):
            run("fvm", "flutter", "test", f"integration_test/regtest_{name}_test.dart",
                "-d", "macos" if case == "voting" else udid, *args,
                *(f"--dart-define={key}={value}" for key, value in defines.items()))

        if case == "gift":
            defines.update(VIZOR_PAYMENT_LINK_REGTEST_ENABLED="true",
                           VIZOR_DEEPLINK_BASE_URL=env.get("VIZOR_DEEPLINK_BASE_URL")
                           or "https://link-dev.vizor.cash")
            test("mobile_gift_onboarding", "--tags", "mobile", "--run-skipped")
        elif case == "restart":
            count = int(env.get("E2E_MINE_BETWEEN_PHASES") or 0)
            if count < 0:
                raise ValueError("E2E_MINE_BETWEEN_PHASES must be nonnegative")
            # Preserve the installed app and its Keychain across both launches.
            test("mobile_ironwood_background_restart_prepare", "--no-uninstall")
            if count:
                run("scripts/nu7-regtest/mine.sh", str(count))
            test("mobile_ironwood_background_restart_resume")
        else:
            defines.update(ZCASH_E2E_ORCHARD_FUNDING_ZATOSHI=str(amount),
                           ZCASH_E2E_ORCHARD_FUNDING_NOTE_COUNT="1",
                           ZCASH_E2E_ORCHARD_FUNDING_TX_COUNT="1")
            test("voting_ironwood_setup")
    if case == "voting":
        # The snapshot, PIR export and voting app must all see the setup chain.
        run("scripts/e2e/flutter-macos-regtest-voting.sh", "--on-zebra")


def execute(case, udid=None):
    if case == "restart" and Decimal(os.getenv("E2E_ORCHARD_FUNDING_AMOUNT") or "1.23") != Decimal("1.23"):
        raise ValueError("The restart test asserts a balance of 1.23 ZEC")
    signer = build("regtest_orchard_funder", "--manifest-path",
                   "rust/examples/regtest-orchard-funder/Cargo.toml", "--bin")
    gift_binary = rust_test = None
    if case == "gift":
        gift_binary = build("regtest_gift_funder", "--manifest-path", "rust/Cargo.toml", "--example")
    elif case in RUST_CASES:
        rust_test = build("ironwood_regtest_" + case.replace("-", "_"), "--manifest-path",
                          "rust/Cargo.toml", "--features", "regtest-tests", "--test")

    project = f"vizor-{uuid.uuid4().hex}-1"
    directory = ROOT / ".regtest-logs" / project
    directory.mkdir(mode=0o700, parents=True)
    with chain(Zebra, directory, project=project, pre_activation=True) as endpoints:
        env = {**os.environ, **endpoints}
        env.update(COMPOSE_PROJECT_NAME=project, LIGHTWALLETD_HOST="127.0.0.1",
                   NU7_REGTEST_RUN_DIR=str(directory),
                   NU7_REGTEST_ZEBRA_CONFIG=str(directory / "zebrad.toml"),
                   NU7_REGTEST_NU63_HEIGHT=endpoints["VIZOR_E2E_NU63"],
                   NU7_REGTEST_NU7_HEIGHT=endpoints["VIZOR_E2E_NU7"],
                   NU7_REGTEST_RPC_PORT=endpoints["VIZOR_E2E_RPC_PORT"],
                   NU7_REGTEST_LIGHTWALLETD_PORT=endpoints["VIZOR_E2E_LWD_PORT"],
                   VIZOR_E2E_ORCHARD_FUNDER=signer)
        if rust_test:
            subprocess.run([rust_test, "--ignored", "--nocapture", "--test-threads=1"],
                           env=env, check=True)
        else:
            with tempfile.TemporaryDirectory(dir=directory) as private:
                run_flutter(case, udid, env, gift_binary, Path(private))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("case", choices=(*RUST_CASES, "restart", "gift", "voting"))
    parser.add_argument("--udid")
    args = parser.parse_args()
    if args.case in ("restart", "gift") and not args.udid:
        parser.error("iOS scenarios require a simulator --udid")
    os.chdir(ROOT)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    execute(args.case, args.udid)
