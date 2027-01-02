"""The expected evidence for each flow, including checks that have yet to run."""

# In zatoshis, for each pool. It must equal FUNDS in src/main.rs.
FUNDS = 75_000_000
PARENTS = {
    "SpendOrchard": "Orchard",
    "SpendIronwood": "Ironwood",
    "Unshield": "Shield",
    "Shield": "Sapling",
}
FLOWS = {
    "Sapling": "Sapling withdrawal",
    "Orchard": "Orchard key switch",
    "Ironwood": "Ironwood key switch",
    "Shield": "Shield the withdrawal coin",
    "Unshield": "Unshield to a new PQ transparent receiver",
    "SpendOrchard": "Spend the Orchard switch output",
    "SpendIronwood": "Spend the Ironwood switch output",
}
HYBRID = {
    "HybridReceive": "Receive a hybrid payment from ordinary change",
    "HybridSend": "Send back from a restored hybrid note",
    "HybridChange": "Recover hybrid change alongside ordinary notes",
    "HybridReturn": "Complete another hybrid round trip",
    "HybridRepeat": "Repeat a payment to the same hybrid address",
    "HybridRestore": "Restore the peer wallet from its mnemonic",
    "HybridSpend": "Spend recovered hybrid funds after mnemonic restore",
    "HybridAfter": "Receive again and replay interrupted sync",
}
previous = "SpendIronwood"
for flow in HYBRID:
    PARENTS[flow] = previous
    previous = flow
FLOWS.update(HYBRID)
NETWORK = {
    "network": "The requested generation is synced on the NU9 Testnet fork.",
}
CHAIN = {
    "node": "The node observed the mined block hash at this height.",
    "confirmed": "ZecBlock shows a confirmed transaction.",
    "txid": "ZecBlock shows the exact signed transaction ID.",
    "tx_height": "The transaction page shows the mined height.",
    "canonical": "ZecBlock identifies the block as canonical.",
    "block_height": "The block page shows the mined height.",
    "block_hash": "The canonical block hash matches the node and Ztreamer.",
}


def expected(flow):
    checks = NETWORK.copy()
    if flow == "check":
        for pool in ("Sapling", "Orchard", "Ironwood"):
            checks[f"{pool}_pair"] = f"{pool} has two funded inputs."
            checks[f"{pool}_funds"] = (
                f"{pool} holds {FUNDS:,} zatoshis in the restored wallet."
            )
        return checks
    operations = {
        "Sapling": "The transaction is a Sapling withdrawal.",
        "Orchard": "The key switch includes Orchard spends.",
        "Ironwood": "The key switch uses Ironwood without Orchard spends.",
        "Shield": "The payment uses PQ transparent funding without legacy transparent inputs or outputs.",
        "Unshield": "The payment uses PQ transparent outputs without legacy transparent inputs or outputs.",
    }
    checks.update(
        {
            "identity": "The decoded transaction ID matches the signed ID.",
            "operation": operations.get(
                flow, "The switched account made an ordinary Ironwood payment."
            ),
            "fee": "The quoted fee equals the minimum computed from the transaction.",
            "balance": "All outputs plus the fee equal the input, with the expected split.",
            "bytes": "Ztreamer returned the exact signed transaction bytes.",
            "inclusion": "The compact block contains the transaction exactly once.",
        }
    )
    if flow in HYBRID:
        checks.update(
            {
                "operation": "The transaction is an Ironwood payment.",
                "private_only": "There are no public inputs or outputs.",
                "recovered_input": "The mined spend consumes the recovered note and the wallet removes it.",
                "hybrid_payment": "The peer decrypts the hybrid amount and memo and finds the note by scanning.",
                "hybrid_change": "The sender decrypts internal hybrid change and finds it in a fresh scan.",
                "inventory": "Both mnemonic restores match every unspent note in the independent payment ledger before and after the spend.",
                "both_balances": "Both restored balances match the transfer and actual fee.",
                "pending": "The sender waits while outgoing history is incomplete.",
                "resume": "Both wallets rebuild their sending history using locally discovered transaction IDs.",
            }
        )
        if flow == "HybridAfter":
            checks.update(
                {
                    "missing_payload": "Removing a payload makes block validation fail.",
                    "restart": "Closing and reopening SQLite mid-sync recovers the exact unspent notes.",
                    "rewind": "A local rewind restores the preceding notes.",
                    "replay": "Scanning the removed block again restores each note exactly once.",
                    "tip_first": "Scanning the tip first then filling the gap and replaying yields the same notes.",
                }
            )
        return {**checks, **CHAIN}
    if flow in ("Sapling", "Orchard", "Ironwood"):
        checks["source_value"] = f"The original {flow} notes match the input value."
        checks["original_notes"] = (
            f"Both distinct {flow} spend identifiers appear in the mined transaction."
        )
        if flow == "Sapling":
            checks["destination"] = (
                "The PQ transparent receiver matches the withdrawal key."
            )
            checks["withdrawal_amount"] = (
                f"The withdrawal spends {FUNDS:,} zatoshis and pays the quoted output."
            )
        else:
            checks["switch_input"] = f"The switch spends {FUNDS:,} zatoshis."
    if flow == "Shield":
        checks["withdrawal_coin"] = (
            "The sole public input spends output zero of the Sapling withdrawal."
        )
        checks["coin_amount"] = "The withdrawal coin covers the exact shielding input."
        checks["no_public_output"] = "There is no PQ transparent output."
    if flow == "Unshield":
        checks["no_public_input"] = "There are no public inputs."
        checks["one_public_output"] = (
            "The transaction has exactly one PQ transparent output."
        )
        checks["destination"] = (
            "The output is addressed to the second PQ transparent receiver."
        )
        checks["public_amount"] = "The public output pays exactly 100,000 zatoshis."
    if flow in ("SpendOrchard", "SpendIronwood"):
        checks["private_only"] = "The Ironwood payment has no public inputs or outputs."
    if flow == "Unshield":
        checks.update(
            {
                "parent_pair": "Both notes from the linked transfer were unspent before this block.",
                "parent_value": "The spent note alone funds this payment.",
                "payment_inputs": "Exactly one of the two notes is spent by this payment.",
                "consumed": "The spent note is absent after mining.",
            }
        )
    if flow in ("SpendOrchard", "SpendIronwood"):
        checks.update(
            {
                "parent_note": "The key switch’s only note was unspent before this block.",
                "parent_value": "Its value funds this payment exactly.",
                "payment_inputs": "The note’s spend identifier appears in this payment.",
                "consumed": "The input note does not remain unspent after mining.",
            }
        )
    if flow in ("Unshield", "SpendOrchard", "SpendIronwood"):
        checks["unrelated"] = (
            "Every other Ironwood note in the sender account remains unspent."
        )
    if flow in ("Orchard", "Ironwood"):
        checks["one_output"] = (
            "A fresh wallet scan finds exactly one Ironwood note under the new key."
        )
        checks["restored"] = "The recovered amount matches the expected output."
    elif flow != "Sapling":
        checks["two_outputs"] = (
            "A fresh wallet scan finds two Ironwood notes under the intended key."
        )
        checks["restored"] = "Both recovered amounts match the expected outputs."
    if flow in ("SpendOrchard", "SpendIronwood"):
        checks["paid"] = "The recipient received exactly one note."
        checks["two_outputs"] = (
            "Fresh wallet scans find the payment under the recipient's key and the change under the sender's."
        )
    if flow == "Unshield":
        checks["two_outputs"] = "The payment has two output slots and one spendable change note."
        checks["restored"] = "The change note holds the input value less the public payment and fee."
    return {**checks, **CHAIN}


def complete(flow, row):
    return all(row.get("checks", {}).get(key) is True for key in expected(flow))
