// swift-tools-version: 6.5
import Foundation
import PackageDescription

let packageDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let ghosttyMacOSLibraryDirectory = "\(packageDirectory)/Frameworks/GhosttyKit.xcframework/macos-arm64"
let liveChecks = ProcessInfo.processInfo.environment["POMNI_LIVE_CHECKS"] != nil

let package = Package(
    name: "Pomni",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(
            name: "Pomni",
            targets: ["PomniApp"]
        ),
        .executable(
            name: "pomnictl",
            targets: ["PomniCtl"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1")
    ],
    targets: [
        .binaryTarget(
            name: "GhosttyKit",
            path: "Frameworks/GhosttyKit.xcframework"
        ),
        .target(
            name: "PomniAutomation",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ]
        ),
        .target(
            name: "PomniIPC",
            dependencies: ["PomniAutomation"],
            path: "Sources/PomniIPC",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ]
        ),
        .target(
            name: "PomniLayerCorners",
            path: "Sources/PomniLayerCorners",
            cSettings: [
                .treatAllWarnings(as: .error)
            ]
        ),
        .target(
            name: "PomniLauncherSPI",
            path: "Sources/PomniLauncherSPI",
            cSettings: [
                .treatAllWarnings(as: .error)
            ]
        ),
        .target(
            name: "Pomni",
            dependencies: [
                "GhosttyKit",
                "PomniAutomation",
                "PomniIPC",
                "PomniLayerCorners",
                "PomniLauncherSPI",
                .product(name: "Yams", package: "Yams")
            ],
            path: "Sources/Pomni",
            resources: [
                .process("Resources/PomniLaunchLockup.pdf"),
                .process("Resources/PomniStatusTemplate.pdf"),
                .process("Resources/kitty-quake-control.py")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error),
                .interoperabilityMode(.C),
                .unsafeFlags([
                    "-Xfrontend", "-disable-round-trip-debug-types"
                ])
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedLibrary("z"),
                .linkedLibrary("c++"),
                .unsafeFlags(["-L\(ghosttyMacOSLibraryDirectory)"]),
                .unsafeFlags(["-F/System/Library/PrivateFrameworks", "-framework", "SkyLight"])
            ]
        ),
        .executableTarget(
            name: "PomniApp",
            dependencies: ["Pomni"],
            path: "Sources/PomniApp",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ]
        ),
        .executableTarget(
            name: "PomniCtl",
            dependencies: ["PomniAutomation", "PomniIPC"],
            path: "Sources/PomniCtl",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ]
        ),
        .executableTarget(
            name: "LauncherCaptureFixture",
            path: "Tests/LauncherCaptureFixture",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ]
        ),
        .testTarget(
            name: "PomniTests",
            dependencies: [
                "Pomni", "PomniAutomation", "PomniCtl", "PomniLayerCorners",
                "LauncherCaptureFixture"
            ],
            path: "Tests/PomniTests",
            resources: [
                .copy("Fixtures")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .treatAllWarnings(as: .error)
            ] + (liveChecks ? [.define("POMNI_LIVE_CHECKS")] : [])
        )
    ]
)
