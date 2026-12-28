//! Off-circuit adapter for voting-circuits 0.12.2 (MIT OR Apache-2.0).
//!
//! Pinned source: delegation/builder.rs:246-413, delegation/circuit.rs:205-253,
//! gadgets/van_integrity.rs:61-80. See docs/GOVERNANCE.md for provenance and limits.
//! Public encodings and note-randomness mappings follow zakura-orchard 4.0.0.
//! See docs/GOVERNANCE.md for exact source hashes and host-only equivalence checks.
//! No circuits, proof generation, randomness or chain-state work is performed.

use orchard::{
    Address, L_ORCHARD_BASE, Note, NoteVersion,
    keys::{Diversifier, FullViewingKey, Scope},
    value::NoteValue,
};
use pasta_curves::{
    arithmetic::{CurveAffine, CurveExt},
    group::{
        Curve, Group, GroupEncoding,
        ff::{Field, FromUniformBytes, PrimeField, PrimeFieldBits},
    },
    pallas,
};
use poseidon::{ConstantLength, Hash, P128Pow5T3};
use zcash_spec::PrfExpand;

use super::{GovernanceContext, GovernanceError, NOTE_SLOTS, field, randomness};

pub use vizor_vault_protocol::signing_limits::BALLOT_DIVISOR;
const MAX_PROPOSAL_AUTHORITY: u64 = (1 << 51) - 1;
const PADDING_PERSONALIZATION: &str = "shielded-vote/padding-v1";
const KEY_DIVERSIFICATION_PERSONALIZATION: &str = "z.cash:Orchard-gd";
const NOTE_COMMITMENT_PERSONALIZATION: &str = "z.cash:Orchard-NoteCommit";

/// Locally reconstructed facts, not evidence of chain membership or eligibility.
#[derive(Clone, PartialEq, Eq)]
pub struct GovernanceBindings {
    pub raw_value_zat: u64,
    pub ballots: u64,
    pub delegated_value_zat: u64,
    pub commitments: [[u8; 32]; NOTE_SLOTS],
    pub nullifiers: [[u8; 32]; NOTE_SLOTS],
    pub van: [u8; 32],
    pub rho: [u8; 32],
}

pub(super) fn derive(
    context: &GovernanceContext,
    fvk: &FullViewingKey,
    hotkey: &[u8; 43],
) -> Result<GovernanceBindings, GovernanceError> {
    context.validate()?;
    let hotkey = Option::<Address>::from(Address::from_raw_address_bytes(hotkey))
        .ok_or(GovernanceError::Point)?;
    let mut raw_value_zat = 0u64;
    let mut commitments = [[0; 32]; NOTE_SLOTS];
    let mut nullifiers = [[0; 32]; NOTE_SLOTS];
    for (i, opening) in context.real_notes.iter().enumerate() {
        let scope = match opening.scope {
            0 => Scope::External,
            1 => Scope::Internal,
            _ => return Err(GovernanceError::NoteLayout),
        };
        let address = fvk.address(Diversifier::from_bytes(opening.diversifier), scope);
        let (rho, rseed) = randomness(opening.rho, opening.rseed)?;
        let note = Option::<Note>::from(Note::from_parts(
            address,
            NoteValue::from_raw(opening.value_zat),
            rho,
            rseed,
            NoteVersion::V3,
        ))
        .ok_or(GovernanceError::Commitment)?;
        commitments[i] = orchard::note::ExtractedNoteCommitment::from(note.commitment()).to_bytes();
        nullifiers[i] = note.nullifier(fvk).to_bytes();
        raw_value_zat = raw_value_zat
            .checked_add(opening.value_zat)
            .ok_or(GovernanceError::Value)?;
    }
    for (i, opening) in context.padding.iter().enumerate() {
        let slot = context.real_notes.len() + i;
        let (cmx, nf) = padding(fvk, slot, opening.rho, opening.rseed)?;
        commitments[slot] = cmx;
        nullifiers[slot] = nf;
    }
    let ballots = raw_value_zat / BALLOT_DIVISOR;
    if ballots == 0 {
        return Err(GovernanceError::Value);
    }
    let delegated_value_zat = ballots
        .checked_mul(BALLOT_DIVISOR)
        .ok_or(GovernanceError::Value)?;
    let round = field(context.round_id)?;
    let hotkey_gd = diversified_base(hotkey.diversifier().as_array())?;
    let hotkey_pk = decode_nonidentity_point(
        hotkey.to_raw_address_bytes()[11..]
            .try_into()
            .map_err(|_| GovernanceError::Point)?,
    )?;
    let van_core = Hash::<_, P128Pow5T3, ConstantLength<6>, 3, 2>::init().hash([
        pallas::Base::ZERO,
        x(&hotkey_gd)?,
        x(&hotkey_pk)?,
        pallas::Base::from(ballots),
        round,
        pallas::Base::from(MAX_PROPOSAL_AUTHORITY),
    ]);
    let van = hash2(van_core, field(context.van_blinding)?);
    let rho = Hash::<_, P128Pow5T3, ConstantLength<7>, 3, 2>::init().hash([
        field(commitments[0])?,
        field(commitments[1])?,
        field(commitments[2])?,
        field(commitments[3])?,
        field(commitments[4])?,
        van,
        round,
    ]);
    Ok(GovernanceBindings {
        raw_value_zat,
        ballots,
        delegated_value_zat,
        commitments,
        nullifiers,
        van: van.to_repr(),
        rho: rho.to_repr(),
    })
}

fn hash2(a: pallas::Base, b: pallas::Base) -> pallas::Base {
    Hash::<_, P128Pow5T3, ConstantLength<2>, 3, 2>::init().hash([a, b])
}

fn x(point: &pallas::Point) -> Result<pallas::Base, GovernanceError> {
    point
        .to_affine()
        .coordinates()
        .into_option()
        .map(|c| *c.x())
        .ok_or(GovernanceError::Point)
}

fn byte_bits(bytes: [u8; 32]) -> impl Iterator<Item = bool> {
    bytes
        .into_iter()
        .flat_map(|byte| (0..8).map(move |bit| byte & (1 << bit) != 0))
}

fn padding(
    fvk: &FullViewingKey,
    slot: usize,
    rho: [u8; 32],
    rseed: [u8; 32],
) -> Result<([u8; 32], [u8; 32]), GovernanceError> {
    if !(1..NOTE_SLOTS).contains(&slot) {
        return Err(GovernanceError::NoteLayout);
    }
    // The public raw IVK encoding is dk || ivk. Reuse Orchard's own derivation
    // instead of duplicating CommitIvk and its bottom handling.
    let ivk_bytes = fvk.to_ivk(Scope::External).to_bytes();
    let ivk_bytes = ivk_bytes[32..]
        .try_into()
        .map_err(|_| GovernanceError::Field)?;
    let ivk = Option::<pallas::Scalar>::from(pallas::Scalar::from_repr(ivk_bytes))
        .filter(|v| !bool::from(v.is_zero()))
        .ok_or(GovernanceError::Field)?;
    let slot = u32::try_from(slot).map_err(|_| GovernanceError::NoteLayout)?;
    let gd_point = pallas::Point::hash_to_curve(PADDING_PERSONALIZATION)(&slot.to_le_bytes());
    let gd = decode_nonidentity_point(gd_point.to_bytes())?;
    let pk_point = gd_point * ivk;
    let pk = decode_nonidentity_point(pk_point.to_bytes())?;
    let (rho, rseed) = randomness(rho, rseed)?;
    let psi = note_psi(&rseed, &rho);
    let rcm = note_rcm_v3(&rseed, &rho, &gd, &pk, 0, &psi);
    let rho_field = field(rho.to_bytes())?;
    let domain = sinsemilla::CommitDomain::new(NOTE_COMMITMENT_PERSONALIZATION);
    let cm = domain
        .commit(
            byte_bits(gd_point.to_bytes())
                .chain(byte_bits(pk_point.to_bytes()))
                .chain((0..64).map(|_| false))
                .chain(rho_field.to_le_bits().iter().by_vals().take(L_ORCHARD_BASE))
                .chain(psi.to_le_bits().iter().by_vals().take(L_ORCHARD_BASE)),
            &rcm,
        )
        .into_option()
        .ok_or(GovernanceError::Commitment)?;
    let cmx = x(&cm)?;
    let nk = field(
        fvk.to_bytes()[32..64]
            .try_into()
            .map_err(|_| GovernanceError::Field)?,
    )?;
    let prf = hash2(nk, rho_field);
    let scalar = Option::<pallas::Scalar>::from(pallas::Scalar::from_repr((prf + psi).to_repr()))
        .ok_or(GovernanceError::Field)?;
    let k = pallas::Point::hash_to_curve("z.cash:Orchard")(b"K");
    let nf = x(&(k * scalar + cm))?;
    Ok((cmx.to_repr(), nf.to_repr()))
}

fn decode_nonidentity_point(bytes: [u8; 32]) -> Result<pallas::Point, GovernanceError> {
    Option::<pallas::Point>::from(pallas::Point::from_bytes(&bytes))
        .filter(|point| !bool::from(point.is_identity()))
        .ok_or(GovernanceError::Point)
}

fn diversified_base(diversifier: &[u8; 11]) -> Result<pallas::Point, GovernanceError> {
    let hash = pallas::Point::hash_to_curve(KEY_DIVERSIFICATION_PERSONALIZATION);
    replace_identity(hash(diversifier), || hash(&[]))
}

fn replace_identity(
    point: pallas::Point,
    fallback: impl FnOnce() -> pallas::Point,
) -> Result<pallas::Point, GovernanceError> {
    let point = if bool::from(point.is_identity()) {
        fallback()
    } else {
        point
    };
    decode_nonidentity_point(point.to_bytes())
}

fn note_psi(rseed: &orchard::note::RandomSeed, rho: &orchard::note::Rho) -> pallas::Base {
    pallas::Base::from_uniform_bytes(&PrfExpand::PSI.with(rseed.as_bytes(), &rho.to_bytes()))
}

fn note_rcm_v3(
    rseed: &orchard::note::RandomSeed,
    rho: &orchard::note::Rho,
    gd: &pallas::Point,
    pk: &pallas::Point,
    value: u64,
    psi: &pallas::Base,
) -> pallas::Scalar {
    // ZIP 2005 binds the trapdoor to the exact expanded receiver and note fields.
    let mut hash = blake2b_simd::Params::new()
        .hash_length(64)
        .personal(b"Zcash_ExpandSeed")
        .to_state();
    hash.update(rseed.as_bytes());
    hash.update(&[0x0b]);
    hash.update(&gd.to_bytes());
    hash.update(&pk.to_bytes());
    hash.update(&value.to_le_bytes());
    hash.update(&rho.to_bytes());
    hash.update(&psi.to_repr());
    pallas::Scalar::from_uniform_bytes(hash.finalize().as_array())
}

#[cfg(test)]
mod tests {
    use super::*;
    use pasta_curves::group::Group;

    #[test]
    fn governance_padding_rejects_invalid_slots_and_identity_without_panicking() {
        let account = crate::public_test_contexts::account(
            vizor_vault_protocol::NetworkId::Testnet,
            "payment",
        );
        let fvk = FullViewingKey::from_bytes(&account.orchard_fvk_bytes()).unwrap();
        for slot in [0, NOTE_SLOTS, usize::MAX] {
            assert_eq!(
                padding(&fvk, slot, [0; 32], [0; 32]),
                Err(GovernanceError::NoteLayout)
            );
        }
        assert_eq!(x(&pallas::Point::identity()), Err(GovernanceError::Point));
        assert_eq!(
            padding(&fvk, 1, [0xff; 32], [0; 32]),
            Err(GovernanceError::Field)
        );
    }

    #[test]
    fn public_components_match_the_upstream_owner_oracle() {
        use serde_json::Value;
        fn bytes<const N: usize>(value: &Value) -> [u8; N] {
            let text = value.as_str().unwrap();
            assert_eq!(text.len(), N * 2);
            std::array::from_fn(|i| u8::from_str_radix(&text[i * 2..i * 2 + 2], 16).unwrap())
        }
        let fixture: Value = serde_json::from_str(include_str!(
            "../../../../fixtures/governance-common4-components.json"
        ))
        .unwrap();
        let cases = fixture["cases"].as_array().unwrap();
        assert_eq!(cases.len(), 9);
        for case in cases {
            let expected = &case["expected"];
            let fvk = FullViewingKey::from_bytes(&bytes(&case["fvk"])).unwrap();
            let receiver = Address::from_raw_address_bytes(&bytes(&case["receiver"]))
                .into_option()
                .unwrap();
            assert_eq!(
                diversified_base(receiver.diversifier().as_array())
                    .unwrap()
                    .to_bytes(),
                bytes::<32>(&expected["receiver_gd"])
            );
            assert_eq!(
                decode_nonidentity_point(receiver.to_raw_address_bytes()[11..].try_into().unwrap())
                    .unwrap()
                    .to_bytes(),
                bytes::<32>(&expected["receiver_pk"])
            );
            assert_eq!(&fvk.to_bytes()[32..64], &bytes::<32>(&expected["nk"]));
            let (rho, rseed) = randomness(bytes(&case["rho"]), bytes(&case["rseed"])).unwrap();
            assert_eq!(
                note_psi(&rseed, &rho).to_repr(),
                bytes::<32>(&expected["psi"])
            );
            let gd = decode_nonidentity_point(bytes(&case["gd"])).unwrap();
            let pk = decode_nonidentity_point(bytes(&case["pk"])).unwrap();
            let psi = field(bytes(&case["rcm_psi"])).unwrap();
            assert_eq!(
                note_rcm_v3(
                    &rseed,
                    &rho,
                    &gd,
                    &pk,
                    case["value"].as_u64().unwrap(),
                    &psi
                )
                .to_repr(),
                bytes::<32>(&expected["rcm_v3"])
            );
        }
    }

    #[test]
    fn diversification_preserves_identity_substitution_and_point_rejection() {
        let hash = pallas::Point::hash_to_curve(KEY_DIVERSIFICATION_PERSONALIZATION);
        let fallback = hash(&[]);
        assert!(!bool::from(fallback.is_identity()));
        assert_eq!(
            replace_identity(pallas::Point::identity(), || fallback).unwrap(),
            fallback
        );
        assert_eq!(
            replace_identity(fallback, || panic!("nonidentity must not invoke fallback")).unwrap(),
            fallback
        );
        assert_eq!(
            replace_identity(pallas::Point::identity(), pallas::Point::identity),
            Err(GovernanceError::Point)
        );
        assert_eq!(
            decode_nonidentity_point(pallas::Point::identity().to_bytes()),
            Err(GovernanceError::Point)
        );
        assert_eq!(
            decode_nonidentity_point([0xff; 32]),
            Err(GovernanceError::Point)
        );
    }
}
