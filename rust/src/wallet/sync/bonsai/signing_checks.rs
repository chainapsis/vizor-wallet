//! Recheck mutable wallet facts before producing any software authorization.
use super::*;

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
        .filter_map(|output| output.key_origin().map(|origin| (output, origin)))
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
    let expected = BonsaiReceiver::from_provisioned_key(
        &bonsai_network(),
        keys.first().ok_or("Missing change key")?,
        height,
    )
    .map_err(|_| "Invalid change key")?;
    let expected_fp = seed_fingerprint.to_bytes();
    let expected_account = u32::from(account);
    if !labelled.iter().all(|(output, origin)| {
        origin.seed_fingerprint() == &expected_fp
            && origin.account() == expected_account
            && origin.key_index() == index
            && origin.profile() == policy.profile.code()
            && origin.derivation_version() == 1
            && output.txout().commitment() == expected.commitment()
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
            network: bonsai_network(),
            path: String::new(),
            account: AccountUuid::from_uuid(Uuid::nil()),
            flow: "test-flow".into(),
            durable_id: Uuid::nil(),
            envelope: Vec::new(),
            funding: Vec::new(),
            legacy: Vec::new(),
            pq_keys: Vec::new(),
            change_index,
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
            100_000,
            0,
            1,
            commitment,
            body,
            None,
            None,
            None,
            BTreeMap::new(),
        )
        .expect("valid pq input");
        let pczt = Pczt::from_parts(
            PcztParts {
                params: WalletNetwork::Regtest,
                version: TxVersion::V7,
                consensus_branch_id: BranchId::Nu8,
                lock_time: 0,
                expiry_height: (u32::from(height) + 40).into(),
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

    fn pq_output(value: u64, commitment: [u8; 32], origin: Option<KeyOrigin>) -> PqPcztOutput {
        PqPcztOutput::parse(value, 0, 1, commitment, origin, BTreeMap::new()).unwrap()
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
        let valid_origin = KeyOrigin::new(
            fp.to_bytes(),
            u32::from(account),
            0,
            2,
            policy.profile.code(),
            1,
        );
        let recipient_commitment = [0x11u8; 32];
        let attacker_commitment = [0x99u8; 32];

        // 1. Valid single labelled change + unlabelled recipient passes.
        let ok_pczt = make_pczt(
            vec![
                pq_output(50_000, recipient_commitment, None),
                pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    Some(valid_origin.clone()),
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
        let no_change_pczt = make_pczt(vec![pq_output(50_000, recipient_commitment, None)], height);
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
                Some(valid_origin.clone()),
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
                    Some(valid_origin.clone()),
                ),
                pq_output(
                    40_000,
                    attacker_commitment,
                    Some(KeyOrigin::new(
                        fp.to_bytes(),
                        u32::from(account),
                        0,
                        3,
                        policy.profile.code(),
                        1,
                    )),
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
                    Some(valid_origin.clone()),
                ),
                pq_output(40_000, attacker_commitment, Some(valid_origin.clone())),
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

        // 6. Wrong seed fingerprint, account, profile, or derivation version must be rejected.
        let mut wrong_fp = fp.to_bytes();
        wrong_fp[0] ^= 0xff;
        for bad_origin in [
            KeyOrigin::new(wrong_fp, u32::from(account), 0, 2, policy.profile.code(), 1),
            KeyOrigin::new(
                fp.to_bytes(),
                u32::from(account) + 1,
                0,
                2,
                policy.profile.code(),
                1,
            ),
            KeyOrigin::new(
                fp.to_bytes(),
                u32::from(account),
                0,
                2,
                policy.profile.code() ^ 1,
                1,
            ),
            KeyOrigin::new(
                fp.to_bytes(),
                u32::from(account),
                0,
                2,
                policy.profile.code(),
                2,
            ),
        ] {
            let pczt = make_pczt(
                vec![pq_output(
                    10_000,
                    *expected_receiver.commitment(),
                    Some(bad_origin),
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
