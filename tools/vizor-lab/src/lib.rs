//! Synthetic proof workloads shared by the iOS Lab host and Mac verifier.
//! Deterministic fixtures let the Mac reconstruct each public statement.

use orchard::{
    circuit::{ironwood_joinsplit::*, *},
    hardware_wallet::{bonsai_viewing_key, DeviceSecrets, BONSAI_V2},
    keys::{Diversifier, FullViewingKey, Scope, SpendingKey},
    note::{Nullifier, RandomSeed, Rho},
    note_encryption::testing::fake_compact_action,
    value::NoteValue,
    Note, NoteVersion, Proof,
};
use rand::{rngs::StdRng, SeedableRng};
use std::{fs, io::Write, path::Path, time::Instant};
use zpq_blake2_144::{KeyMode, SigningKey};

pub const COMMON_REVISION: &str = "0895cecba5c588b0ac7945af6109d7a5396743b8";

#[cfg(target_os = "ios")]
fn thermal() -> i64 {
    use std::ffi::{c_char, c_void};
    #[link(name = "objc")]
    extern "C" {
        fn objc_getClass(name: *const c_char) -> *mut c_void;
        fn sel_registerName(name: *const c_char) -> *mut c_void;
        fn objc_msgSend();
    }
    unsafe {
        type Obj = *mut c_void;
        let send: unsafe extern "C" fn(Obj, Obj) -> Obj =
            std::mem::transmute(objc_msgSend as *const ());
        let info = send(
            objc_getClass(c"NSProcessInfo".as_ptr()),
            sel_registerName(c"processInfo".as_ptr()),
        );
        let state: unsafe extern "C" fn(Obj, Obj) -> i64 =
            std::mem::transmute(objc_msgSend as *const ());
        state(info, sel_registerName(c"thermalState".as_ptr()))
    }
}
#[cfg(not(target_os = "ios"))]
fn thermal() -> i64 {
    -1
}
fn cpu() -> u64 {
    extern "C" {
        fn clock_gettime_nsec_np(id: u32) -> u64;
    }
    const CLOCK_THREAD_CPUTIME_ID: u32 = 16;
    unsafe { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
}
struct Lab<'a> {
    root: &'a Path,
    log: fs::File,
    verify: bool,
    out: [f64; 32],
}
impl Lab<'_> {
    fn stage(&mut self, name: &str) {
        writeln!(self.log, "stage,{name},{}", thermal()).unwrap();
    }
    // Stop timing before writing files or transferring proofs to the Mac.
    fn trial(
        &mut self,
        n: usize,
        make: impl FnOnce(&mut Vec<(&str, f64)>) -> Vec<(&'static str, Vec<u8>)>,
    ) {
        let mut parts = Vec::new();
        let t = thermal();
        let c = cpu();
        let start = Instant::now();
        let proofs = make(&mut parts);
        let ms = start.elapsed().as_secs_f64() * 1000.;
        let used = (cpu() - c) as f64 / 1e6;
        let after = thermal();
        let total: usize = proofs.iter().map(|(_, p)| p.len()).sum();
        writeln!(self.log, "prove,{n},{ms:.6},{used:.6},{t},{after},{total}").unwrap();
        for (name, time) in parts {
            writeln!(self.log, "part,{n},{name},{time:.6}").unwrap();
        }
        for (name, proof) in proofs {
            writeln!(self.log, "bytes,{n},{name},{}", proof.len()).unwrap();
            fs::write(self.root.join(format!("{name}-{n}.bin")), proof).unwrap();
        }
        if n == 1 {
            self.out[27] = ms;
            self.out[30] = total as f64;
        }
    }
    fn load(&self, name: &str, n: usize) -> Vec<u8> {
        fs::read(self.root.join(format!("{name}-{n}.bin"))).unwrap()
    }
    fn setup(&mut self, start: Instant) {
        self.out[0] = start.elapsed().as_secs_f64() * 1000.;
        writeln!(self.log, "setup,{:.6},{}", self.out[0], thermal()).unwrap();
    }
    fn sapling(&mut self) {
        self.stage("sapling");
        let start = Instant::now();
        let key = SaplingRecoveryBenchmarkFixture::build();
        self.setup(start);
        writeln!(self.log, "words,{}", key.packed_words()).unwrap();
        for n in 1..=3 {
            if self.verify {
                assert!(key.decode_and_verify(&self.load("sap", n)));
            } else {
                self.trial(n, |_| vec![("sap", key.prove().unwrap().to_bytes())]);
            }
        }
    }
    fn payment<const N: usize>(&mut self) {
        self.stage("witness");
        let (_, _, new, signer) = wallet();
        let sighash = [N as u8; 32];
        let mut rng = StdRng::seed_from_u64(4);
        let w = join::<N, N>(&new, &new, false, &mut rng);
        let sig = BonsaiAuthorization {
            public_key: signer.public_key(),
            signature: signer.sign(&sighash, BONSAI_V2.context).unwrap(),
        };
        self.stage("payment");
        let start = Instant::now();
        let key = BonsaiJoinSplitKey::<N>::new().unwrap();
        self.setup(start);
        for n in 1..=3 {
            if self.verify {
                assert!(key.verify(&w.instance(sighash), &Proof::new(self.load("pay", n))));
            } else {
                self.trial(n, |_| {
                    vec![(
                        "pay",
                        key.prove(&sig, &w, sighash).unwrap().as_ref().to_vec(),
                    )]
                });
            }
        }
    }
    fn switch(&mut self, orchard: bool) {
        // An Orchard recovery funds the outputs, so all Ironwood inputs are padding in that case.
        self.stage("witness");
        let (sk, old, new, _) = wallet();
        let mut rng = StdRng::seed_from_u64(1);
        let sighash = [if orchard { 3 } else { 4 }; 32];
        let w = join::<10, 2>(&old, &new, orchard, &mut rng);
        let recovery = orchard.then(|| {
            let actions: Vec<_> = (0..10)
                .map(|i| {
                    let nf = Nullifier::from_bytes(&[i + 1; 32]).unwrap();
                    fake_compact_action(
                        &mut rng,
                        nf,
                        old.address_at(i as u32, Scope::External),
                        NoteValue::from_raw(10),
                        None,
                    )
                    .0
                })
                .collect();
            let tree = OrchardRecoveryTree::build(&actions).unwrap();
            let paths: Vec<_> = (0..10).map(|i| tree.path(i).unwrap()).collect();
            KeySwitchOrchardWitness::new(old.clone(), tree.anchor(), &paths, &mut rng).unwrap()
        });
        assert_eq!(
            w.value_balance() + recovery.as_ref().map_or(0, |r| r.value_balance()),
            1
        );
        let extra = KeyCommitmentExtra::for_key_switch(&w.nullifiers()[0]);
        let trapdoor = DeviceSecrets::derive(&sk).trapdoor_secret.trapdoor(&extra);
        let commitment = KeyCommitment::derive(&old, &extra, &trapdoor);
        let start = Instant::now();
        self.stage("authorization");
        let a = KeySwitchAuthKey::new().unwrap();
        self.stage("validity");
        let v = KeySwitchValidityKey::new().unwrap();
        self.stage("recovery");
        let r = (orchard || self.verify).then(|| KeySwitchOrchardKey::new().unwrap());
        self.setup(start);
        for n in 1..=3 {
            if self.verify {
                let recover = recovery
                    .as_ref()
                    .map(|rw| (rw.instance(sighash), Proof::new(self.load("rec", n))));
                let rec: Vec<_> = recover.iter().map(|(i, p)| (i, p)).collect();
                assert!(v.verify(
                    &a,
                    r.as_ref().unwrap(),
                    &commitment,
                    &self.load("auth", n),
                    &[(&w.instance(sighash), &Proof::new(self.load("js", n)))],
                    &rec
                ));
            } else {
                self.trial(n, |parts| {
                    let start = Instant::now();
                    let auth = a.prove(&sk, &extra, &trapdoor, &sighash).unwrap();
                    parts.push(("auth", start.elapsed().as_secs_f64() * 1000.));
                    let mut proofs = vec![("auth", auth.as_bytes().to_vec())];
                    if let Some(rw) = &recovery {
                        let start = Instant::now();
                        let rec = r
                            .as_ref()
                            .unwrap()
                            .prove(rw, &extra, &trapdoor, sighash)
                            .unwrap();
                        parts.push(("rec", start.elapsed().as_secs_f64() * 1000.));
                        proofs.push(("rec", rec.as_ref().to_vec()));
                    }
                    let start = Instant::now();
                    let proof = v.prove(&w, &extra, &trapdoor, sighash).unwrap();
                    parts.push(("js", start.elapsed().as_secs_f64() * 1000.));
                    proofs.push(("js", proof.as_ref().to_vec()));
                    proofs
                });
            }
        }
    }
}
fn wallet() -> (SpendingKey, FullViewingKey, FullViewingKey, SigningKey) {
    // Public fixture from Common’s JoinSplit test, never a wallet key.
    let sk = SpendingKey::from_bytes([7; 32]).unwrap();
    let old = FullViewingKey::from(&sk);
    let mut secrets = DeviceSecrets::derive(&sk);
    let signer = SigningKey::from_seed(
        KeyMode::Regular,
        &mut secrets.bonsai_secret,
        secrets.bonsai_public_seed,
    );
    let new = bonsai_viewing_key(&old, &signer.public_key()).unwrap();
    (sk, old, new, signer)
}
fn join<const N: usize, const M: usize>(
    old: &FullViewingKey,
    new: &FullViewingKey,
    pad: bool,
    rng: &mut StdRng,
) -> JoinSplitWitness<N, M> {
    let notes: [Note; N] = std::array::from_fn(|i| {
        let rho = Rho::from_bytes(&[i as u8 + 1; 32]).unwrap();
        let seed = RandomSeed::from_bytes([i as u8 + 11; 32], &rho).unwrap();
        let address = old.address(Diversifier::from_bytes([i as u8 + 1; 11]), Scope::External);
        Note::from_parts(address, NoteValue::from_raw(10), rho, seed, NoteVersion::V3).unwrap()
    });
    let leaves = notes.each_ref().map(LegacyLeaf::from);
    let tree = RecoveryTree::build(leaves).unwrap();
    let inputs = std::array::from_fn(|i| {
        if pad {
            JoinSplitWitness::<N, M>::dummy_input(old, rng)
        } else {
            (notes[i], tree.path(i as u32, leaves[i]).unwrap())
        }
    });
    let outputs = std::array::from_fn(|i| {
        (
            new.address_at(i as u32, Scope::External),
            NoteValue::from_raw((10 * N / M) as u64 - u64::from(i == 0)),
        )
    });
    JoinSplitWitness::<N, M>::new(old.clone(), tree.anchor(), inputs, outputs, rng).unwrap()
}
pub fn run(root: &Path, case: &str, verify: bool) -> [f64; 32] {
    let mut lab = Lab {
        root,
        log: fs::File::create(root.join(if verify { "checked.csv" } else { "timing.csv" }))
            .unwrap(),
        verify,
        out: [0.; 32],
    };
    writeln!(lab.log, "case,{case},{COMMON_REVISION}").unwrap();
    // The Lab host uses its 2×2 slot for every workload. timing.csv records the actual case.
    lab.out[10] = 2.;
    lab.out[12] = 1.;
    let start = Instant::now();
    match case {
        "sapling" => lab.sapling(),
        "pay2" => lab.payment::<2>(),
        "pay5" => lab.payment::<5>(),
        "orchard" => lab.switch(true),
        "ironwood" => lab.switch(false),
        _ => panic!("unknown case"),
    }
    lab.out[24] = start.elapsed().as_secs_f64() * 1000.;
    writeln!(lab.log, "complete,{case}").unwrap();
    lab.out
}

#[cfg(target_os = "ios")]
#[no_mangle]
/// # Safety
/// The Lab host passes a NUL-terminated cache path and space for 32 doubles.
/// Both buffers must remain valid for the duration of the call.
pub unsafe extern "C" fn vizor416_prove(
    _: *const std::ffi::c_char,
    cache: *const std::ffi::c_char,
    _: i32,
    out: *mut f64,
) -> i32 {
    if cache.is_null() || out.is_null() {
        return -1;
    }
    let Ok(s) = std::ffi::CStr::from_ptr(cache).to_str() else {
        return -1;
    };
    let path = std::path::PathBuf::from(s);
    let child = std::thread::Builder::new()
        .stack_size(32 << 20)
        .spawn(move || {
            let dir = path.parent().ok_or(56)?;
            let input = dir.join("ledger416.bin");
            let data = fs::read(&input).map_err(|_| 41)?;
            let case =
                std::str::from_utf8(data.split(|b| *b == 0).next().unwrap()).map_err(|_| 42)?;
            if !matches!(case, "sapling" | "orchard" | "ironwood" | "pay2" | "pay5") {
                return Err(43);
            }
            let root = dir.join(case);
            fs::create_dir_all(&root).map_err(|_| 44)?;
            let result = run(&root, case, false);
            fs::remove_file(input).map_err(|_| 57)?;
            Ok(result)
        });
    match child.ok().and_then(|c| c.join().ok()) {
        Some(Ok(v)) => {
            std::ptr::copy_nonoverlapping(v.as_ptr(), out, 32);
            0
        }
        Some(Err(e)) => e,
        None => -2,
    }
}
