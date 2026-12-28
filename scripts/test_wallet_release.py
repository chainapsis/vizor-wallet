"""Regression checks for Wallet production sources and native exports."""
from pathlib import Path
import subprocess
import tempfile
import unittest

import verify_wallet_release as release


class WalletReleaseTest(unittest.TestCase):
    def test_product_checkout(self):
        release.check_sources()
        release.check_dependencies()

    def test_app_and_inactive_build_options_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            base = {"rust/Cargo.toml": '[package]\nname = "wallet"', "pubspec.yaml": "name: wallet"}
            for path, text in base.items():
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                (root / path).write_text(text)
            guard = root / "scripts/vault-e2e/authority.py"
            guard.parent.mkdir(parents=True)
            guard.write_text('assert "qr-signing-bench" not in peer + product')
            release.check_sources(root)
            for path, text in [
                ("scripts/vault-e2e/run.sh", "cargo build --features qr-signing-bench"),
                ("bench/pubspec.yaml", "name: experiment"),
                ("rust/Cargo.toml", "[features]\nqr-signing-bench = []"),
                ("ios/Release.xcconfig", "VIZOR_QR_BENCH_TARGET=walletbench"),
                ("android/build.gradle", 'jniLibs.srcDir("benchLibs")'),
                ("rust/src/lib.rs", 'pub extern "C" fn qr_bench_free() {}'),
            ]:
                with self.subTest(path=path):
                    file = root / path
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.write_text(text)
                    with self.assertRaisesRegex(ValueError, "Unexpected benchmark"):
                        release.check_sources(root)
                    if path in base:
                        file.write_text(base[path])
                    else:
                        file.unlink()

    def test_sources_with_nothing_to_scan_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            with self.assertRaisesRegex(ValueError, "No product sources"):
                release.check_sources(root)
            (root / "pubspec.yaml").write_text("name: wallet")
            with self.assertRaisesRegex(ValueError, "rust/Cargo.toml"):
                release.check_sources(root)

    def test_host_authorization_cannot_be_a_product_dependency(self):
        wallet = "rust_lib_zcash_wallet v0.1.0\n"
        release.check_graph(wallet)
        for edge in ["vizor-vault-store v0.1.0", 'vizor-vault-store feature "test-authorization"',
                     'vizor-vault-protocol feature "qr-signing-bench"']:
            with self.subTest(edge=edge), \
                    self.assertRaisesRegex(ValueError, "Unexpected production dependency"):
                release.check_graph(wallet + edge)
        for graph in ["", "other v1.0.0\n"]:
            with self.subTest(graph=graph), \
                    self.assertRaisesRegex(ValueError, "Missing Wallet package"):
                release.check_graph(graph)

    def test_exports_require_wallet_and_exclude_both_bench_symbols(self):
        for prefix in ["", "_"]:
            wallet = f"0000 T {prefix}zcash_nu7_activation_height\n"
            release.check_symbols(wallet)
            for symbol in ["qr_bench", "qr_bench_free"]:
                with self.subTest(symbol=symbol, prefix=prefix), self.assertRaises(ValueError):
                    release.check_symbols(wallet + f"0010 T {prefix}{symbol}\n")
        with self.assertRaises(ValueError):
            release.check_symbols(wallet + "_qr_bench_free in wallet.o\n")
        with self.assertRaises(ValueError):
            release.check_symbols(wallet + "0010 T _ZN17vizor_vault_store17synthetic_account\n")
        with self.assertRaises(ValueError):
            release.check_symbols("                 U _zcash_nu7_activation_height\n")


if __name__ == "__main__":
    unittest.main()
