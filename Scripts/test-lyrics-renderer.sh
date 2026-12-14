#!/bin/bash
# Host-only tests of the actual typography/timing sources, independent of
# unrelated application test targets. Never invokes iOS automation.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HARNESS_ROOT="$(mktemp -d /tmp/goco-lyrics-tests.XXXXXX)"
trap 'rm -rf "$HARNESS_ROOT"' EXIT
mkdir -p "$HARNESS_ROOT/Sources/GoCoCore" "$HARNESS_ROOT/Tests/GoCoCoreTests"
cat > "$HARNESS_ROOT/Package.swift" <<'PACKAGE'
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "GoCoLyricsChecks", platforms: [.macOS(.v15)], targets: [
    .target(name: "GoCoCore", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "GoCoCoreTests", dependencies: ["GoCoCore"], swiftSettings: [.swiftLanguageMode(.v5)])
])
PACKAGE
for source in \
    Sources/GoCo/Core/PlatformCompatibility.swift \
    Sources/GoCo/DesignSystem/RubyText.swift \
    Sources/GoCo/Features/Player/KaraokeGlyphRenderer.swift \
    Sources/GoCoMusicKit/Lyrics/LyricModels.swift \
    Sources/GoCoMusicKit/Lyrics/LyricTimingTextAttribute.swift \
    Sources/GoCoMusicKit/Lyrics/TimedLyricTextBuilder.swift \
    Sources/GoCoMusicKit/Lyrics/LyricWordSegmenter.swift \
    Sources/GoCoMusicKit/Lyrics/LyricLongToneEmphasis.swift \
    Sources/GoCoMusicKit/Lyrics/LyricHighlightRevealProgress.swift; do
    cp "$PROJECT_ROOT/$source" "$HARNESS_ROOT/Sources/GoCoCore/"
done
# Use the production model declarations without the API/parser dependencies.
python3 - "$PROJECT_ROOT" "$HARNESS_ROOT" <<'PY'
import pathlib, re, sys
root, harness = map(pathlib.Path, sys.argv[1:])
models = re.split(r'(?:public\s+)?struct ParsedLyrics:', (root / 'Sources/GoCoMusicKit/Models/LyricsParser.swift').read_text())[0]
ruby = (root / 'Sources/GoCoMusicKit/Models/Furigana/RubyAligner.swift').read_text().split('/// Splits a word')[0]
(harness / 'Sources/GoCoCore/Models.swift').write_text(models + '\n' + ruby)
PY
cp "$PROJECT_ROOT/Tests/GoCoCoreTests/KaraokeGlyphVisualStateTests.swift" "$HARNESS_ROOT/Tests/GoCoCoreTests/"
cp "$PROJECT_ROOT/Tests/GoCoCoreTests/KaraokeGlyphRendererTests.swift" "$HARNESS_ROOT/Tests/GoCoCoreTests/"
swift test --package-path "$HARNESS_ROOT"
