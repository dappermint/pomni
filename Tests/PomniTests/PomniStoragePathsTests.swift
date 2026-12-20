// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class PomniStoragePathsTests: XCTestCase {
    func testOnlySupportedDevBundleUsesDevDirectories() {
        let home = URL(fileURLWithPath: "/Users/contributor", isDirectory: true)
        let cases: [(String?, String)] = [
            (nil, "pomni"),
            ("io.github.dappermint.Pomni", "pomni"),
            ("com.example.Other.dev", "pomni"),
            ("io.github.dappermint.Pomni.dev", "pomni-dev")
        ]

        for (bundleIdentifier, directory) in cases {
            let paths = PomniStoragePaths.resolve(
                environment: [:],
                homeDirectory: home,
                bundleIdentifier: bundleIdentifier
            )
            XCTAssertEqual(paths.configDirectory.path, "/Users/contributor/.config/\(directory)")
            XCTAssertEqual(paths.stateDirectory.path, "/Users/contributor/.local/state/\(directory)")
            XCTAssertEqual(paths.diagnosticsDirectory.path, "/Users/contributor/.local/state/\(directory)/diagnostics")
        }
    }

    func testAbsoluteXDGOverridesKeepReleaseAndDevSeparate() {
        for (bundleIdentifier, directory) in [
            ("io.github.dappermint.Pomni", "pomni"),
            ("io.github.dappermint.Pomni.dev", "pomni-dev")
        ] {
            let paths = PomniStoragePaths.resolve(
                environment: ["XDG_CONFIG_HOME": "/custom/config/", "XDG_STATE_HOME": "/custom/state/"],
                homeDirectory: URL(fileURLWithPath: "/Users/contributor", isDirectory: true),
                bundleIdentifier: bundleIdentifier
            )

            XCTAssertEqual(paths.configDirectory.path, "/custom/config/\(directory)")
            XCTAssertEqual(paths.stateDirectory.path, "/custom/state/\(directory)")
        }
    }

    func testInvalidXDGOverridesUseDefaultBaseDirectories() {
        for bundleIdentifier in ["io.github.dappermint.Pomni", "io.github.dappermint.Pomni.dev"] {
            for invalidPath in ["", "relative/path", "~/custom"] {
                let home = URL(fileURLWithPath: "/Users/contributor", isDirectory: true)
                let paths = PomniStoragePaths.resolve(
                    environment: ["XDG_CONFIG_HOME": invalidPath, "XDG_STATE_HOME": invalidPath],
                    homeDirectory: home,
                    bundleIdentifier: bundleIdentifier
                )
                let defaults = PomniStoragePaths.resolve(
                    environment: [:],
                    homeDirectory: home,
                    bundleIdentifier: bundleIdentifier
                )

                XCTAssertEqual(paths, defaults, invalidPath)
            }
        }
    }

    @MainActor
    func testReleaseAndDevPersistSettingsAndStateIndependently() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("PomniStoragePathsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let releasePaths = PomniStoragePaths.resolve(environment: [:], homeDirectory: home)
        let devPaths = PomniStoragePaths.resolve(
            environment: [:],
            homeDirectory: home,
            bundleIdentifier: "io.github.dappermint.Pomni.dev"
        )
        let releaseSettings = SettingsFilePersistence(
            directory: releasePaths.configDirectory, startWatching: false, deferSaves: false
        )
        let devSettings = SettingsFilePersistence(
            directory: devPaths.configDirectory, startWatching: false, deferSaves: false
        )
        var releaseExport = releaseSettings.load()
        releaseExport.gaps.size = 12
        try releaseSettings.saveImmediately(releaseExport)
        var devExport = devSettings.load()
        devExport.gaps.size = 24
        try devSettings.saveImmediately(devExport)

        XCTAssertEqual(releaseSettings.load().gaps.size, 12)
        XCTAssertEqual(devSettings.load().gaps.size, 24)

        let releaseState = RuntimeStateStore(directory: releasePaths.stateDirectory, deferSaves: false)
        releaseState.updaterSkippedReleaseTag = "release"
        let devState = RuntimeStateStore(directory: devPaths.stateDirectory, deferSaves: false)
        XCTAssertNil(devState.updaterSkippedReleaseTag)
        devState.updaterSkippedReleaseTag = "dev"

        XCTAssertEqual(
            RuntimeStateStore(directory: releasePaths.stateDirectory, deferSaves: false).updaterSkippedReleaseTag,
            "release"
        )
        XCTAssertEqual(
            RuntimeStateStore(directory: devPaths.stateDirectory, deferSaves: false).updaterSkippedReleaseTag,
            "dev"
        )
    }
}
