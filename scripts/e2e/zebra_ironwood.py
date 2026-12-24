"""Run pre-NU6.3 fixtures on a private Zakura or Zebra chain. Invoked by run-suite.sh."""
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

from e2e_report import SuiteReport
from e2e_scenarios import FIRST_ACCOUNT_UA
from nu7_regtest_driver import DriverHandler
from regtest_chain import BACKENDS, ROOT, ActivationSchedule, Zebra, chain, rpc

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
def driver(env, url, gift_binary, gift_db, *, nu7=False):
    class Handler(DriverHandler):
        repo_root = ROOT
        activate_through = "NU7" if nu7 else "NU6.3"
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


def run_flutter(case, udid, env, gift_binary, private, suite):
    def run(*args):
        subprocess.run(args, env=env, check=True)

    suite.stage("funding")
    activation = env["VIZOR_E2E_NU63"]
    port = env["VIZOR_E2E_RPC_PORT"]
    url = "http://127.0.0.1:" + env["VIZOR_E2E_LWD_PORT"]
    gift_db = None
    nu7 = case == "migration-nu7"
    addresses = [FIRST_ACCOUNT_UA]
    confirmations = "10"
    amount = {"gift": 150_000_000, "restart": 123_000_000, "voting": 13_000_000}.get(case)
    if nu7:
        # 0.0105 ZEC clears only the NU7 fee gate.
        value = Decimal(env.get("E2E_ORCHARD_FUNDING_AMOUNT") or "0.0105") * 100_000_000
        if not value.is_finite() or value <= 0 or value != value.to_integral_value():
            raise ValueError("Expected a positive ZEC amount with at most eight decimals")
        amount = int(value)
        confirmations = env.get("E2E_ORCHARD_FUNDING_CONFIRMATIONS") or "10"
        count = int(env.get("E2E_ORCHARD_FUNDING_NOTE_COUNT") or 1)
        if not 1 <= count <= 500:
            raise ValueError("Expected between 1 and 500 Orchard notes")
        if count > 1:
            binary = build("regtest_wallet_addresses", "--manifest-path", "rust/Cargo.toml", "--example")
            mnemonic = ("winter shiver fetch refuse absurd mail pistol eight market lounge manual "
                        "roast miracle ethics found child scare curve congress renew salute pig better used")
            addresses = json.loads(subprocess.check_output([binary, mnemonic, str(count)], env=env))[
                "unifiedAddresses"]
    if case == "gift":
        gift_db = str(private / "funder.db")
        result = subprocess.check_output([gift_binary, "prepare", gift_db], env=env)
        addresses = json.loads(result)["addresses"]
        if len(addresses) != 3 or len(set(addresses)) != 3:
            raise ValueError("Gift onboarding needs three independent Orchard notes")
    run("scripts/nu7-regtest/fund-orchard.py", "--funder", env["VIZOR_E2E_ORCHARD_FUNDER"],
        "--amount-zatoshi", str(amount), "--confirmations", confirmations, *addresses)
    if case == "gift":
        run("scripts/nu7-regtest/mine.sh", str(int(activation) - rpc(port, "getblockcount")))
        if rpc(port, "getblockcount") != int(activation):
            raise RuntimeError("Gift onboarding requires an active Ironwood chain")

    device = "macos" if case == "voting" else udid
    with driver(env, url, gift_binary, gift_db, nu7=nu7) as driver_url:
        defines = {
            "VIZOR_FORM_FACTOR": "desktop" if device == "macos" else "mobile",
            "ZCASH_DEFAULT_NETWORK": "regtest",
            "ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT": activation,
            "ZCASH_REGTEST_NU7_ACTIVATION_HEIGHT": env["VIZOR_E2E_NU7"],
            "ZCASH_E2E_LIGHTWALLETD_URL": url,
            "ZCASH_E2E_DRIVER_URL": driver_url,
            "ZCASH_E2E_ZCASHD_RPC_URL": f"http://127.0.0.1:{port}",
            "ZCASH_E2E_BIRTHDAY_HEIGHT": "2",
            "VIZOR_E2E_HIDDEN_WINDOW": env.get("VIZOR_E2E_HIDDEN_WINDOW", "true"),
        }
        # Voting setup runs on macOS even when the vote itself runs on iOS.
        # Match the voting app's Keychain access while the Mac is locked.
        if device == "macos" and (nu7 or case == "voting"):
            defines["ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN"] = "true"

        def test(name, *args):
            target = f"integration_test/regtest_{name}_test.dart"
            if nu7:
                target = env.get("E2E_TEST_FILE") or target
            suite.stage("flutter_test", phase=name)
            run("fvm", "flutter", "test", target, "-d", device, *args,
                *(f"--dart-define={key}={value}" for key, value in defines.items()))

        if nu7:
            defines.update(ZCASH_E2E_ORCHARD_FUNDING_ZATOSHI=str(amount),
                           ZCASH_E2E_ORCHARD_FUNDING_NOTE_COUNT=str(len(addresses)),
                           ZCASH_E2E_ORCHARD_FUNDING_TX_COUNT="1",
                           ZCASH_FAST_TESTNET_MIGRATION=env.get("E2E_FAST_TESTNET_MIGRATION", "false"))
            test("ironwood_migration" if device == "macos" else "mobile_ironwood_migration")
        elif case == "gift":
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
                suite.stage("post_mine", phase="mobile_ironwood_background_restart_prepare")
                run("scripts/nu7-regtest/mine.sh", str(count))
            test("mobile_ironwood_background_restart_resume")
        else:
            defines.update(ZCASH_E2E_ORCHARD_FUNDING_ZATOSHI=str(amount),
                           ZCASH_E2E_ORCHARD_FUNDING_NOTE_COUNT="1",
                           ZCASH_E2E_ORCHARD_FUNDING_TX_COUNT="1")
            test("voting_ironwood_setup")
    if case == "voting":
        # The snapshot, PIR export and voting app must all see the setup chain.
        suite.stage("voting")
        run("scripts/e2e/flutter-macos-regtest-voting.sh", "--on-chain")


def execute(case, udid=None, *, backends=(Zebra,)):
    suite = SuiteReport(ROOT, "ironwood", [b.name for b in backends], [case])
    print(f"[ironwood] live report: {suite.path}", flush=True)
    with suite.running():
        if case == "voting":
            suite.stage("voting_build_deps")
            subprocess.run(["scripts/e2e/flutter-macos-regtest-voting.sh", "--build-deps"], check=True)
        for backend in backends:
            with suite.case(backend.name, case) as (directory, entry):
                _execute_case(case, udid, backend, directory, entry, suite)


def _execute_case(case, udid, backend, directory, entry, suite):
    suite.stage("build_fixtures")
    nu7_height = 1000
    if case == "migration-nu7":
        nu7_height = int(os.getenv("NU7_REGTEST_NU7_HEIGHT") or 520)
        udid = udid or os.getenv("FLUTTER_DEVICE") or "macos"
    schedule = ActivationSchedule(nu63=500, nu7=nu7_height)
    schedule.validate_backend(backend.name, ironwood=True)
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

    project = entry["compose_project"]
    suite.stage("chain_setup")
    with chain(backend, directory, project=project, ironwood_schedule=schedule,
               timings=entry["timings"], on_stage=suite.stage, on_failure=suite.record_failure) as endpoints:
        env = {**os.environ, **endpoints}
        env.update(COMPOSE_PROJECT_NAME=project, LIGHTWALLETD_HOST="127.0.0.1",
                   NU7_REGTEST_RUN_DIR=str(directory),
                   NU7_REGTEST_ZEBRA_CONFIG=str(directory / "zebrad.toml"),
                   ZAKURA_REGTEST_CONFIG=str(directory / "zakura.toml"),
                   ZAKURA_REGTEST_LIGHTWALLETD_PORT=endpoints["VIZOR_E2E_LWD_PORT"],
                   NU7_REGTEST_NU63_HEIGHT=endpoints["VIZOR_E2E_NU63"],
                   NU7_REGTEST_NU7_HEIGHT=endpoints["VIZOR_E2E_NU7"],
                   NU7_REGTEST_RPC_PORT=endpoints["VIZOR_E2E_RPC_PORT"],
                   NU7_REGTEST_LIGHTWALLETD_PORT=endpoints["VIZOR_E2E_LWD_PORT"],
                   VIZOR_E2E_ORCHARD_FUNDER=signer)
        if rust_test:
            suite.stage("rust_test")
            subprocess.run([rust_test, "--ignored", "--nocapture", "--test-threads=1"],
                           env=env, check=True)
        else:
            with tempfile.TemporaryDirectory(dir=directory) as private:
                run_flutter(case, udid, env, gift_binary, Path(private), suite)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("case", choices=(*RUST_CASES, "restart", "gift", "voting", "migration-nu7"))
    parser.add_argument("--udid")
    parser.add_argument("--backends", default=os.getenv("E2E_BACKENDS") or "zebra")
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args()
    backends = list(dict.fromkeys(name.strip() for name in args.backends.split(",")))
    if any(name not in BACKENDS for name in backends):
        parser.error("--backends expects zakura, zebra or both separated by a comma")
    if args.quiet:
        os.nice(max(0, 10 - os.getpriority(os.PRIO_PROCESS, 0)))
        os.environ.setdefault("CARGO_BUILD_JOBS", "2")
    if args.case in ("restart", "gift") and not args.udid:
        parser.error("iOS scenarios require a simulator --udid")
    os.chdir(ROOT)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    execute(args.case, args.udid, backends=[BACKENDS[name] for name in backends])
