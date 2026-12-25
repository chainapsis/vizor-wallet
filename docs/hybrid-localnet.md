# Ironwood payments on macOS Regtest

This experimental profile reads complete blocks from a disposable Zakura node on 127.0.0.1 port 48239. It reconstructs confirmed balances and memos at each refresh. It does not update the normal wallet balance or run background sync. Use only disposable accounts and test coins.

Use Vizor with the Regtest hybrid wallet changes and the desktop node from [Zakura #3099](https://github.com/zakura-core/zakura/pull/3099). The node must be built with the matching Common revision. Stop any earlier desktop harness before starting a new one. Keep the same node running across the two transfers.

## Test through Keychain and the Flutter bindings

Use a Mac with the usual Vizor development signing setup. In the Zakura checkout, compile the harness before starting Flutter.

```sh
cargo test -p zakura --features regtest-mlkem --test acceptance --no-run
```

From Vizor, run the integration test.

```sh
scripts/e2e/hybrid-macos.sh test
```

The test creates temporary Alice and Bob databases with separate Keychain services. When the test prints `HYBRID_RECEIVER_FILE`, use that path as the value of `IRONWOOD_RECEIVER_FILE` in the Zakura terminal. The file contains only Alice's public receiver. Start the node within 90 seconds.

```sh
IRONWOOD_RECEIVER_FILE="/path/from/test/receiver.bin" cargo test -p zakura --features regtest-mlkem --test acceptance -- --ignored --exact regtest_hybrid_desktop_chain --nocapture
```

The node funds Alice with 2 ZEC. The test sends 1 ZEC to Bob, checks the memo, imports Bob's mnemonic into a third database and spends 0.5 ZEC back. It expects 1.4995 ZEC for Alice and 0.4995 ZEC for restored Bob. The node exits shortly after mining the second transfer. Repeat from a fresh run to check isolation.

## Use the desktop panel

Run `scripts/e2e/hybrid-macos.sh run` with a disposable software account on Regtest. Open Receive, select Ironwood, then show and copy the full receiver. The receiver contains the ML-KEM-1024 encapsulation key. Only paste it into a matching Regtest build.

For manual funding, decode the portion after the dot as unpadded base64url. Save the first 1,612 bytes of the 1,620-byte result in a binary file and start the same node command with that public file. Refresh from genesis. Paste a second account's receiver, enter the amount and memo, review the receiver and fee, then confirm once. Allow the node to mine before refreshing. The wallet requires a single confirmed note that covers the transfer and the 0.0005 ZEC fee.

The automated run opens the desktop panel with isolated account and session providers, copies the receiver into a test clipboard and confirms both sends. Wallet creation and mnemonic import use the Flutter bindings directly. Neither build enables this protocol on a public network.
