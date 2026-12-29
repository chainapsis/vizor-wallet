"""Exercise the local simulator cache without compiling or running a peer."""
import hashlib
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import cache_key


class SimulatorCacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.cache = Path(temp.name)
        keys = patch.object(cache_key, "source_key", side_effect=lambda root: root.name)
        self.key = keys.start()
        self.addCleanup(keys.stop)
        cargo = patch.object(cache_key.subprocess, "run", side_effect=self.fake_cargo)
        self.cargo = cargo.start()
        self.addCleanup(cargo.stop)
        self.barrier = None

    def fake_cargo(self, argv, *, cwd, check):
        target = Path(argv[argv.index("--target-dir") + 1])
        binary = target / "debug" / "vault-sim"
        binary.parent.mkdir(parents=True, exist_ok=True)
        binary.write_bytes(cwd.name.encode())
        binary.chmod(0o755)
        if self.barrier:
            # Both builds have written before either installer can copy.
            self.barrier.wait(timeout=5)

    def install(self, name):
        key = cache_key.ensure_simulator(Path(name), self.cache)
        self.assertEqual(key, name)
        entry = self.cache / ("sim-" + key)
        self.assertEqual((entry / "vault-sim").read_bytes(), name.encode())
        digest = hashlib.sha256(name.encode()).hexdigest()
        self.assertEqual((entry / "vault-sim.sha256").read_text(), digest + "\n")
        return entry

    def test_interleaved_builds_keep_their_own_bytes(self):
        self.barrier = threading.Barrier(2)
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(self.install, ["one", "two"]))
        self.barrier = None
        self.install("one")
        self.install("two")
        self.assertEqual(self.cargo.call_count, 2)

    def test_rebuild_after_tamper_or_lost_receipt(self):
        entry = self.install("one")
        receipt = entry / "vault-sim.sha256"
        (entry / "vault-sim").write_bytes(b"two")
        self.install("one")
        receipt.write_text("0" * 64 + "\n")
        self.install("one")
        receipt.unlink()
        self.install("one")
        self.assertEqual(self.cargo.call_count, 4)

    def test_symlinks_are_never_accepted_or_overwritten(self):
        entry = self.install("one")
        for path in [entry / "vault-sim", entry / "vault-sim.sha256", entry]:
            with self.subTest(path=path):
                original = path.rename(path.with_suffix(".original"))
                path.symlink_to(original)
                with self.assertRaises(ValueError):
                    cache_key.ensure_simulator(Path("one"), self.cache)
                self.assertTrue(path.is_symlink())
                path.unlink()
                original.rename(path)
        self.assertEqual(self.cargo.call_count, 1)

    def test_source_change_prevents_publication(self):
        self.key.side_effect = ["one", "changed"]
        with self.assertRaisesRegex(ValueError, "source changed"):
            cache_key.ensure_simulator(Path("one"), self.cache)
        self.assertFalse((self.cache / "sim-one/vault-sim").exists())


if __name__ == "__main__":
    unittest.main()
