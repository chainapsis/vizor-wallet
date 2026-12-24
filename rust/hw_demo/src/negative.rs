//! The negative cases. Each attack runs for real and ends where the protocol stops
//! it: the phone's prover refuses, because no proof exists for a false statement,
//! or the node's verifier rejects the transaction.

use std::time::Instant;

use orchard::{
    circuit::{KeyCommitment, KeyCommitmentExtra, KeySwitchPath, KeySwitchRoot, KeySwitchTree},
    keys::{FullViewingKey, SpendingKey},
};
use zpq_blake2_160::{v2::SigningKey, KeyMode};

use super::{bob, fact, mallory, millis, new_note, pair, Carol, Demo, WALLET};
use crate::{
    config::{BONSAI_PROFILE, COIN_TYPE, ZATOSHIS},
    device::{Signature, VirtualKeystone},
    phone::{self, Phone, Prepared, Proven},
    tx::{short, Kind},
    wire::{Request, Response},
};

/// A negative case, for the UI.
pub(crate) struct Case {
    pub id: u8,
    pub title: &'static str,
    pub detail: &'static str,
}

/// Every negative case.
pub(crate) const CASES: &[Case] = &[
    Case {
        id: 1,
        title: "Payment without the device signature",
        detail: "The wallet tries to prove a payment with no valid signature, then sends one with no proof.",
    },
    Case {
        id: 2,
        title: "Signature from a wallet-made key",
        detail: "The wallet signs with a Bonsai key it made itself. That key's C was never registered.",
    },
    Case {
        id: 3,
        title: "C registered without a valid authorization",
        detail: "A wallet that knows the viewing key registers its own C: first with no authorization proof, then with one from another sk.",
    },
    Case {
        id: 4,
        title: "Another wallet's key switch",
        detail: "Carol's registered key signs a spend of this wallet's notes, against Carol's key switch.",
    },
    Case {
        id: 5,
        title: "Transaction changed after signing",
        detail: "You confirm a payment to Bob on the Keystone. The wallet then pays Mallory instead.",
    },
    Case {
        id: 6,
        title: "Made-up key switch tree",
        detail: "The wallet signs with its own Bonsai key again, and proves that key's C is in a key switch tree it made up.",
    },
];

/// Runs case `id`. Case 5 stops at the Keystone and finishes in [`tampered`].
pub(crate) fn run(demo: &mut Demo, id: u8) -> Result<(), String> {
    if demo.phone.registration.is_none() {
        return Err("run the key switch first".into());
    }
    let step = format!("Negative {id}");
    match id {
        1 => without_signature(demo, &step),
        2 => phone_made_key(demo, &step),
        3 => unauthorized_switch(demo, &step),
        4 => borrowed_registration(demo, &step),
        5 => demo.begin_payment(&step, ZATOSHIS, true),
        6 => made_up_tree(demo, &step),
        _ => Err(format!("no negative case {id}")),
    }
}

/// Case 1: no device signature.
fn without_signature(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo.phone.payment(&demo.chain, bob(), ZATOSHIS)?;
    let unsigned = Signature {
        public_key: demo.phone.keys()?.public_key,
        signature: vec![0; BONSAI_PROFILE.signature_bytes],
    };
    demo.note(
        step,
        "Attacker",
        "The wallet skips the Keystone and proves with an all-zero signature",
        "info",
        vec![fact("SigHash", short(&prepared.sighash))],
    );
    let start = Instant::now();
    let result = prove(demo, &prepared, &unsigned, prepared.registration.as_ref());
    attempt(
        demo,
        step,
        "no valid Bonsai signature over SigHash",
        start,
        result,
    );

    demo.note(
        step,
        "Attacker",
        "Sends the payment to the node with no proof",
        "info",
        Vec::new(),
    );
    let mut tx = prepared.tx.clone();
    tx.proofs = vec![Vec::new(); tx.joinsplits.len()];
    let _ = demo.submit(step, tx);
    Ok(())
}

/// Case 2: a Bonsai key the phone made itself.
fn phone_made_key(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo.phone.payment(&demo.chain, bob(), ZATOSHIS)?;
    let authorization = sign(&phone_made_signer(), &prepared)?;
    demo.note(
        step,
        "Attacker",
        "The wallet signs SigHash with a Bonsai key it made itself",
        "info",
        vec![
            fact(
                "Registered Bonsai key",
                short(&demo.phone.keys()?.public_key),
            ),
            fact("Wallet-made Bonsai key", short(&authorization.public_key)),
        ],
    );
    let start = Instant::now();
    let result = prove(
        demo,
        &prepared,
        &authorization,
        prepared.registration.as_ref(),
    );
    attempt(
        demo,
        step,
        "the C' that this key gives isn't in the key switch tree",
        start,
        result,
    );
    Ok(())
}

/// Case 3: registering a C with no valid authorization proof.
fn unauthorized_switch(demo: &mut Demo, step: &str) -> Result<(), String> {
    let fake = phone_made_signer();
    let mut attacker = demo.phone.clone();
    attacker.registration = None;
    let keys = attacker.keys.as_mut().ok_or("no keys")?;
    keys.public_key = fake.public_key();
    keys.secret = phone::random();
    let prepared = attacker.key_switch(&demo.chain)?;
    let commitment = *prepared.tx.kind.commitment().ok_or("not a key switch")?;
    demo.note(
        step,
        "Attacker",
        "A wallet that knows the viewing key builds a key switch to its own Bonsai key",
        "info",
        vec![
            fact("Its C", short(&commitment)),
            fact("Its Bonsai key", short(&attacker.keys()?.public_key)),
        ],
    );
    let proven = attacker.prove_key_switch(&prepared, Vec::new(), demo.circuits)?;
    demo.log_proven(step, "Attacker", "validity", &proven);

    demo.note(
        step,
        "Attacker",
        "Sends it with no authorization proof",
        "info",
        Vec::new(),
    );
    let _ = demo.submit(step, proven.tx.clone());

    let other = SpendingKey::from_zip32_seed(&phone::random(), COIN_TYPE, zip32::AccountId::ZERO)
        .map_err(|error| format!("ZIP 32: {error:?}"))?;
    let (extra, trapdoor) = (attacker.extra()?, attacker.trapdoor()?);
    let start = Instant::now();
    let auth_proof = demo
        .circuits
        .auth
        .prove(&other, &extra, &trapdoor, &prepared.sighash)?;
    let elapsed = start.elapsed().as_millis() as u64;
    let own = KeyCommitment::derive(&FullViewingKey::from(&other), &extra, &trapdoor);
    let verifies_for_own = demo
        .circuits
        .auth
        .verify(&own, &prepared.sighash, &auth_proof);
    demo.note(
        step,
        "Attacker",
        "Makes an authorization proof with another spending key it holds, and sends that",
        "info",
        vec![
            fact(
                "Proof",
                format!("{} B in {}", auth_proof.as_bytes().len(), millis(elapsed)),
            ),
            fact(
                "Verifies for that key's own C",
                if verifies_for_own { "yes" } else { "no" }.into(),
            ),
        ],
    );
    let mut tx = proven.tx;
    tx.kind = Kind::KeySwitch {
        commitment,
        auth_proof: auth_proof.as_bytes().to_vec(),
    };
    let _ = demo.submit(step, tx);
    Ok(())
}

/// Case 4: Carol's key switch and Carol's signature, over this wallet's notes.
fn borrowed_registration(demo: &mut Demo, step: &str) -> Result<(), String> {
    let carol = carol(demo, step)?;
    let carol_device = VirtualKeystone::from_seed("Carol's Keystone", &carol.seed)?;
    let position = carol.phone.registration.ok_or("Carol isn't registered")?;
    let prepared = demo.phone.payment(&demo.chain, mallory(), ZATOSHIS)?;
    let authorization = carol_device.sign_unreviewed(&prepared.sighash)?;
    demo.note(
        step,
        "Attacker",
        "Carol's device signs a spend of this wallet's notes; the wallet points at Carol's key switch",
        "info",
        vec![
            fact("Carol's key switch position", position.to_string()),
            fact("Carol's Bonsai key", short(carol_device.public_key())),
        ],
    );
    let start = Instant::now();
    let path = demo.chain.key_switch_path(position);
    let result = prove(demo, &prepared, &authorization, path.as_ref());
    attempt(
        demo,
        step,
        "this wallet's keys with Carol's Bonsai key don't open Carol's C",
        start,
        result,
    );
    Ok(())
}

/// Carol, registering her own hardware wallet first if she hasn't.
fn carol(demo: &mut Demo, step: &str) -> Result<Carol, String> {
    if let Some(carol) = &demo.carol {
        return Ok(carol.clone());
    }
    let seed = phone::random();
    let mut device = VirtualKeystone::from_seed("Carol's Keystone", &seed)?;
    let mut phone = Phone::default();
    phone.accept_export(&pair(&mut device, demo.circuits, Request::Export.encode())?)?;
    let note = new_note(phone.old_address()?, ZATOSHIS)?;
    demo.chain.mint("Carol's starting note", &[note]);
    phone.scan(&demo.chain);
    let prepared = phone.key_switch(&demo.chain)?;
    let Response::KeySwitch { auth_proof } =
        Response::decode(&pair(&mut device, demo.circuits, prepared.request())?)?
    else {
        return Err("Carol's device didn't authorize".into());
    };
    let proven = phone.prove_key_switch(&prepared, auth_proof, demo.circuits)?;
    let receipt = demo
        .chain
        .submit("Carol's key switch", proven.tx, demo.circuits)
        .map_err(|rejection| format!("Carol's key switch: {}", rejection.reason))?;
    phone.registration = receipt.key_switch;
    phone.switch_height = Some(receipt.height);
    phone.scan(&demo.chain);
    demo.phone.scan(&demo.chain);
    demo.note(
        step,
        "Carol",
        "Carol, another hardware wallet, switched keys the normal way",
        "ok",
        vec![fact(
            "Her key switch position",
            phone
                .registration
                .map_or("-".into(), |position| position.to_string()),
        )],
    );
    let carol = Carol { phone, seed };
    demo.carol = Some(carol.clone());
    Ok(carol)
}

/// Case 5: the user confirmed a payment to Bob; the phone pays Mallory instead.
pub(crate) fn tampered(
    demo: &mut Demo,
    step: &str,
    prepared: Prepared,
    authorization: Signature,
) -> Result<(), String> {
    let proven = prove(
        demo,
        &prepared,
        &authorization,
        prepared.registration.as_ref(),
    )?;
    demo.log_proven(step, "Attacker", "payment", &proven);
    let amount = prepared.built[0].outputs[0].value().inner();
    let changed =
        demo.phone
            .payment_from(&demo.chain, prepared.inputs.clone(), mallory(), amount)?;
    demo.note(
        step,
        "Attacker",
        "After the Keystone signed, the wallet swaps the payment to Bob for one to Mallory",
        "info",
        vec![
            fact("Signed SigHash", short(&prepared.sighash)),
            fact("SigHash now", short(&changed.sighash)),
        ],
    );
    let mut tx = proven.tx;
    tx.joinsplits = changed.tx.joinsplits.clone();
    let _ = demo.submit(step, tx);

    demo.note(
        step,
        "Attacker",
        "Tries a fresh proof for the changed transaction with the same signature",
        "info",
        Vec::new(),
    );
    let start = Instant::now();
    let result = prove(
        demo,
        &changed,
        &authorization,
        changed.registration.as_ref(),
    );
    attempt(
        demo,
        step,
        "the signature is over the old SigHash",
        start,
        result,
    );
    Ok(())
}

/// Case 6: a key switch tree of the wallet's own, which holds the C of a Bonsai key it
/// made itself. That proof can be made, so only the node's own root stops it.
fn made_up_tree(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo.phone.payment(&demo.chain, mallory(), ZATOSHIS)?;
    let signature = sign(&phone_made_signer(), &prepared)?;
    let extra = KeyCommitmentExtra::from_bytes(signature.public_key);
    let commitment = KeyCommitment::derive(
        &demo.phone.fvk()?,
        &extra,
        &demo.phone.secret()?.trapdoor(&extra),
    );
    let tree = KeySwitchTree::build([KeyCommitment::from_bytes(commitment.to_bytes())])
        .ok_or("the tree is too large")?;
    let path = tree.path(0, &commitment).ok_or("not in its own tree")?;
    demo.note(
        step,
        "Attacker",
        "The wallet signs with a Bonsai key it made itself and puts that key's C' in its own key switch tree",
        "info",
        vec![
            fact("Its C'", short(&commitment.to_bytes())),
            fact("Its tree's root", short(&tree.root().to_bytes())),
            fact(
                "The chain's key switch root",
                short(&prepared.key_switch_root.to_bytes()),
            ),
        ],
    );
    let start = Instant::now();
    let result = prove_at(demo, &prepared, &signature, &path, &tree.root());
    attempt(demo, step, "C' isn't in the tree", start, result);
    Ok(())
}

/// Signs the SigHash of `prepared` with `key`.
fn sign(key: &SigningKey, prepared: &Prepared) -> Result<Signature, String> {
    Ok(Signature {
        public_key: key.public_key(),
        signature: key
            .sign(&prepared.sighash, BONSAI_PROFILE.context)
            .map_err(|error| format!("Bonsai signing: {error:?}"))?
            .to_vec(),
    })
}

/// Proves a payment with `signature`, with `path` in the chain's key switch tree.
fn prove(
    demo: &Demo,
    prepared: &Prepared,
    signature: &Signature,
    path: Option<&KeySwitchPath>,
) -> Result<Proven, String> {
    let path = path.ok_or("no key switch path")?;
    prove_at(demo, prepared, signature, path, &prepared.key_switch_root)
}

/// Proves a payment with `signature`, with `path` to the key switch root `root`.
fn prove_at(
    demo: &Demo,
    prepared: &Prepared,
    signature: &Signature,
    path: &KeySwitchPath,
    root: &KeySwitchRoot,
) -> Result<Proven, String> {
    demo.phone
        .prove_payment(prepared, signature, path, root, demo.circuits)
}

/// Logs a prover refusal, or submits the proof if one was made.
fn attempt(demo: &mut Demo, step: &str, why: &str, start: Instant, result: Result<Proven, String>) {
    match result {
        Err(error) => demo.note(
            step,
            WALLET,
            &format!("Prover refused: {why}"),
            "refused",
            vec![
                fact("Prover", error),
                fact("Time", millis(start.elapsed().as_millis() as u64)),
            ],
        ),
        Ok(proven) => {
            demo.log_proven(step, WALLET, "payment", &proven);
            let _ = demo.submit(step, proven.tx);
        }
    }
}

/// A Bonsai key from the phone's own randomness, not the device's seed.
fn phone_made_signer() -> SigningKey {
    let (a, b) = (phone::random(), phone::random());
    let mut secret = [0; 36];
    secret[..32].copy_from_slice(&a);
    secret[32..].copy_from_slice(&b[..4]);
    SigningKey::from_seed(
        KeyMode::Regular,
        &mut secret,
        b[4..22].try_into().expect("18 bytes"),
    )
}
