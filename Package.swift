// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "iPhoneStudioKit",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .library(name: "StudioCore", targets: ["StudioCore"]),
        .library(name: "StudioLANVid", targets: ["StudioLANVid"]),
        .library(name: "StudioMedia", targets: ["StudioMedia"]),
        .library(name: "StudioMacUI", targets: ["StudioMacUI"]),
        .library(name: "StudioIOSUI", targets: ["StudioIOSUI"])
    ],
    targets: [
        .binaryTarget(
            name: "LanVidCore",
            path: "Vendor/LanVidCore.xcframework"
        ),
        .target(
            name: "StudioCore",
            path: "Sources/StudioCore"
        ),
        .target(
            name: "StudioLANVid",
            dependencies: ["StudioCore", "LanVidCore"],
            path: "Sources/StudioLANVid",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreMIDI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
                .linkedFramework("SystemConfiguration", .when(platforms: [.macOS])),
                .linkedLibrary("c++")
            ]
        ),
        .target(
            name: "StudioVST3Host",
            path: "Sources/StudioVST3Host",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("c++")
            ]
        ),
        .target(
            name: "StudioMedia",
            dependencies: ["StudioCore", "StudioLANVid", "StudioVST3Host"],
            path: "Sources/StudioMedia"
        ),
        .target(
            name: "StudioMacUI",
            dependencies: ["StudioCore", "StudioLANVid", "StudioMedia", "StudioVST3Host"],
            path: "Sources/StudioMacUI"
        ),
        .target(
            name: "StudioIOSUI",
            dependencies: ["StudioCore", "StudioLANVid", "StudioMedia"],
            path: "Sources/StudioIOSUI"
        ),
        .testTarget(
            name: "StudioCoreTests",
            dependencies: ["StudioCore"],
            path: "Tests/StudioCoreTests"
        ),
        .testTarget(
            name: "StudioLANVidTests",
            dependencies: ["StudioCore", "StudioLANVid"],
            path: "Tests/StudioLANVidTests"
        ),
        .testTarget(
            name: "StudioMediaTests",
            dependencies: ["StudioCore", "StudioLANVid", "StudioMedia"],
            path: "Tests/StudioMediaTests"
        ),
        .testTarget(
            name: "StudioMacTests",
            dependencies: ["StudioCore", "StudioLANVid", "StudioMedia", "StudioMacUI", "StudioIOSUI"],
            path: "Tests/StudioMacTests"
        ),
        .testTarget(
            name: "StudioIOSTests",
            dependencies: ["StudioCore", "StudioLANVid", "StudioMedia", "StudioIOSUI"],
            path: "Tests/StudioIOSTests"
        )
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
