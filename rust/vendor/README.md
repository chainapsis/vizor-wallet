# Common 7 compatibility snapshots

The app's Bonsai Regtest paths require wallet-libraries
`acad353a9cde0255ec1f6b15d36ae3cb134ceae0` and Common
`2fa25a91a675030609b2b9351dd604a5f6adcf87` (7.0.0-alpha.5 main, with S.4b, the Testnet NU8 height and the PQ script limits).
Upstream voting does not yet publish a matching dependency family. These local
Cargo patches keep one cryptographic type family throughout the app, including
voting circuits. They do not change cryptographic algorithms or circuit logic.

- `voting/`: `zcash_voting`, `vote-commitment-tree`, and
  `vote-commitment-tree-client` from `valargroup/zcash_voting`
  `659d8dae227232e9fe7095fc6a4652ace3460dda`.
- `voting-crypto-deps/`: from `valargroup/voting-circuits`
  `726727a54303b76a072d61bdee0a0c5a968ad231`.

Compatibility changes: Common and wallet dependency revisions/versions, the
`Nu7_1` to `Nu8` name, always-present PQ PCZT fields, and the `pczt/v3` feature.
The voting workspace contains only the three consumed packages. Both projects'
MIT and Apache-2.0 licenses are retained. Cargo.lock pins the remaining git and
registry sources, including the unmodified voting-circuits source. Remove these
snapshots together once an upstream voting release supports the pinned family.
