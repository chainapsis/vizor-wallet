"""Regression checks for FRB's primitive secret-input generation boundary."""
import unittest
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

import json

from rust_bridge_secret_inputs import (
    INPUTS,
    check_generated_inputs,
    guard_generated_inputs,
    project_future_factories,
)


def factories():
    def factory(name, parameter, rust_type):
        return (f"pub fn {name}({parameter}: {rust_type}) -> "
        "impl std::future::Future<Output = Result<Vec<String>, Error>> "
        "{ async move { todo!() } }")
    return 'mod api {\n' + '\n'.join(
        'pub mod ' + namespace + ' {\n' + '\n'.join(
            factory(name, parameter, rust_type)
            for ns, name, parameter, rust_type in INPUTS if ns == namespace
        ) + '\n}' for namespace in ['voting', 'sync']
    ) + '\n}'


def bindings():
    registry = json.loads((Path(__file__).parent / 'rust_bridge_secret_inputs.json').read_text())
    return "\n".join(
        f"""fn wire__crate__api__{namespace}__{name}_impl() {{
    HANDLER.wrap_async::<flutter_rust_bridge::for_generated::SseCodec, _, _, _>(
        move || {{
            let api_{parameter} = <{rust_type}>::sse_decode(&mut deserializer);
            move |context| async move {{
                let output = crate::api::{namespace}::{name}(
                    {', '.join(['other'] * entry['index'] + ['api_' + parameter])},
                ).await;
            }}
        }}
    );
}}"""
        for entry in registry
        for namespace, name, parameter, rust_type in [(entry['namespace'], entry['name'], entry['parameter'], entry['rust_type'])]
    ) + "\nfn next_function() {}\n"


class SecretInputGenerationTests(unittest.TestCase):
    def test_future_signatures_project_to_the_same_async_contract(self):
        projected = project_future_factories(factories())
        self.assertNotIn("impl std::future::Future", projected)
        compact = ''.join(projected.split())
        for _, name, parameter, rust_type in INPUTS:
            self.assertIn(f"pubasyncfn{name}({parameter}:{rust_type})", compact)
        self.assertEqual(compact.count("->Result<Vec<String>,Error>"), 5)

    def test_missing_or_duplicate_factory_fails(self):
        for source in [factories().split("\n", 1)[1], factories() + factories()]:
            with self.assertRaises(ValueError):
                project_future_factories(source)

    def test_nonprimitive_factory_input_fails(self):
        with self.assertRaises(ValueError):
            project_future_factories(factories().replace("Vec<u8>", "SecretBytes", 1))

    def test_projection_resolves_api_modules_and_preserves_namesakes(self):
        namesake = 'mod wallet { pub async fn precompute_delegation_proof() {} }'
        projected = project_future_factories(factories() + '\n' + namesake)
        self.assertTrue(projected.endswith(namesake))
        with self.assertRaises(ValueError):
            project_future_factories(factories().replace('mod api', 'mod wrong_api', 1))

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

    def test_transfer_before_queue_is_rejected(self):
        raw = bindings().replace(
            '            move |context| async move {',
            '            let queued_raw = std::convert::identity(api_stored_hotkey_secret);\n'
            '            move |context| async move {', 1,
        ).replace('other, other, api_stored_hotkey_secret,', 'other, other, queued_raw,', 1)
        with self.assertRaises(ValueError):
            guard_generated_inputs(raw)
        protected = guard_generated_inputs(bindings()).replace(
            '            move |context| async move {',
            '            let queued_raw = std::mem::take(&mut *api_stored_hotkey_secret);\n'
            '            move |context| async move {', 1,
        ).replace('other, other, std::mem::take(&mut *api_stored_hotkey_secret),',
                  'other, other, queued_raw,', 1)
        with self.assertRaises(ValueError):
            check_generated_inputs(protected)

    def test_wrong_factory_and_additional_secret_copy_are_rejected(self):
        for raw in [
            bindings().replace('crate::api::voting::precompute_delegation_proof(',
                               'crate::api::voting::another_factory(', 1),
            bindings().replace('            move |context| async move {',
                               '            let copy = api_stored_hotkey_secret.clone();\n'
                               '            move |context| async move {', 1),
        ]:
            with self.assertRaises(ValueError):
                guard_generated_inputs(raw)

    def test_comments_strings_and_macros_cannot_fake_a_guard(self):
        protected = guard_generated_inputs(bindings())
        for changed in [
            bindings() + '\n/*' + protected + '*/',
            bindings() + '\nconst FAKE: &str = ' + json.dumps(protected) + ';',
            protected.replace('zeroize::Zeroizing::new(', 'fake_guard!(', 1),
        ]:
            with self.assertRaises(ValueError):
                check_generated_inputs(changed)

    def test_unicode_and_formatting_do_not_change_edit_locations(self):
        protected = guard_generated_inputs('/* 비밀 🔑 */ ' + bindings())
        check_generated_inputs(protected)
        self.assertTrue(protected.startswith('/* 비밀 🔑 */ '))

    def test_checked_in_bindings_have_all_five_guards(self):
        root = Path(__file__).resolve().parent.parent
        check_generated_inputs((root / "rust/src/frb_generated.rs").read_text())


if __name__ == "__main__":
    unittest.main()
