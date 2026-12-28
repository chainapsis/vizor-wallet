# Vizor Lab iPhone proving benchmark

This standalone tool contains the Rust prover used by Vizor Lab build 434 and
its Mac verifier. The wallet app and its dependency graph stay unchanged.
All inputs are synthetic. The fixture spending key is public test data.

Each workload compiles its keys once and generates three independent proof
sets on one thread. The timer includes proving and in-memory serialization.
It excludes setup, preparing notes, signing, writing files and verifying.
The iOS scheduler chooses the core.

| Workload | Proofs in one measured run |
| --- | --- |
| `sapling` | Two-input Sapling withdrawal |
| `orchard` | Authorization, ten-note Orchard recovery and 10×2 JoinSplit validity with padded Ironwood inputs |
| `ironwood` | Authorization and 10×2 JoinSplit validity with ten Ironwood inputs |
| `pay2` | 2×2 Ironwood payment including one Bonsai Lite W375 signature check |
| `pay5` | 5×5 Ironwood payment including one Bonsai Lite W375 signature check |

The key switch timer covers authorization on the phone. The component rows
let you exclude it when estimating the phone work with a hardware wallet.
There is no physical signing device in this benchmark.

## Replay a saved run

Run these commands from `tools/vizor-lab` on macOS. Supply the directory
containing `timing.csv` and the corresponding proof files.

```sh
cargo run --release --locked --bin vizor-lab -- /path/to/proofs/orchard orchard
```

The verifier reconstructs the public inputs, checks all three sets, and writes
`checked.csv` alongside the proofs. It checks each switch as a complete set.
The reported median is the middle elapsed time across the three runs.

## Run on an iPhone

Use a paired iPhone with the separate Vizor Lab build 434 installed, Xcode
command-line tools and Python 3. Keep the phone unlocked and idle. Pass its
name or identifier and the Lab bundle identifier.

```sh
bash device.sh "$DEVICE" "$LAB_BUNDLE_ID"
```

The script relaunches only the Lab app, selects one workload at a time,
copies the proofs into a fresh directory under `runs/`, and verifies them.
The Lab shell uses its original 2×2 launch slot for all workloads. Read
the case from `timing.csv`. Its `prove` rows contain the run number, wall
and thread CPU milliseconds, initial and final iOS thermal states (zero
means nominal), and total proof bytes. The `part` rows give milliseconds
for each key switch component.

## Rebuild the prover

The iPhone build uses the existing Lab host with its `vizor416_prove`
interface. The signed Flutter host, provisioning profile and developer
identity are local prerequisites. This crate builds the replacement
framework binary and the verifier independently of the wallet build.

```sh
rustup target add aarch64-apple-ios
cargo build --release --locked --target aarch64-apple-ios --lib
```

In a copy of the Lab app, replace `Frameworks/Hinoki2.framework/Hinoki2`
with `target/aarch64-apple-ios/release/libvizor_lab.dylib`. Set the install
name to `@rpath/Hinoki2.framework/Hinoki2` with `install_name_tool -id`.
Sign the framework first and then the app with the Lab entitlements.
Verify the signature and install the copy using Xcode.
