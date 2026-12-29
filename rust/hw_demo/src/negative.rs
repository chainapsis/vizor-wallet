//! The negative cases. Each attack runs for real and ends where the protocol stops
//! it: the phone's prover refuses, because no proof exists for a false statement,
//! or the node's verifier rejects the transaction.

use std::time::Instant;

use key_switch::{
    build::Prepared,
    circuits::Statement,
    config::{BONSAI_PROFILE, COIN_TYPE, ZATOSHIS},
    tx::{short, zec, Kind, EMPTY_MEMO},
    wire::Response,
};
use orchard::{
    circuit::{
        ironwood_joinsplit::BonsaiAuthorization, KeyCommitment, KeyCommitmentExtra,
        KeySwitchAuthKey, KeySwitchAuthProof,
    },
    hardware_wallet::{payment_message, DeviceSecrets},
    keys::{FullViewingKey, SpendingKey},
    note::Nullifier,
};
use zpq_blake2_144::{KeyMode, SigningKey};

use super::{bob, fact, mallory, millis, Demo, WALLET};
use crate::phone::{self, Keys, Phone};

/// A negative case, for the UI.
pub(crate) struct Case {
    pub id: u8,
    pub title: &'static str,
    pub detail: &'static str,
    target: Target,
}

/// What a case attacks, which the wallet needs a note for.
#[derive(Clone, Copy)]
enum Target {
    /// The key switch of the old Orchard notes, before the wallet makes it.
    Orchard,
    /// A later key switch, of a note at an old address.
    KeySwitch,
    /// A payment.
    Payment,
}

impl Case {
    /// Whether the wallet has the notes this case attacks.
    pub(crate) fn available(&self, demo: &Demo) -> bool {
        let switched = demo.phone.switch_height.is_some();
        match self.target {
            Target::Orchard => !demo.phone.unspent_orchard().is_empty(),
            Target::KeySwitch => switched && !demo.phone.unspent(true).is_empty(),
            Target::Payment => switched && !demo.phone.unspent(false).is_empty(),
        }
    }
}

/// Every negative case.
pub(crate) const CASES: &[Case] = &[
    Case {
        id: 1,
        title: "Payment without the device signature",
        detail: "The wallet tries to prove a payment with no valid signature, then sends one with no proof.",
        target: Target::Payment,
    },
    Case {
        id: 2,
        title: "Signature from a wallet-made key",
        detail: "The wallet signs with a Bonsai key it made itself. The notes' addresses don't commit to that key.",
        target: Target::Payment,
    },
    Case {
        id: 3,
        title: "Key switch without a valid authorization",
        detail: "A wallet that knows the viewing key moves the late note to its own Bonsai key: first with no authorization proof, then with one from another sk. Run it after step 4.",
        target: Target::KeySwitch,
    },
    Case {
        id: 4,
        title: "Another wallet's key switch",
        detail: "Carol, who has her own sk, puts her C and her valid authorization proof on a key switch of this wallet's late note. Run it after step 4.",
        target: Target::KeySwitch,
    },
    Case {
        id: 5,
        title: "Transaction changed after signing",
        detail: "You confirm a payment to Bob on the Keystone. The wallet then pays Mallory instead.",
        target: Target::Payment,
    },
    Case {
        id: 6,
        title: "Replayed authorization",
        detail: "The wallet moves the late note with the C and the authorization proof of its first key switch, without asking the Keystone. Run it after step 4.",
        target: Target::KeySwitch,
    },
    Case {
        id: 7,
        title: "Orchard proof from another transaction",
        detail: "Carol copies the proof of this wallet's old Orchard notes into a key switch of her own, to move their value to her address. Run it before step 2.",
        target: Target::Orchard,
    },
];

/// Runs case `id`. Case 5 stops at the Keystone and finishes in [`tampered`].
pub(crate) fn run(demo: &mut Demo, id: u8) -> Result<(), String> {
    let case = CASES.iter().find(|case| case.id == id);
    let case = case.ok_or(format!("no negative case {id}"))?;
    if !case.available(demo) {
        return Err("the wallet has no note for this case".into());
    }
    let step = format!("Negative {id}");
    match id {
        1 => without_signature(demo, &step),
        2 => phone_made_key(demo, &step),
        3 => unauthorized_switch(demo, &step),
        4 => borrowed_commitment(demo, &step),
        5 => demo.begin_payment(&step, ZATOSHIS, true),
        6 => replayed_authorization(demo, &step),
        _ => stolen_orchard_proof(demo, &step),
    }
}

/// Case 1: no device signature.
fn without_signature(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo
        .phone
        .payment(&demo.chain, bob(), ZATOSHIS, EMPTY_MEMO)?;
    let unsigned = BonsaiAuthorization {
        public_key: demo.phone.keys()?.public_key,
        signature: [0; BONSAI_PROFILE.signature_bytes],
        inputs: prepared.tx.inputs(),
    };
    demo.note(
        step,
        "Attacker",
        "The wallet skips the Keystone and proves with an all-zero signature",
        "info",
        vec![fact("SigHash", short(&prepared.sighash))],
    );
    attempt(
        demo,
        step,
        "no valid Bonsai signature over SigHash",
        &prepared,
        &unsigned,
    );

    demo.note(
        step,
        "Attacker",
        "Sends the payment to the node with no proof",
        "info",
        Vec::new(),
    );
    let mut tx = prepared.tx;
    tx.proofs = vec![Vec::new(); tx.joinsplits.len()];
    let _ = demo.submit(step, tx);
    Ok(())
}

/// Case 2: a Bonsai key the phone made itself.
fn phone_made_key(demo: &mut Demo, step: &str) -> Result<(), String> {
    let prepared = demo
        .phone
        .payment(&demo.chain, bob(), ZATOSHIS, EMPTY_MEMO)?;
    let signer = phone_made_signer();
    let inputs = prepared.tx.inputs();
    let message = payment_message(&prepared.sighash, &inputs);
    let authorization = BonsaiAuthorization {
        public_key: signer.public_key(),
        signature: signer
            .sign(&message, BONSAI_PROFILE.context)
            .map_err(|error| format!("Bonsai signing: {error:?}"))?,
        inputs,
    };
    demo.note(
        step,
        "Attacker",
        "The wallet signs SigHash with a Bonsai key it made itself",
        "info",
        vec![
            fact(
                "Bonsai key in the notes' addresses",
                short(&demo.phone.keys()?.public_key),
            ),
            fact("Wallet-made Bonsai key", short(&authorization.public_key)),
        ],
    );
    attempt(
        demo,
        step,
        "the notes' addresses don't commit to this key",
        &prepared,
        &authorization,
    );
    Ok(())
}

/// Case 3: moving notes to another Bonsai key with no valid authorization proof.
fn unauthorized_switch(demo: &mut Demo, step: &str) -> Result<(), String> {
    let mut attacker = demo.phone.clone();
    attacker.keys.as_mut().ok_or("no keys")?.public_key = phone_made_signer().public_key();
    let prepared = attacker.key_switch(&demo.chain)?;
    demo.note(
        step,
        "Attacker",
        "A wallet that knows the viewing key builds a key switch to its own Bonsai key",
        "info",
        vec![
            fact(
                "C",
                short(prepared.tx.kind.commitment().ok_or("not a key switch")?),
            ),
            fact("Its Bonsai key", short(&attacker.keys()?.public_key)),
        ],
    );
    let proven = prepared.prove_key_switch(Vec::new(), demo.circuits)?;
    demo.log_proven(step, "Attacker", &proven);

    demo.note(
        step,
        "Attacker",
        "Sends it with no authorization proof",
        "info",
        Vec::new(),
    );
    let mut tx = proven.tx.clone();
    let _ = demo.submit(step, proven.tx);

    let other = random_key()?;
    let (extra, trapdoor) = prepared.opening.as_ref().ok_or("not a key switch")?;
    let auth = auth_key(demo)?;
    let start = Instant::now();
    let auth_proof = auth.prove(&other, extra, trapdoor, &prepared.sighash)?;
    let elapsed = start.elapsed().as_millis() as u64;
    let own = KeyCommitment::derive(&FullViewingKey::from(&other), extra, trapdoor);
    let verifies = auth.verify(&own, &prepared.sighash, &auth_proof);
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
            fact("Verifies for that key's own C", yes(verifies)),
        ],
    );
    if let Kind::KeySwitch {
        auth_proof: empty, ..
    } = &mut tx.kind
    {
        *empty = auth_proof.as_bytes().to_vec();
    }
    let _ = demo.submit(step, tx);
    Ok(())
}

/// Case 4: Carol's C and her authorization proof, over this wallet's notes.
fn borrowed_commitment(demo: &mut Demo, step: &str) -> Result<(), String> {
    let mut prepared = demo.phone.key_switch(&demo.chain)?;
    let own = *prepared.tx.kind.commitment().ok_or("not a key switch")?;
    let carol = random_key()?;
    let (extra, _) = prepared.opening.as_ref().ok_or("not a key switch")?;
    let trapdoor = DeviceSecrets::derive(&carol)
        .trapdoor_secret
        .trapdoor(extra);
    let commitment = KeyCommitment::derive(&FullViewingKey::from(&carol), extra, &trapdoor);
    prepared.tx.kind = Kind::KeySwitch {
        commitment: commitment.to_bytes(),
        auth_proof: Vec::new(),
    };
    prepared.sighash = prepared.tx.sighash();
    let auth = auth_key(demo)?;
    let auth_proof = auth.prove(&carol, extra, &trapdoor, &prepared.sighash)?;
    let verifies = auth.verify(&commitment, &prepared.sighash, &auth_proof);
    demo.note(
        step,
        "Attacker",
        "Puts Carol's C on a key switch of this wallet's note, and Carol authorizes it with her sk",
        "info",
        vec![
            fact("C of this wallet's keys", short(&own)),
            fact("C of Carol's keys", short(&commitment.to_bytes())),
            fact("Carol's authorization verifies for her C", yes(verifies)),
        ],
    );
    let proven = prepared.prove_key_switch(auth_proof.as_bytes().to_vec(), demo.circuits)?;
    demo.log_proven(step, "Attacker", &proven);
    let _ = demo.submit(step, proven.tx);
    Ok(())
}

/// Case 6: the first key switch's C and authorization proof in a second key switch.
/// Everything else about it is honest, the validity proof for that C included.
fn replayed_authorization(demo: &mut Demo, step: &str) -> Result<(), String> {
    let height = demo.phone.switch_height.ok_or("no key switch yet")?;
    let first = demo.chain.blocks[height as usize].tx.as_ref();
    let first = first.ok_or("no key switch at this height")?.clone();
    let Kind::KeySwitch {
        commitment,
        auth_proof,
    } = &first.kind
    else {
        return Err("no key switch at this height".into());
    };
    let nullifier =
        Option::<Nullifier>::from(Nullifier::from_bytes(&first.joinsplits[0].nullifiers[0].0));
    let extra = KeyCommitmentExtra::for_key_switch(&nullifier.ok_or("invalid nullifier")?);
    let mut prepared = demo.phone.key_switch(&demo.chain)?;
    prepared.opening = Some((extra, demo.phone.profile()?.trapdoor(&extra)));
    prepared.tx.kind = Kind::KeySwitch {
        commitment: *commitment,
        auth_proof: Vec::new(),
    };
    prepared.sighash = prepared.tx.sighash();
    let verifies = auth_key(demo)?.verify(
        &KeyCommitment::from_bytes(*commitment),
        &first.sighash(),
        &KeySwitchAuthProof::from_bytes(auth_proof.clone()),
    );
    demo.note(
        step,
        "Attacker",
        "The wallet reuses the C and the authorization proof of its first key switch",
        "info",
        vec![
            fact("C of the first key switch", short(commitment)),
            fact("Its proof verifies for its own SigHash", yes(verifies)),
            fact("SigHash then", short(&first.sighash())),
            fact("SigHash now", short(&prepared.sighash)),
        ],
    );
    let proven = prepared.prove_key_switch(auth_proof.clone(), demo.circuits)?;
    demo.log_proven(step, "Attacker", &proven);
    let _ = demo.submit(step, proven.tx);
    Ok(())
}

/// Case 7: the Orchard spend of this wallet's key switch, proof and all, in Carol's. She
/// authorizes hers with her own sk and proves her JoinSplit, which takes the notes' value.
fn stolen_orchard_proof(demo: &mut Demo, step: &str) -> Result<(), String> {
    let ours = demo.phone.key_switch(&demo.chain)?;
    let proofs = ours.prove_orchard(demo.circuits)?;
    let mut bundle = ours.tx.orchard.ok_or("no Orchard notes to steal")?;
    bundle.proofs = proofs.into_iter().map(|timed| timed.proof).collect();
    let released: i64 = bundle.spends.iter().map(|spend| spend.value_balance).sum();

    let carol = random_key()?;
    let mut wallet = Phone::default();
    wallet.keys = Some(Keys {
        fvk: FullViewingKey::from(&carol).to_bytes(),
        secret: DeviceSecrets::derive(&carol).trapdoor_secret.to_bytes(),
        public_key: phone_made_signer().public_key(),
    });
    let theirs = (wallet.profile()?).key_switch_of(demo.chain.target(), &[], Some(bundle))?;
    demo.note(
        step,
        "Attacker",
        "Carol copies the wallet's Orchard proof into her own key switch, which pays her address",
        "info",
        vec![
            fact("Value she takes", zec(released.into())),
            fact("SigHash the proof is for", short(&ours.sighash)),
            fact("SigHash of her key switch", short(&theirs.sighash)),
        ],
    );
    let (extra, trapdoor) = theirs.opening.as_ref().ok_or("not a key switch")?;
    let auth = auth_key(demo)?;
    let auth_proof = auth.prove(&carol, extra, trapdoor, &theirs.sighash)?;
    let proven = theirs.prove_key_switch(auth_proof.as_bytes().to_vec(), demo.circuits)?;
    demo.log_proven(step, "Attacker", &proven);
    let _ = demo.submit(step, proven.tx);
    Ok(())
}

/// Case 5: the user confirmed a payment to Bob; the phone pays Mallory instead.
pub(crate) fn tampered(
    demo: &mut Demo,
    step: &str,
    prepared: Prepared,
    response: Response,
) -> Result<(), String> {
    let authorization = prepared.authorization(response)?;
    let proven = prepared.prove_payment(&authorization, demo.circuits)?;
    demo.log_proven(step, "Attacker", &proven);
    let amount = prepared.built[0].outputs[0].value().inner();
    let memo = prepared.built[0].memos[0];
    let notes: Vec<_> = demo.phone.spent(&prepared).cloned().collect();
    let (target, inputs) = (demo.chain.target(), demo.chain.inputs(&notes)?);
    let changed = (demo.phone.profile()?).payment(target, &inputs, mallory(), amount, memo)?;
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
    attempt(
        demo,
        step,
        "the signature is over the old SigHash",
        &changed,
        &authorization,
    );
    Ok(())
}

/// Proves the payment `prepared` with `authorization` and logs the refusal, or submits
/// the proof if one was made.
fn attempt(
    demo: &mut Demo,
    step: &str,
    why: &str,
    prepared: &Prepared,
    authorization: &BonsaiAuthorization,
) {
    let start = Instant::now();
    match prepared.prove_payment(authorization, demo.circuits) {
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
            demo.log_proven(step, WALLET, &proven);
            let _ = demo.submit(step, proven.tx);
        }
    }
}

/// The statement that the Keystone proves.
fn auth_key(demo: &Demo) -> Result<KeySwitchAuthKey, String> {
    (demo.circuits).compile(Statement::Authorization, KeySwitchAuthKey::new)
}

/// A spending key from fresh randomness, for an attacker.
fn random_key() -> Result<SpendingKey, String> {
    SpendingKey::from_zip32_seed(&phone::random(), COIN_TYPE, zip32::AccountId::ZERO)
        .map_err(|error| format!("ZIP 32: {error:?}"))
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

/// Yes or no, for display.
fn yes(yes: bool) -> String {
    if yes { "yes" } else { "no" }.into()
}
