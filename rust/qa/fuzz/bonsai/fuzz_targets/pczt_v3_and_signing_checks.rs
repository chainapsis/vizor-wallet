#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    rust_lib_zcash_wallet::bonsai_fuzz::replay_pczt_v3_and_signing_checks(data);
});
