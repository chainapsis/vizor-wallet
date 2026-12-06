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
    account: zip32::AccountId,
    height: BlockHeight,
) -> Result<(), String> {
    let Some(index) = request.change_index else {
        return Ok(());
    };
    let start = PqKeyIndex::new(index).ok_or("Invalid change key index")?;
    let keys = signer
        .keygen_public(
            account,
            PqKeyPolicy::first_slice(),
            start..start.saturating_add(1),
        )
        .map_err(error)?;
    let expected = BonsaiReceiver::from_provisioned_key(
        &WalletNetwork::Regtest,
        keys.first().ok_or("Missing change key")?,
        height,
    )
    .map_err(|_| "Invalid change key")?;
    if !pczt.pq_transparent().outputs().iter().any(|output| {
        output
            .key_origin()
            .is_some_and(|origin| origin.key_index() == index)
            && output.txout().commitment() == expected.commitment()
    }) {
        return Err("Change does not belong to the signing account".into());
    }
    Ok(())
}
