use zcash_client_backend::proto::service::SendResponse;

pub(super) fn send_response_rejection_error(resp: &SendResponse) -> Option<String> {
    if resp.error_code == 0 || send_rejection_is_already_accepted(&resp.error_message) {
        return None;
    }

    Some(format!(
        "Broadcast rejected: {} (code {})",
        resp.error_message, resp.error_code
    ))
}

pub(super) fn send_rejection_is_already_accepted(message: &str) -> bool {
    let message = message.to_ascii_lowercase();
    message.contains("transaction was committed to the best chain")
        || message.contains("already in mempool")
        || message.contains("already have transaction")
        || message.contains("transaction already in block chain")
        || message.contains("transaction is already in state")
        || message.contains("transaction already exists")
        || message.contains("txn-already-known")
        || message.contains("txn-already-in-mempool")
        || message.contains("already known")
}

/// The pool a node refused a transaction for touching because the pool is
/// frozen, if `error` says so.
///
/// Zebra and Zakura word it the same way: "transaction has sapling
/// components, but the sapling pool is frozen from height N". lightwalletd
/// returns that in its reply and other servers as a gRPC error, so callers
/// pass whichever they got. A node that only declines a pool by its own
/// mempool policy says something else and is not matched, since another node
/// may still take the transaction.
pub(super) fn frozen_pool(error: &str) -> Option<&'static str> {
    let error = error.to_ascii_lowercase();
    ["sapling", "orchard", "ironwood"]
        .into_iter()
        .find(|pool| error.contains(&format!("the {pool} pool is frozen from height")))
}

#[cfg(test)]
mod tests {
    use super::super::broadcast_notice::BroadcastNotice;
    use super::*;

    /// The iOS background outbox repeats this list in `isAcceptedEquivalent`;
    /// a fragment changed in one place must change in both.
    #[test]
    fn ios_background_outbox_accepts_the_same_duplicate_responses() {
        fn fragments(source: &str, function: &str, end: &str) -> Vec<String> {
            let body = &source[source.find(function).expect(function)..];
            let body = &body[..body.find(end).expect(end)];
            body.split("message.contains(\"")
                .skip(1)
                .map(|rest| rest[..rest.find('"').unwrap()].to_string())
                .collect()
        }
        let rust = fragments(
            include_str!("broadcast.rs"),
            "fn send_rejection_is_already_accepted",
            "\n}",
        );
        let swift = fragments(
            include_str!("../../../../ios/Runner/BackgroundMigrationOutboxRunner.swift"),
            "static func isAcceptedEquivalent",
            "\n  }",
        );
        assert_eq!(rust.len(), 9, "{rust:?}");
        assert_eq!(rust, swift);
    }

    fn send_response(error_code: i32, error_message: &str) -> SendResponse {
        SendResponse {
            error_code,
            error_message: error_message.to_string(),
        }
    }

    /// Texts from Zebra 8.0.1 and Zakura 1.10.2.
    #[test]
    fn frozen_pool_reads_the_node_refusal_and_nothing_else() {
        let refusal = "transaction did not pass consensus validation: transaction has sapling \
                       components, but the sapling pool is frozen from height 3774400";
        let rejected = send_response_rejection_error(&send_response(-25, refusal)).unwrap();
        assert_eq!(frozen_pool(&rejected), Some("sapling"));
        // Zaino returns the node's error as a gRPC status.
        assert_eq!(
            frozen_pool(&format!(
                "SendTransaction gRPC failed: status: Internal, message: \"{refusal}\""
            )),
            Some("sapling")
        );
        // A Vault payment reports the refusal only in its message, which Dart
        // matches with the same words.
        let message = super::super::broadcast_notice::english(&[
            BroadcastNotice::transaction_unknown(1, 1, rejected),
            BroadcastNotice::stored_locally(),
        ])
        .unwrap();
        assert_eq!(frozen_pool(&message), Some("sapling"));
        assert!(
            include_str!("../../../../lib/src/features/send/services/send_flow.dart")
                .contains("'the sapling pool is frozen from height'")
        );
        assert_eq!(
            frozen_pool(
                "transaction has orchard components, but the orchard pool is frozen from height 9"
            ),
            Some("orchard")
        );

        for other in [
            // One node's own policy; another may still take the transaction.
            "transaction did not pass mempool policy: this node's mempool refuses sapling transactions",
            "transaction uses the sapling pool, which mempool.reject_shielded_pools refuses",
            "adding to the sapling pool is disabled after NU8",
            "bad-txns-sapling-duplicate-nullifier",
            "",
        ] {
            assert_eq!(frozen_pool(other), None, "{other}");
        }
    }

    #[test]
    fn send_response_success_is_accepted_even_when_message_contains_txid() {
        let resp = send_response(
            0,
            "838813428b78712263511ed5c6fb9a108c939038a440b74f72bee6caedf602fd",
        );

        assert_eq!(send_response_rejection_error(&resp), None);
    }

    #[test]
    fn duplicate_send_responses_are_accepted() {
        for message in [
            "transaction was committed to the best chain",
            "already in mempool",
            "already have transaction",
            "transaction already in block chain",
            "failed to validate tx: WtxId(\"private\"), error: transaction is already in state",
            "transaction already exists",
            "txn-already-known",
            "txn-already-in-mempool",
            "already known",
            "Error: TXN-ALREADY-IN-MEMPOOL from node",
        ] {
            let resp = send_response(-25, message);

            assert_eq!(send_response_rejection_error(&resp), None, "{message}");
        }
    }

    #[test]
    fn unrelated_send_rejections_remain_fatal() {
        for message in [
            "bad-txns-inputs-spent",
            "",
            "mandatory-script-verify-flag-failed",
        ] {
            let resp = send_response(18, message);

            assert_eq!(
                send_response_rejection_error(&resp),
                Some(format!("Broadcast rejected: {message} (code 18)")),
                "{message}"
            );
        }
    }
}
