#!/bin/bash
# Host-only checks of production artwork shader, appearance and beat envelopes.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HARNESS_ROOT="$(mktemp -d /tmp/goco-background-tests.XXXXXX)"
trap 'rm -rf "$HARNESS_ROOT"' EXIT
mkdir -p "$HARNESS_ROOT/Sources/GoCoCore" "$HARNESS_ROOT/Tests/GoCoCoreTests"
cat > "$HARNESS_ROOT/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "GoCoBackgroundChecks", platforms: [.macOS(.v15)], targets: [
    .target(name: "GoCoCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "GoCoCoreTests", dependencies: ["GoCoCore"], swiftSettings: [.swiftLanguageMode(.v5)])
])
PACKAGE
for source in \
    Sources/GoCo/Core/PlatformCompatibility.swift \
    Sources/GoCo/Core/MainWindowVisibility.swift \
    Sources/GoCo/Core/Player/AudioSpectrum.swift \
    Sources/GoCo/DesignSystem/ArtworkPalette.swift \
    Sources/GoCo/Features/Player/NowPlayingFluidBackground.swift; do
    cp "$PROJECT_ROOT/$source" "$HARNESS_ROOT/Sources/GoCoCore/"
done
cp "$PROJECT_ROOT/Tests/GoCoCoreTests/FluidBackgroundTests.swift" "$HARNESS_ROOT/Tests/GoCoCoreTests/"
swift test --package-path "$HARNESS_ROOT"
