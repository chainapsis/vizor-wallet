"""Regression checks for FRB's primitive secret-input generation boundary."""
import unittest
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from rust_bridge_secret_inputs import (
    INPUTS,
    check_generated_inputs,
    guard_generated_inputs,
    project_future_factories,
)


def factories():
    return "\n".join(
        f"pub fn {name}({parameter}: {rust_type}) -> "
        "impl std::future::Future<Output = Result<Vec<String>, Error>> "
        "{ async move { todo!() } }"
        for _, name, parameter, rust_type in INPUTS
    )


def bindings():
    return "\n".join(
        f"""fn wire__crate__api__{namespace}__{name}_impl() {{
    HANDLER.wrap_async::<flutter_rust_bridge::for_generated::SseCodec, _, _, _>(
        move || {{
            let api_{parameter} = <{rust_type}>::sse_decode(&mut deserializer);
            move |context| async move {{
                let output = crate::api::{namespace}::{name}(
                    api_{parameter},
                ).await;
            }}
        }}
    );
}}"""
        for namespace, name, parameter, rust_type in INPUTS
    ) + "\nfn next_function() {}\n"


class SecretInputGenerationTests(unittest.TestCase):
    def test_future_signatures_project_to_the_same_async_contract(self):
        projected = project_future_factories(factories())
        self.assertNotIn("impl std::future::Future", projected)
        for _, name, parameter, rust_type in INPUTS:
            self.assertIn(f"pub async fn {name}({parameter}: {rust_type})", projected)
        self.assertEqual(projected.count("-> Result<Vec<String>, Error>"), 5)

    def test_missing_or_duplicate_factory_fails(self):
        for source in [factories().split("\n", 1)[1], factories() + factories()]:
            with self.assertRaises(ValueError):
                project_future_factories(source)

    def test_nonprimitive_factory_input_fails(self):
        with self.assertRaises(ValueError):
            project_future_factories(factories().replace("Vec<u8>", "SecretBytes", 1))

    def test_all_guards_precede_capture_and_transfer_the_original_allocation(self):
        guarded = guard_generated_inputs(bindings())
        check_generated_inputs(guarded)
        self.assertEqual(guarded.count("zeroize::Zeroizing::new("), 5)
        self.assertEqual(guarded.count("std::mem::take("), 5)
        self.assertNotIn("unimplemented!", guarded)

    def test_raw_capture_fails_validation(self):
        with self.assertRaises(ValueError):
            check_generated_inputs(bindings())

    def test_decoder_drift_fails_instead_of_skipping_a_guard(self):
        with self.assertRaises(ValueError):
            guard_generated_inputs(bindings().replace("<Vec<u8>>", "<Vec<u16>>", 1))

    def test_missing_transfer_fails_validation(self):
        guarded = guard_generated_inputs(bindings())
        with self.assertRaises(ValueError):
            check_generated_inputs(guarded.replace("std::mem::take", "copy_input", 1))

    def test_unsupported_codec_fails_validation(self):
        guarded = guard_generated_inputs(bindings())
        with self.assertRaises(ValueError):
            check_generated_inputs(guarded.replace("::SseCodec,", "::DcoCodec,", 1))

    def test_override_modes_are_rejected_before_generation(self):
        wrapper = Path(__file__).resolve().parent / "generate-rust-bridge.sh"
        for option in ["--watch", "--config-file=other.yaml", "--rust-output=other.rs"]:
            result = subprocess.run([str(wrapper), option], capture_output=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn(b"repository configuration", result.stderr)

    def check_failed_generation_restores_rust(self, producer_exit):
        scripts = Path(__file__).resolve().parent
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            (root / "rust/src").mkdir(parents=True)
            (root / "bin").mkdir()
            for name in ["generate-rust-bridge.sh", "rust_bridge_secret_inputs.py"]:
                shutil.copy2(scripts / name, root / "scripts" / name)
            generated = root / "rust/src/frb_generated.rs"
            generated.write_text("original guarded output")
            producer = root / "bin/flutter_rust_bridge_codegen"
            producer.write_text(
                "#!/usr/bin/env python3\nfrom pathlib import Path\nimport sys\n"
                "Path('rust/src/frb_generated.rs').write_text('unguarded output')\n"
                "Path('producer-ran').write_text('yes')\n"
                f"sys.exit({producer_exit})\n"
            )
            producer.chmod(0o755)
            env = dict(os.environ, PATH=str(root / "bin") + os.pathsep + os.environ["PATH"])
            result = subprocess.run(
                [str(root / "scripts/generate-rust-bridge.sh")],
                capture_output=True, env=env,
            )
            self.assertEqual(result.returncode, producer_exit or 1)
            self.assertEqual((root / "producer-ran").read_text(), "yes")
            self.assertEqual(generated.read_text(), "original guarded output")

    def test_producer_failure_restores_previous_guarded_rust(self):
        self.check_failed_generation_restores_rust(producer_exit=17)

    def test_guard_failure_restores_previous_guarded_rust(self):
        self.check_failed_generation_restores_rust(producer_exit=0)

    def test_checked_in_bindings_have_all_five_guards(self):
        root = Path(__file__).resolve().parent.parent
        check_generated_inputs((root / "rust/src/frb_generated.rs").read_text())


if __name__ == "__main__":
    unittest.main()
