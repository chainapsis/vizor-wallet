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


def registry():
    return json.loads((Path(__file__).parent / 'rust_bridge_secret_inputs.json').read_text())


def factories():
    groups = {}
    for entry in registry():
        groups.setdefault((entry['namespace'], entry['name']), []).append(entry)
    modules = {}
    for (namespace, name), entries in groups.items():
        args = ', '.join(f"{entry['parameter']}: {entry['rust_type']}" for entry in entries)
        result = 'Result<Vec<String>, Error>'
        output = result if entries[0].get('normal') else f'impl std::future::Future<Output = {result}>'
        owner, _, function = name.rpartition('::')
        if owner:
            args = '&self, ' + args
        item = f'pub fn {function}({args}) -> {output} {{ async move {{ todo!() }} }}'
        modules.setdefault(namespace, []).append(f'impl {owner} {{ {item} }}' if owner else item)
    return 'mod api {\n' + '\n'.join('pub mod ' + ns + ' {\n' + '\n'.join(items) + '\n}' for ns, items in modules.items()) + '\n}'


def bindings():
    groups = {}
    for entry in registry():
        groups.setdefault((entry['namespace'], entry['name']), []).append(entry)
    parts = []
    for (namespace, name), entries in groups.items():
        normal = entries[0].get('normal')
        decoders = '\n'.join(f"let api_{e['parameter']} = <{e['rust_type']}>::sse_decode(&mut deserializer);" for e in entries)
        args = ['other'] * (max(e['index'] for e in entries) + 1)
        for e in entries:
            args[e['index']] = 'api_' + e['parameter']
        # Model trailing non-secret arguments. A fictional one-argument call
        # makes rustfmt insert a comma inside mem::take in the fake producer.
        if (namespace, name) == ('vault', 'validate_vault_account_export'):
            args.append('api_wallet_network')
        if namespace == 'secret':
            args.append('api_salt_base64')
        wrapper = 'wrap_normal' if normal else 'wrap_async'
        body = '' if normal else 'async move'
        wire = name.replace('::', '_')
        parts.append(f"""fn wire__crate__api__{namespace}__{wire}_impl() {{
    HANDLER.{wrapper}::<flutter_rust_bridge::for_generated::SseCodec, _, _>(move || {{
        {decoders}
            move |context| {body} {{
            let output = crate::api::{namespace}::{name}({', '.join(args)});
        }}
    }});
}}""")
    return '\n'.join(parts) + '\nfn next_function() {}\n'


class SecretInputGenerationTests(unittest.TestCase):
    def test_future_signatures_project_to_the_same_async_contract(self):
        projected = project_future_factories(factories())
        self.assertNotIn("impl std::future::Future", projected)
        compact = ''.join(projected.split())
        for entry in registry():
            if not entry.get("normal"):
                self.assertIn(f"pubasyncfn{entry['name']}({entry['parameter']}:{entry['rust_type']})", compact)
        self.assertEqual(compact.count("->Result<Vec<String>,Error>"), len({(e["namespace"], e["name"]) for e in registry()}))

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
        self.assertEqual(guarded.count("zeroize::Zeroizing::new("), len(registry()))
        self.assertEqual(guarded.count("std::mem::take("), len(registry()))
        self.assertNotIn("unimplemented!", guarded)

    def test_response_methods_require_the_registered_receiver_and_lock_inputs(self):
        for method in ('VaultPayment::accept', 'VaultVoting::accept',
                       'VaultRoundTransport::receive_response_frame'):
            target = 'let output = crate::api::' + next(
                e['namespace'] for e in registry() if e['name'] == method
            ) + '::' + method
            lock = 'vec![flutter_rust_bridge::for_generated::LockableOrderInfo::new(&api_that, 0, false)]'
            raw = bindings().replace(target, f'let locks = {lock}; {target}')
            check_generated_inputs(guard_generated_inputs(raw))
            for changed in (raw.replace(target, target.replace('::' + method, '::other')),
                            raw.replace('&api_that', '&api_response.clone()')):
                with self.assertRaises(ValueError):
                    guard_generated_inputs(changed)
            with self.assertRaises(ValueError):
                project_future_factories(factories().replace('impl ' + method.split('::')[0], 'impl Other'))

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

    def test_checked_in_bindings_have_all_secret_guards(self):
        root = Path(__file__).resolve().parent.parent
        check_generated_inputs((root / "rust/src/frb_generated.rs").read_text())


if __name__ == "__main__":
    unittest.main()
