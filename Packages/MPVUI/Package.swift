// swift-tools-version: 6.2

import PackageDescription

// Cross-compilation evaluates the manifest on the host. The Android build and
// Skip supply this flag so Apple artifacts never enter the Android graph.
let android = (Context.environment["TARGET_OS_ANDROID"] ?? "0") != "0"

// The Mac build uses a separate dynamic framework. See MacRelease/Player.
private let playback: [Target.Dependency] = android ? [] : [
    .target(name: "Libmpv-LGPL", condition: .when(platforms: [.macOS])),
    .target(name: "Libmpv-GPL", condition: .when(platforms: [.iOS, .tvOS, .visionOS])),
]

private let binaryTargets: [Target] = android ? [] : [
    .binaryTarget(name: "Libmpv-LGPL", path: "Libmpv-LGPL.zip"),
    .binaryTarget(
        name: "Libmpv-GPL",
        url: "https://github.com/LePips/MPVUI/releases/download/0.12.0/Libmpv.xcframework.zip",
        checksum: "d905ec40885fdee5e68a5c09544fd8f2b8f7cf59155b064f39b81189f4714563"
    ),
]

let package = Package(
    name: "MPVUI",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
    ],
    products: [.library(name: "MPVCore", targets: ["MPVCore"])] + (android ? [.library(
        name: "MPVCoreAndroid",
        type: .dynamic,
        targets: ["MPVCoreAndroid"]
    )] : []) + (android ? [] : [
        .library(
            name: "MPVUI",
            targets: ["MPVUI"]
        ),
    ]),
    dependencies: [],
    targets: [
        .target(
            name: "CMPV",
            dependencies: playback,
            path: "Sources/CMPV",
            publicHeadersPath: "include",
            linkerSettings: android ? [.linkedLibrary("mpv")] : []
        ),
        .target(
            name: "MPVCore",
            dependencies: ["CMPV"],
            path: "Sources/MPVCore",
            exclude: android ? ["PrivacyInfo.xcprivacy"] : [],
            resources: android ? [] : [.process("PrivacyInfo.xcprivacy")]
        ),
    ] + (android ? [.target(name: "MPVCoreAndroid", dependencies: ["MPVCore", "CMPV"], path: "Sources/MPVCoreAndroid")] : []) +
        (android ? [] : [
            .target(
                name: "MPVUI",
                dependencies: playback + [
                    "MPVCore",
                    .target(name: "_MPVUIPictureInPicture", condition: .when(platforms: [.macOS])),
                ],
                path: "Sources",
                exclude: ["MPVCore", "MPVCoreAndroid", "CMPV", "Player/PictureInPicture/_MPVUIPictureInPicture"],
                sources: ["Engine", "Models", "Player", "Views", "MPVCoreExports.swift"],
                resources: [.process("PrivacyInfo.xcprivacy")],
                linkerSettings: [
                    .linkedFramework("AVFoundation"),
                    .linkedFramework("AVKit"),
                    .linkedFramework("CoreImage"),
                    .linkedFramework("AudioToolbox"),
                    .linkedFramework("CoreAudio"),
                    .linkedFramework("CoreFoundation"),
                    .linkedFramework("CoreGraphics"),
                    .linkedFramework("CoreMedia"),
                    .linkedFramework("CoreText"),
                    .linkedFramework("CoreVideo"),
                    .linkedFramework("Foundation"),
                    .linkedFramework("IOSurface"),
                    .linkedFramework("Metal"),
                    .linkedFramework("QuartzCore"),
                    .linkedFramework("Security"),
                    .linkedFramework("VideoToolbox"),
                    .linkedFramework("AppKit", .when(platforms: [.macOS])),
                    .linkedFramework("OpenGL", .when(platforms: [.macOS])),
                    .linkedFramework("IOKit", .when(platforms: [.macOS])),
                    .linkedFramework("UIKit", .when(platforms: [.iOS, .tvOS, .visionOS])),
                    .linkedLibrary("bz2"),
                    .linkedLibrary("iconv"),
                    .linkedLibrary("expat"),
                    .linkedLibrary("resolv"),
                    .linkedLibrary("xml2"),
                    .linkedLibrary("z"),
                    .linkedLibrary("c++"),
                ]
            ),
            .target(
                name: "_MPVUIPictureInPicture",
                path: "Sources/Player/PictureInPicture/_MPVUIPictureInPicture",
                publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("AppKit", .when(platforms: [.macOS]))]
            ),
        ]) + binaryTargets,
    swiftLanguageModes: [.v6]
)
