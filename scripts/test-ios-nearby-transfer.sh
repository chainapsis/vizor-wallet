#!/usr/bin/env bash
# Real Network.framework TLS loopback plus bounded protocol tests. Does not
# advertise Bonjour, invoke SharePlay, or establish physical P2P Wi-Fi.
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/vizor-nearby-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
mkdir -p "$test_dir/Sources/NearbyCore" "$test_dir/Tests/NearbyCoreTests"
for source in PaymentRequestDocument NearbyTransferProtocol NearbyPeerConnection; do
  cp "$repo_dir/ios/Runner/$source.swift" "$test_dir/Sources/NearbyCore/"
done
for test in NearbyTransferProtocolTests NearbyPeerConnectionTests; do
  sed 's/@testable import Runner/@testable import NearbyCore/' \
    "$repo_dir/ios/RunnerTests/$test.swift" > "$test_dir/Tests/NearbyCoreTests/$test.swift"
done
cat > "$test_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NearbyCore", platforms: [.macOS(.v12)], targets: [
  .target(name: "NearbyCore"),
  .testTarget(name: "NearbyCoreTests", dependencies: ["NearbyCore"]),
])
SWIFT
swift test --package-path "$test_dir"
