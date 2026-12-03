#!/usr/bin/env bash
# Foundation-only transport tests without building the wallet or linking Rust.
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/vizor-request-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
mkdir -p "$test_dir/Sources/NearbySharingCore" "$test_dir/Tests/NearbySharingCoreTests"
cp "$repo_dir/ios/Runner/PaymentRequestDocument.swift" "$test_dir/Sources/NearbySharingCore/"
sed 's/@testable import Runner/@testable import NearbySharingCore/' \
  "$repo_dir/ios/RunnerTests/PaymentRequestDocumentTests.swift" \
  > "$test_dir/Tests/NearbySharingCoreTests/PaymentRequestDocumentTests.swift"
cat > "$test_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "NearbySharingCore", targets: [
    .target(name: "NearbySharingCore"),
    .testTarget(name: "NearbySharingCoreTests", dependencies: ["NearbySharingCore"]),
])
SWIFT
swift test --package-path "$test_dir"
