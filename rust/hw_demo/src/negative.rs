//! The negative cases. Each attack runs for real and ends where the protocol stops
//! it: the phone's prover refuses, because no proof exists for a false statement,
//! or the node's verifier rejects the transaction.

use std::time::Instant;

use orchard::{
    circuit::{
        hardware_wallet::{note_leaf_of_bytes, registration_leaf, PaymentAuthorization},
        KeyCommitment,
    },
    keys::{FullViewingKey, SpendingKey},
    note::ExtractedNoteCommitment,
    Note,
};
use zpq_blake2_160::{KeyMode, SigningKey};

use crate::{
    chain::LeafKind,
    config::{BONSAI_PROFILE, COIN_TYPE, ZATOSHIS},
    device::VirtualKeystone,
    fact, mallory, millis, new_note, pair,
    phone::{self, Phone, Prepared, Proven},
    tx::{short, JoinSplit, Kind, Transaction},
    wire::{Request, Response},
    Carol, Demo,
};

/// An attack that needs the user's own confirmation on the Keystone first.
#[derive(Clone, Copy, Debug)]
pub(crate) enum Attack {
    /// The phone changes the transaction after the device signed it.
    Tamper,
    /// The phone points the registration path at a note leaf.
    NoteLeaf,
}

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
        detail: "The phone tries to prove a payment with no valid signature, then sends one with no proof.",
    },
    Case {
        id: 2,
        title: "Signature from a phone-made key",
        detail: "The phone signs with a Bonsai key it made itself. That key's C was never registered.",
    },
    Case {
        id: 3,
        title: "C registered without a valid authorization",
        detail: "A phone that knows the viewing key registers its own C: first with no authorization proof, then with one from another sk.",
    },
    Case {
        id: 4,
        title: "Another wallet's registration leaf",
        detail: "Carol's registered key signs a spend of this wallet's notes, against Carol's registration leaf.",
    },
    Case {
        id: 5,
        title: "Transaction changed after signing",
        detail: "You confirm a payment to Bob on the Keystone. The phone then pays Mallory instead.",
    },
    Case {
        id: 6,
        title: "Note leaf passed off as a registration leaf",
        detail: "You confirm a payment on the Keystone. The phone points the registration path at a note leaf.",
    },
];

/// Runs case `id`. Cases 5 and 6 stop at the Keystone and finish in [`finish`].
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
        5 => demo.begin_payment(&step, ZATOSHIS, Some(Attack::Tamper)),
        6 => demo.begin_payment(&step, ZATOSHIS, Some(Attack::NoteLeaf)),
        _ => Err(format!("no negative case {id}")),
    }
}

/// Finishes case 5 or 6 once the user confirmed on the Keystone.
pub(crate) fn finish(
    demo: &mut Demo,
    attack: Attack,
    step: &str,
    prepared: Prepared,
    authorization: PaymentAuthorization,
) -> Result<(), String> {
    match attack {
        Attack::Tamper => tampered(demo, step, prepared, authorization),
        Attack::NoteLeaf => note_leaf(demo, step, prepared, authorization),
    }
}

/// Case 1: no device signature.
fn without_signature(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo.phone.payment(&demo.chain, crate::bob(), ZATOSHIS)?;
    let unsigned = PaymentAuthorization {
        public_key: demo.phone.keys()?.public_key.clone(),
        signature: vec![0; BONSAI_PROFILE.signature_bytes],
    };
    demo.note(
        step,
        "Attacker",
        "The phone skips the Keystone and proves with an all-zero signature",
        "info",
        vec![fact("SigHash", short(&prepared.sighash))],
    );
    let start = Instant::now();
    let result = prove(demo, &prepared, &unsigned, prepared.registration.clone());
    attempt(
        demo,
        step,
        "no valid Bonsai signature over SigHash",
        start,
        result,
        &prepared.outputs(),
    );

    demo.note(
        step,
        "Attacker",
        "Sends the payment to the node with no proof",
        "info",
        Vec::new(),
    );
    let tx = Transaction {
        kind: Kind::Payment,
        joinsplits: prepared
            .bodies
            .iter()
            .map(|body| JoinSplit {
                body: body.clone(),
                proof: Vec::new(),
            })
            .collect(),
    };
    let _ = demo.submit(step, tx, &prepared.outputs());
    Ok(())
}

/// Case 2: a Bonsai key the phone made itself.
fn phone_made_key(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo.phone.payment(&demo.chain, crate::bob(), ZATOSHIS)?;
    let fake = phone_made_signer();
    let authorization = PaymentAuthorization {
        public_key: fake.public_key().to_vec(),
        signature: fake
            .sign(&prepared.sighash, BONSAI_PROFILE.context)
            .map_err(|error| format!("Bonsai signing: {error:?}"))?
            .to_vec(),
    };
    demo.note(
        step,
        "Attacker",
        "The phone signs SigHash with a Bonsai key it made itself",
        "info",
        vec![
            fact("Registered k", short(&demo.phone.extra()?.to_bytes())),
            fact(
                "Phone-made k'",
                short(
                    &BONSAI_PROFILE
                        .key_digest(&authorization.public_key)
                        .to_bytes(),
                ),
            ),
        ],
    );
    let start = Instant::now();
    let result = prove(
        demo,
        &prepared,
        &authorization,
        prepared.registration.clone(),
    );
    attempt(
        demo,
        step,
        "C' from k' has no registration leaf",
        start,
        result,
        &prepared.outputs(),
    );
    Ok(())
}

/// Case 3: registering a C with no valid authorization proof.
fn unauthorized_switch(demo: &mut Demo, step: &str) -> Result<(), String> {
    let fake = phone_made_signer();
    let mut attacker = demo.phone.clone();
    attacker.registration = None;
    let keys = attacker.keys.as_mut().ok_or("no keys")?;
    keys.public_key = fake.public_key().to_vec();
    keys.trapdoor = phone::random();
    let prepared = attacker.key_switch(&demo.chain)?;
    let commitment = prepared.commitment.ok_or("not a key switch")?;
    demo.note(
        step,
        "Attacker",
        "A phone that knows the viewing key builds a key switch to its own Bonsai key",
        "info",
        vec![
            fact("Its C", short(&commitment)),
            fact("Its k", short(&attacker.extra()?.to_bytes())),
        ],
    );
    let proven = attacker.prove_key_switch(&prepared, Vec::new(), demo.circuits)?;
    demo.log_proven(step, "validity", &proven);

    demo.note(
        step,
        "Attacker",
        "Sends it with no authorization proof",
        "info",
        Vec::new(),
    );
    let _ = demo.submit(step, proven.tx.clone(), &prepared.outputs());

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
    let _ = demo.submit(step, tx, &prepared.outputs());
    Ok(())
}

/// Case 4: Carol's registration leaf and Carol's signature, over this wallet's notes.
fn borrowed_registration(demo: &mut Demo, step: &str) -> Result<(), String> {
    let carol = carol(demo, step)?;
    let carol_device = VirtualKeystone::from_seed("Carol's Keystone", &carol.seed)?;
    let position = carol.phone.registration.ok_or("Carol isn't registered")?;
    let prepared = demo.phone.payment(&demo.chain, mallory(), ZATOSHIS)?;
    let authorization = carol_device.sign_unreviewed(&prepared.sighash)?;
    demo.note(
        step,
        "Attacker",
        "Carol's device signs a spend of this wallet's notes; the phone points at Carol's registration leaf",
        "info",
        vec![
            fact("Carol's H_reg(C) position", position.to_string()),
            fact("Carol's k", short(&carol_device.key_digest())),
        ],
    );
    let start = Instant::now();
    let path = demo.chain.path(position);
    let result = prove(demo, &prepared, &authorization, path);
    attempt(
        demo,
        step,
        "this wallet's keys with Carol's k don't open Carol's C",
        start,
        result,
        &prepared.outputs(),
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
        .submit(
            "Carol's key switch",
            proven.tx,
            &prepared.outputs(),
            demo.circuits,
        )
        .map_err(|rejection| format!("Carol's key switch: {}", rejection.reason))?;
    phone.registration = receipt
        .positions
        .iter()
        .find(|(_, kind)| *kind == LeafKind::Registration)
        .map(|(position, _)| *position);
    phone.switch_height = Some(receipt.height);
    phone.scan(&demo.chain);
    demo.phone.scan(&demo.chain);
    demo.note(
        step,
        "Carol",
        "Carol, another hardware wallet, switched keys the normal way",
        "ok",
        vec![fact(
            "Her H_reg(C) position",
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
fn tampered(
    demo: &mut Demo,
    step: &str,
    prepared: Prepared,
    authorization: PaymentAuthorization,
) -> Result<(), String> {
    let proven = prove(
        demo,
        &prepared,
        &authorization,
        prepared.registration.clone(),
    )?;
    demo.log_proven(step, "payment", &proven);
    let amount = prepared.witnesses[0].output_notes()[0].value().inner();
    let changed =
        demo.phone
            .payment_from(&demo.chain, prepared.inputs.clone(), mallory(), amount)?;
    demo.note(
        step,
        "Attacker",
        "After the Keystone signed, the phone swaps the payment to Bob for one to Mallory",
        "info",
        vec![
            fact("Signed SigHash", short(&prepared.sighash)),
            fact("SigHash now", short(&changed.sighash)),
        ],
    );
    let mut tx = proven.tx;
    tx.joinsplits[0].body = changed.bodies[0].clone();
    let _ = demo.submit(step, tx, &changed.outputs());

    demo.note(
        step,
        "Attacker",
        "Tries a fresh proof for the changed transaction with the same signature",
        "info",
        Vec::new(),
    );
    let start = Instant::now();
    let result = prove(demo, &changed, &authorization, changed.registration.clone());
    attempt(
        demo,
        step,
        "the signature is over the old SigHash",
        start,
        result,
        &changed.outputs(),
    );
    Ok(())
}

/// Case 6: the user confirmed a payment; the phone points the registration path at
/// a note leaf.
fn note_leaf(
    demo: &mut Demo,
    step: &str,
    prepared: Prepared,
    authorization: PaymentAuthorization,
) -> Result<(), String> {
    let target = prepared.inputs.first().ok_or("no input note")?.clone();
    let note = target.note();
    let mut bytes = [0; 64];
    bytes[..32].copy_from_slice(&ExtractedNoteCommitment::from(note.commitment()).to_bytes());
    bytes[32..].copy_from_slice(&note.rho().to_bytes());
    let leaf = demo.chain.leaves[target.position as usize].digest;
    let as_note = note_leaf_of_bytes(&bytes);
    let as_registration = registration_leaf(&KeyCommitment::from_bytes(bytes));
    demo.note(
        step,
        "Attacker",
        &format!(
            "Points the registration path at note leaf {} instead of H_reg(C)",
            target.position
        ),
        "info",
        vec![
            fact("Leaf in the tree", leaf.short()),
            fact("Native recomputation: H_note(cmx || rho)", short(&as_note)),
            fact(
                "Native recomputation: H_reg(same 64 bytes)",
                short(&as_registration),
            ),
            fact(
                "Same leaf under both contexts",
                if as_note == as_registration {
                    "yes"
                } else {
                    "no (not part of the proof)"
                }
                .into(),
            ),
        ],
    );
    let start = Instant::now();
    let path = demo.chain.path(target.position);
    let result = prove(demo, &prepared, &authorization, path);
    attempt(
        demo,
        step,
        "the leaf at that position isn't H_reg(C)",
        start,
        result,
        &prepared.outputs(),
    );
    Ok(())
}

/// Proves a payment with `authorization` against the registration leaf at `path`.
fn prove(
    demo: &Demo,
    prepared: &Prepared,
    authorization: &PaymentAuthorization,
    path: Option<orchard::circuit::hardware_wallet::TreePath>,
) -> Result<Proven, String> {
    let path = path.ok_or("no registration path")?;
    demo.phone.prove_payment(
        prepared,
        authorization,
        &path,
        &prepared.sighash,
        demo.circuits,
    )
}

/// Logs a prover refusal, or submits the proof if one was made.
fn attempt(
    demo: &mut Demo,
    step: &str,
    why: &str,
    start: Instant,
    result: Result<Proven, String>,
    outputs: &[Note],
) {
    match result {
        Err(error) => demo.note(
            step,
            "Phone",
            &format!("Prover refused: {why}"),
            "refused",
            vec![
                fact("Prover", error),
                fact("Time", millis(start.elapsed().as_millis() as u64)),
            ],
        ),
        Ok(proven) => {
            demo.log_proven(step, "payment", &proven);
            let _ = demo.submit(step, proven.tx, outputs);
        }
    }
}

/// A Bonsai key from the phone's own randomness, not the device's seed.
fn phone_made_signer() -> SigningKey {
    let (a, b) = (phone::random(), phone::random());
    let mut secret = [0; 40];
    secret[..32].copy_from_slice(&a);
    secret[32..].copy_from_slice(&b[..8]);
    SigningKey::from_seed(
        KeyMode::Regular,
        &mut secret,
        b[8..28].try_into().expect("20 bytes"),
    )
}
