import unittest

from bonsai_fork_config import build_settings


class ForkConfigTest(unittest.TestCase):
    def setUp(self):
        self.manifest = {
            "schemaVersion": 1,
            "network": {
                "kind": "testnet-fork", "chain": "test", "name": "Preview",
                "nu8Height": 500, "upgrades": [{"name": "NU8", "height": 500}],
            },
            "endpoints": {
                "grpc": "https://wallet.example:443",
                "explorer": "https://explorer.example",
            },
        }

    def test_fork_supplies_both_endpoints_and_the_activation_height(self):
        config = build_settings(self.manifest, "Preview")
        self.assertEqual(config["VIZOR_BONSAI_LIGHTWALLETD_URL"], "https://wallet.example:443")
        self.assertEqual(config["VIZOR_BONSAI_EXPLORER_HOST"], "explorer.example")
        self.assertEqual(config["ZCASH_TESTNET_BONSAI_ACTIVATION_HEIGHT"], "500")
        self.assertEqual(config["ZCASH_DEFAULT_NETWORK"], "test")

    def test_old_fork_manifest_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "requested name"):
            build_settings(self.manifest, "NextPreview")

    def test_conflicting_activation_schedule_is_rejected(self):
        self.manifest["network"]["nu8Height"] += 1
        with self.assertRaisesRegex(ValueError, "upgrade schedule"):
            build_settings(self.manifest, "Preview")


if __name__ == "__main__":
    unittest.main()
