//! Recheck wallet inputs and change before authorizing a payment.
use super::*;
use std::collections::BTreeMap;

/// Verify legacy change and return a derivation for reserved internal change only.
pub(super) fn legacy_change(
    db: &WalletDatabase,
    request: &Request,
    pczt: &Pczt,
) -> Result<Option<(u32, [u8; 33])>, String> {
    let invalid = "Unexpected transparent change in the reviewed payment";
    let outputs = pczt.transparent().outputs();
    let Some(change) = request.legacy_change else {
        if !request.legacy.is_empty()
            && request.pq_keys.is_empty()
            && !pczt.pq_transparent().outputs().is_empty()
            && !outputs.is_empty()
        {
            return Err(invalid.into());
        }
        return Ok(None);
    };
    let [output] = outputs.as_slice() else {
        return Err(invalid.into());
    };
    let address =
        transparent::address::TransparentAddress::from_script_pubkey(output.script_pubkey())
            .ok_or(invalid)?;
    let (scope, index, amount) = match change {
        LegacyChange::Internal(index, amount) => (TransparentKeyScope::INTERNAL, index, amount),
        #[cfg(feature = "bonsai-hardware")]
        LegacyChange::KeystoneInput(amount) => {
            let &(scope, index) = request.legacy.first().ok_or(invalid)?;
            let input = pczt.transparent().inputs().first().ok_or(invalid)?;
            if !keystone::is_keystone(db, request.account)?
                || !pczt.pq_transparent().inputs().is_empty()
                || pczt.pq_transparent().outputs().is_empty()
                || transparent::address::TransparentAddress::from_script_from_chain(
                    input.script_pubkey(),
                ) != Some(address)
            {
                return Err(invalid.into());
            }
            (scope, index, amount)
        }
    };
    let viewing = db.get_unified_full_viewing_keys().map_err(error)?;
    let key = viewing
        .get(&request.account)
        .and_then(|v| v.p2pkh())
        .ok_or(invalid)?
        .derive_address_pubkey(scope, index)
        .map_err(error)?;
    let expected = transparent::address::TransparentAddress::from_pubkey(&key);
    if address != expected
        || output.value().into_u64() != amount.into_u64()
        || !output.bip32_derivation().is_empty()
    {
        return Err(invalid.into());
    }
    Ok(matches!(change, LegacyChange::Internal(..)).then(|| (index.index(), key.serialize())))
}

pub(super) fn inputs(path: &str, request: &Request, pczt: &Pczt) -> Result<(), String> {
    let conn = open_readonly_conn(path)?;
    for input in pczt.pq_transparent().inputs() {
        let unspent: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM transparent_outpoint_reservations i
             JOIN pq_transparent_receipts r USING(txid,output_index)
             JOIN accounts a ON a.id=r.account_id
             WHERE i.proposal_id=?1 AND a.uuid=?2 AND i.txid=?3
             AND i.output_index=?4 AND r.spent_by IS NULL)",
                params![
                    request.durable_id,
                    request.account.expose_uuid(),
                    input.prevout_txid().as_ref(),
                    input.prevout_index()
                ],
                |row| row.get(0),
            )
            .map_err(error)?;
        if !unspent {
            return Err(
                "The selected PQ transparent coins changed. Review the payment again.".into(),
            );
        }
    }
    Ok(())
}

pub(super) fn change(
    request: &Request,
    pczt: &Pczt,
    signer: &mut SeedPqSigner,
    seed_fingerprint: &zip32::fingerprint::SeedFingerprint,
    account: zip32::AccountId,
    height: BlockHeight,
) -> Result<(), String> {
    let labelled: Vec<_> = pczt
        .pq_transparent()
        .outputs()
        .iter()
        .filter(|output| !output.key_origins().is_empty())
        .collect();
    let Some(index) = request.change_index else {
        if !labelled.is_empty() {
            return Err("Change does not belong to the signing account".into());
        }
        return Ok(());
    };
    if labelled.len() != 1 {
        return Err("Change does not belong to the signing account".into());
    }
    let policy = PqKeyPolicy::first_slice();
    let start = PqKeyIndex::new(index).ok_or("Invalid change key index")?;
    let keys = signer
        .keygen_public(account, policy, start..start.saturating_add(1))
        .map_err(error)?;
    let key = keys.first().ok_or("Missing change key")?;
    let expected = BonsaiReceiver::from_provisioned_key(&bonsai_network(), key, height)
        .map_err(|_| "Invalid change key")?;
    // The parser accepts any key tree and any number of origins, so require the one origin
    // the payment copies from the spent key, under that key.
    let origins = BTreeMap::from([(
        key.public_key.to_vec(),
        super::pq_key_origin(seed_fingerprint, account, key),
    )]);
    if !labelled.iter().all(|output| {
        output.txout().commitment() == expected.commitment() && output.key_origins() == &origins
    }) {
        return Err("Change does not belong to the signing account".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;
    use zcash_primitives::transaction::{
        builder::PcztParts,
        pq::pczt::{Bundle as PqBundle, Input as PqPcztInput, KeyOrigin, Output as PqPcztOutput},
        TxVersion,
    };
    use zcash_protocol::consensus::BranchId;

    fn make_request(change_index: Option<u32>) -> Request {
        Request {
            state: RequestState::Ready,
            path: String::new(),
            account: AccountUuid::from_uuid(Uuid::nil()),
            flow: "test-flow".into(),
            durable_id: Uuid::nil(),
            #[cfg(feature = "bonsai-hardware")]
            branch: zcash_protocol::consensus::BranchId::Nu8.into(),
            envelope: Vec::new(),
            funding: Vec::new(),
            legacy: Vec::new(),
            pq_keys: Vec::new(),
            change_index,
            legacy_change: None,
            #[cfg(feature = "bonsai-hardware")]
            shielding: None,
            tex: None,
            network: bonsai_network(),
        }
    }

    fn make_pczt(outputs: Vec<PqPcztOutput>, height: BlockHeight) -> Pczt {
        let mut body = Vec::with_capacity(42);
        body.push(0x28);
        body.extend_from_slice(&[0x33u8; 40]);
        body.push(0xba);
        let commitment = transparent::pq::output::commitment_to(&body);
        let input = PqPcztInput::parse(
            [0x55u8; 32],
            0,
            None,
            None,
            None,
            None,
            100_000,
            0,
            1,
            commitment,
            Some(body),
            BTreeMap::new(),
            BTreeMap::new(),
            BTreeMap::new(),
        )
        .expect("valid pq input");
        // A finalized PCZT must balance, so the fee takes what the outputs leave.
        let paid: u64 = outputs.iter().map(|o| o.txout().value().into_u64()).sum();
        let pczt = Pczt::from_parts(
            PcztParts {
                params: WalletNetwork::Regtest,
                version: TxVersion::V7,
                consensus_branch_id: BranchId::Nu8,
                lock_time: 0,
                expiry_height: (u32::from(height) + 40).into(),
                fee: Zatoshis::from_u64(100_000 - paid).unwrap(),
                zip233_amount: Zatoshis::ZERO,
                transparent: None,
                sapling: None,
                orchard: None,
                ironwood: None,
                pq_transparent: Some(
                    PqBundle::parse(vec![input], outputs).expect("valid pq bundle"),
                ),
            },
            height,
        )
        .expect("valid pczt");
        let bytes = pczt.serialize();
        Pczt::parse(&bytes, &WalletNetwork::Regtest, height).expect("valid pczt")
    }

    fn pq_output(
        value: u64,
        commitment: [u8; 32],
        key_origins: BTreeMap<Vec<u8>, KeyOrigin>,
    ) -> PqPcztOutput {
        PqPcztOutput::parse(
            value,
            0,
            1,
            commitment,
            None,
            key_origins,
            None,
            BTreeMap::new(),
        )
        .unwrap()
    }

    /// The origin of external key `index` of `account` under Bonsai's first key slice.
    fn origin(fp: [u8; 32], account: u32, index: u32, scheme: u8, mode: u8) -> KeyOrigin {
        KeyOrigin::new(fp, 333, vec![1, account, 0, index], scheme, mode)
    }

    #[test]
    fn change_check_verifies_every_labelled_output() {
        let _ = crate::wallet::network::configure_regtest_nu6_3_activation_height(2);
        let _ = crate::wallet::network::configure_regtest_nu7_activation_height(2);
        let _ = crate::wallet::network::configure_bonsai(2, 5);
        let height = BlockHeight::from_u32(25);
        let account = zip32::AccountId::ZERO;
        let policy = PqKeyPolicy::first_slice();
        let seed = SecretVec::new(vec![0x42u8; 64]);
        let fp = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret()).unwrap();
        let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, height).unwrap();
        let key = signer
            .keygen_public(
                account,
                policy,
                PqKeyIndex::new(2).unwrap()..PqKeyIndex::new(3).unwrap(),
            )
            .unwrap()
            .remove(0);
        let expected_receiver =
            BonsaiReceiver::from_provisioned_key(&WalletNetwork::Regtest, &key, height).unwrap();
        let (scheme, mode) = (policy.scheme.code(), policy.profile.code());
        let valid_origin = origin(fp.to_bytes(), u32::from(account), 2, scheme, mode);
        let labelled = |origin: KeyOrigin| BTreeMap::from([(key.public_key.to_vec(), origin)]);
        let recipient_commitment = [0x11u8; 32];
        let attacker_commitment = [0x99u8; 32];

        // 1. Valid single labelled change + unlabelled recipient passes.
        let ok_pczt = make_pczt(
            vec![
                pq_output(50_000, recipient_commitment, BTreeMap::new()),
                pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    labelled(valid_origin.clone()),
                ),
            ],
            height,
        );
        assert!(change(
            &make_request(Some(2)),
            &ok_pczt,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_ok());

        // 2. No-change payment with only unlabelled outputs passes.
        let no_change_pczt = make_pczt(
            vec![pq_output(50_000, recipient_commitment, BTreeMap::new())],
            height,
        );
        assert!(change(
            &make_request(None),
            &no_change_pczt,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_ok());

        // 3. No-change payment with a labelled output must be rejected.
        let unexpected_labelled = make_pczt(
            vec![pq_output(
                50_000,
                attacker_commitment,
                labelled(valid_origin.clone()),
            )],
            height,
        );
        assert!(change(
            &make_request(None),
            &unexpected_labelled,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_err());

        // 4. Split-change attack: genuine change + hostile attacker output carrying key_origin.
        let split_hostile = make_pczt(
            vec![
                pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    labelled(valid_origin.clone()),
                ),
                pq_output(
                    40_000,
                    attacker_commitment,
                    labelled(origin(fp.to_bytes(), u32::from(account), 3, scheme, mode)),
                ),
            ],
            height,
        );
        assert!(change(
            &make_request(Some(2)),
            &split_hostile,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_err());

        // 5. Same key_index on hostile second output must also be rejected.
        let same_index_hostile = make_pczt(
            vec![
                pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    labelled(valid_origin.clone()),
                ),
                pq_output(40_000, attacker_commitment, labelled(valid_origin.clone())),
            ],
            height,
        );
        assert!(change(
            &make_request(Some(2)),
            &same_index_hostile,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_err());

        // The SDK rejects cross-network origins when constructing the PCZT.
        // Test the earlier change-key selection check directly.
        let other_network = KeyOrigin::new(
            fp.to_bytes(),
            333,
            vec![133, u32::from(account), 0, 2],
            scheme,
            mode,
        );
        assert_eq!(external_pq_key(&other_network), None);
        assert_eq!(
            external_pq_key(&valid_origin),
            Some((u32::from(account), 2))
        );

        // 6. Reject wrong fingerprints, paths, policies, keys or additional origins.
        let mut wrong_fp = fp.to_bytes();
        wrong_fp[0] ^= 0xff;
        for bad_origins in [
            labelled(origin(wrong_fp, u32::from(account), 2, scheme, mode)),
            labelled(KeyOrigin::new(
                fp.to_bytes(),
                32,
                vec![1, u32::from(account), 0, 2],
                scheme,
                mode,
            )),
            labelled(origin(fp.to_bytes(), u32::from(account), 3, scheme, mode)),
            labelled(origin(
                fp.to_bytes(),
                u32::from(account) + 1,
                2,
                scheme,
                mode,
            )),
            labelled(origin(
                fp.to_bytes(),
                u32::from(account),
                2,
                scheme,
                mode ^ 1,
            )),
            labelled(origin(
                fp.to_bytes(),
                u32::from(account),
                2,
                scheme + 1,
                mode,
            )),
            labelled(KeyOrigin::new(
                fp.to_bytes(),
                333,
                vec![1, u32::from(account), 1, 2],
                scheme,
                mode,
            )),
            BTreeMap::from([(vec![0x33u8; 40], valid_origin.clone())]),
            BTreeMap::from([
                (key.public_key.to_vec(), valid_origin.clone()),
                (vec![0x33u8; 40], valid_origin.clone()),
            ]),
        ] {
            let pczt = make_pczt(
                vec![pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    bad_origins,
                )],
                height,
            );
            assert!(change(
                &make_request(Some(2)),
                &pczt,
                &mut signer,
                &fp,
                account,
                height
            )
            .is_err());
        }

        // 7. Missing change when change_index is Some must be rejected.
        assert!(change(
            &make_request(Some(2)),
            &no_change_pczt,
            &mut signer,
            &fp,
            account,
            height
        )
        .is_err());
    }
}
