// swift-tools-version: 6.1
import Foundation
import PackageDescription

// Command Line Tools (no Xcode) ship Testing.framework outside the default
// search paths. Opt in with GOCO_CLT_TESTING=1 to wire it up so `swift test`
// works there; leave it unset with Xcode (and in CI), where these flags are
// unnecessary.
//
// After a full .build wipe on a CLT-only machine, `swift test` needs a
// two-phase dance (SPM's derived runner compiles without these settings, so
// its canImport(Testing) fails and it silently runs 0 tests; but exposing
// the swiftmodule during the test-target compile kills the framework
// autolink and the link fails with undefined Testing symbols):
//   1. Build once (GOCO_CLT_TESTING=1 swift build --build-tests) with NO
//      Testing.swiftmodule symlink present, so the test objects compile
//      against the framework (autolink intact).
//   2. ln -sfn "$CLT/Frameworks/Testing.framework/Versions/A/Modules/\
//      Testing.swiftmodule" .build/arm64-apple-macosx/debug/Modules/ ,
//      rm -rf .build/arm64-apple-macosx/debug/GoCoPackageTests.derived ,
//      then GOCO_CLT_TESTING=1 swift test — the runner regenerates with
//      Testing visible while the cached test objects keep their autolink
//      records.
let cltDeveloperDir = "/Library/Developer/CommandLineTools/Library/Developer"
let cltHasTesting = ProcessInfo.processInfo.environment["GOCO_CLT_TESTING"] == "1"
let cltTestingSwiftSettings: [SwiftSetting] = cltHasTesting
    ? [.unsafeFlags(["-F", cltDeveloperDir + "/Frameworks"])]
    : []
let cltTestingLinkerSettings: [LinkerSetting] = cltHasTesting
    ? [.unsafeFlags([
        "-F", cltDeveloperDir + "/Frameworks",
        "-Xlinker", "-rpath", "-Xlinker", cltDeveloperDir + "/Frameworks",
        "-Xlinker", "-rpath", "-Xlinker", cltDeveloperDir + "/usr/lib",
    ])]
    : []

let package = Package(
    name: "GoCo",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("15.0"), .iOS("16.0"), .watchOS("10.0")],
    products: [
        .library(name: "GoCoMusicKit", targets: ["GoCoMusicKit"]),
        .library(name: "GoCoCore", targets: ["GoCoCore"]),
    ],
    targets: [
        .target(
            name: "GoCoMusicKit",
            path: "Sources/GoCoMusicKit",
            resources: [.copy("API/QishuiVerificationAssets")],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .target(
            name: "GoCoCore",
            dependencies: [
                "GoCoMusicKit",
                .target(name: "GoCoObjC", condition: .when(platforms: [.macOS])),
                .target(name: "GoCoAudioTag", condition: .when(platforms: [.iOS, .macOS])),
            ],
            path: "Sources/GoCo",
            exclude: ["Resources"],
            resources: [.copy("Features/Home/QishuiModeIcons")],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // Objective-C exception catching for the playback engine (macOS only):
        // AVFAudio reports some failures as NSExceptions Swift cannot catch.
        .target(
            name: "GoCoObjC",
            path: "Sources/GoCoObjC"
        ),
        // Vendored static TagLib C++ engine (commit a27dca557e85db1e23de33d2118cde87c8f32770)
        // with utfcpp headers. Consumed internally by GoCoAudioTagC.
        .target(
            name: "CTagLib",
            path: "Sources/CTagLib",
            exclude: [
                "config.h",
                "taglib_config.h",
                "taglib/ape/ape-tag-format.txt",
                "taglib/mpeg/id3v2/id3v2.2.0.txt",
                "taglib/mpeg/id3v2/id3v2.3.0.txt",
                "taglib/mpeg/id3v2/id3v2.4.0-frames.txt",
                "taglib/mpeg/id3v2/id3v2.4.0-structure.txt",
                "taglib/toolkit/propertymapping.dox",
                "taglib/toolkit/tlist.tcc",
                "taglib/toolkit/tmap.tcc",
            ],
            sources: ["taglib"],
            publicHeadersPath: "include",
            cxxSettings: [
                .define("HAVE_CONFIG_H"),
                .define("TAGLIB_STATIC"),
                .define("MAKE_TAGLIB_LIB"),
                .headerSearchPath("."),
                .headerSearchPath("utfcpp"),
                .headerSearchPath("taglib"),
                .headerSearchPath("taglib/toolkit"),
                .headerSearchPath("taglib/mpeg"),
                .headerSearchPath("taglib/mpeg/id3v1"),
                .headerSearchPath("taglib/mpeg/id3v2"),
                .headerSearchPath("taglib/mpeg/id3v2/frames"),
                .headerSearchPath("taglib/ogg"),
                .headerSearchPath("taglib/ogg/flac"),
                .headerSearchPath("taglib/ogg/vorbis"),
                .headerSearchPath("taglib/ogg/speex"),
                .headerSearchPath("taglib/ogg/opus"),
                .headerSearchPath("taglib/flac"),
                .headerSearchPath("taglib/ape"),
                .headerSearchPath("taglib/mpc"),
                .headerSearchPath("taglib/wavpack"),
                .headerSearchPath("taglib/mp4"),
                .headerSearchPath("taglib/asf"),
                .headerSearchPath("taglib/riff"),
                .headerSearchPath("taglib/riff/aiff"),
                .headerSearchPath("taglib/riff/wav"),
                .headerSearchPath("taglib/trueaudio"),
                .headerSearchPath("taglib/mod"),
                .headerSearchPath("taglib/s3m"),
                .headerSearchPath("taglib/it"),
                .headerSearchPath("taglib/xm"),
                .headerSearchPath("taglib/dsf"),
                .headerSearchPath("taglib/dsdiff"),
                .headerSearchPath("taglib/shorten"),
                .headerSearchPath("taglib/matroska"),
                .headerSearchPath("taglib/matroska/ebml"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("c++"),
            ]
        ),
        // Pure-C ABI bridge over TagLib + Lyrico's frame-patching tag writer.
        .target(
            name: "GoCoAudioTagC",
            dependencies: ["CTagLib"],
            path: "Sources/GoCoAudioTagC",
            publicHeadersPath: "include",
            cxxSettings: [
                .define("TAGLIB_STATIC"),
                .headerSearchPath("../CTagLib"),
                .headerSearchPath("../CTagLib/taglib"),
                .headerSearchPath("../CTagLib/taglib/toolkit"),
                .headerSearchPath("../CTagLib/taglib/asf"),
                .headerSearchPath("../CTagLib/taglib/mpeg"),
                .headerSearchPath("../CTagLib/taglib/mpeg/id3v1"),
                .headerSearchPath("../CTagLib/taglib/mpeg/id3v2"),
                .headerSearchPath("../CTagLib/taglib/mpeg/id3v2/frames"),
                .headerSearchPath("../CTagLib/taglib/ogg"),
                .headerSearchPath("../CTagLib/taglib/ogg/vorbis"),
                .headerSearchPath("../CTagLib/taglib/ogg/opus"),
                .headerSearchPath("../CTagLib/taglib/flac"),
                .headerSearchPath("../CTagLib/taglib/mp4"),
                .headerSearchPath("../CTagLib/taglib/ape"),
                .headerSearchPath("../CTagLib/taglib/riff"),
                .headerSearchPath("../CTagLib/taglib/riff/wav"),
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("c++"),
            ]
        ),
        .target(
            name: "GoCoAudioTag",
            dependencies: ["GoCoAudioTagC"],
            path: "Sources/GoCoAudioTag",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        // NOTE: Tests/StreamingPlaybackTests is deliberately NOT a target here.
        // Those files `@testable import DeckHarness`, a module that only exists
        // inside the throwaway package Scripts/test-streaming-playback.sh builds
        // in /tmp from Sources/GoCo/Core/Player/Streaming plus a few cache
        // helpers. Adding them as a .testTarget of this package would not
        // compile. Run them with `make test-streaming` (CI wires it in as a
        // non-blocking step, because one case asserts a real audio clock).
        .testTarget(
            name: "GoCoCoreTests",
            dependencies: [
                "GoCoMusicKit",
                "GoCoCore",
                .target(name: "GoCoObjC", condition: .when(platforms: [.macOS])),
                .target(name: "GoCoAudioTag", condition: .when(platforms: [.iOS, .macOS])),
            ],
            path: "Tests/GoCoCoreTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ] + cltTestingSwiftSettings,
            linkerSettings: cltTestingLinkerSettings
        ),
    ],
    cxxLanguageStandard: .cxx17
)
