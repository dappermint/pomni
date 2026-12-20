// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import SwiftUI
import Synchronization
import XCTest

private let installedCanaryTag = "canary-20261024-0439-40061526227-1"
private let nextCanaryTag = "canary-20261025-0437-40161156174-1"

private func makeRelease(_ tag: String, published: Double, draft: Bool = false) -> GitHubRelease {
    GitHubRelease(
        tagName: tag,
        name: tag,
        body: "Release notes",
        releasePageURL: URL(string: "https://github.com/dappermint/pomni/releases/tag/\(tag)")!,
        publishedAt: Date(timeIntervalSince1970: published),
        isPrerelease: tag.hasPrefix("canary-") || tag.hasPrefix("beta-"),
        isDraft: draft
    )
}

private func canaryArchive() -> ReleaseArchive? {
    let url = URL(string: ReleaseArchive.downloadPrefix + "\(nextCanaryTag)/Pomni-canary-\(nextCanaryTag).zip")!
    return ReleaseArchive(
        name: url.lastPathComponent, url: url, digest: "sha256:" + String(repeating: "a", count: 64), tag: nextCanaryTag
    )
}

final class GitHubReleaseUpdateTests: XCTestCase {
    func testCanaryComparesEmbeddedTagWithoutInstalledReleaseRecord() {
        let newer = makeRelease(nextCanaryTag, published: 100)
        XCTAssertTrue(newer.isNewer(than: installedCanaryTag))
        XCTAssertFalse(newer.isNewer(than: nextCanaryTag))
        XCTAssertFalse(makeRelease(installedCanaryTag, published: 900).isNewer(than: nextCanaryTag))
        XCTAssertEqual(newer.homebrewUpdateCommand, "brew upgrade --cask pomni@canary")
        XCTAssertEqual(newer.skipKey, nextCanaryTag)
    }

    func testCanaryRerunsUseNumericAttemptOrderAndAcceptLegacyTags() {
        let newer = makeRelease("canary-20261025-0437-40161156174-10", published: 100)
        XCTAssertTrue(newer.isNewer(than: "canary-20261025-0437-40161156174-9"))
        XCTAssertTrue(newer.isNewer(than: "canary-20261025-0437"))
        XCTAssertTrue(makeRelease("canary-20261026-0437", published: 200).isNewer(than: newer.tagName))
    }

    func testStableKeepsNumericComparisonAndRejectsCrossChannelUpdates() {
        let stable = makeRelease("v0.7.10", published: 100)
        let canary = makeRelease(nextCanaryTag, published: 200)
        XCTAssertTrue(stable.isNewer(than: "0.7.9"))
        XCTAssertFalse(stable.isNewer(than: "0.7.10"))
        XCTAssertFalse(stable.isNewer(than: "0.7.11"))
        XCTAssertFalse(stable.isNewer(than: installedCanaryTag))
        XCTAssertFalse(canary.isNewer(than: "0.7.6"))
        XCTAssertFalse(canary.isNewer(than: "canary-invalid"))
        XCTAssertFalse(makeRelease(nextCanaryTag, published: 300, draft: true).isNewer(than: installedCanaryTag))
        XCTAssertEqual(stable.homebrewUpdateCommand, "brew upgrade pomni")
        XCTAssertEqual(stable.skipKey, "0.7.10")
    }

    func testBundleChannelComesFromExplicitCanaryMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (index, tag) in [nil, installedCanaryTag, "v0.7.6", "canary-invalid"].enumerated() {
            let bundleURL = directory.appendingPathComponent("Test\(index).app")
            let contents = bundleURL.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info = ["CFBundleIdentifier": "app.test.\(UUID().uuidString)", "CFBundleShortVersionString": "0.7.6"]
            info["POMNICanaryTag"] = tag
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            XCTAssertEqual(bundle.appVersion, "0.7.6")
            XCTAssertEqual(bundle.canaryReleaseTag, tag == installedCanaryTag ? tag : nil)
        }
    }
}

@MainActor
final class UpdateCoordinatorTests: XCTestCase {
    private final class ReleaseStub: GitHubReleaseFetching {
        let release: GitHubRelease?
        let expectedCanary: Bool

        init(_ release: GitHubRelease?, expectedCanary: Bool) {
            self.release = release
            self.expectedCanary = expectedCanary
        }

        func fetchLatestRelease(forCanary: Bool) async throws -> GitHubRelease? {
            XCTAssertEqual(forCanary, expectedCanary)
            return release
        }
    }

    private final class WindowStub: UpdateWindowControlling {
        var closeCount = 0
        var configuration: UpdatePopupConfiguration?
        var onEvent: (() -> Void)?
        var alertTitle: String?

        func show(configuration: UpdatePopupConfiguration) {
            self.configuration = configuration
            onEvent?()
        }

        func close() {
            closeCount += 1
        }
    }

    private final class InstallerStub: AppUpdateInstalling {
        var canInstall = true
        var failure: Error?
        var relaunchFailure: Error?
        var installed = false
        var events: [String] = []
        var onDownload: (() -> Void)?
        var onInstalling: (() -> Void)?

        func isInstalled(_ release: GitHubRelease) -> Bool {
            installed
        }

        func install(_ release: GitHubRelease, progress: UpdateProgress) async throws {
            events.append("install")
            onDownload?()
            try Task.checkCancellation()
            progress.phase = .installing
            onInstalling?()
            try Task.checkCancellation()
            if let failure { throw failure }
            installed = true
        }

        func relaunch() throws {
            events.append("relaunch")
            if let relaunchFailure { throw relaunchFailure }
        }
    }

    func testInstallIsOfferedOnlyForWritableBundleWithVerifiedArchive() async throws {
        let archive = canaryArchive()
        let offers: [String: (ReleaseArchive?, Bool)] = [
            "archive and writable": (archive, true),
            "no archive": (nil, true),
            "read-only bundle": (archive, false)
        ]
        for (name, (archive, writable)) in offers {
            let window = WindowStub()
            let shown = expectation(description: name)
            window.onEvent = { shown.fulfill() }
            let installer = InstallerStub()
            installer.canInstall = writable
            let (coordinator, _) = makeCoordinator(window: window, canary: true, archive: archive, installer: installer)
            coordinator.checkForUpdatesManually()
            await fulfillment(of: [shown], timeout: failureBound)
            XCTAssertEqual(window.configuration?.installUpdate != nil, name == "archive and writable", name)
        }
    }

    func testOnlyDownloadingCanBeCancelledAndInstallationWaitsForExplicitRestart() async throws {
        let window = WindowStub()
        let installer = InstallerStub()
        let (coordinator, runtime) = makeCoordinator(
            window: window, canary: true, archive: canaryArchive(), installer: installer
        )
        await coordinator.startAutomaticChecks()?.value
        let popup = try XCTUnwrap(window.configuration)
        let install = try XCTUnwrap(popup.installUpdate)
        installer.onDownload = {
            XCTAssertEqual(popup.progress.phase, .downloading)
            popup.cancelDownload()
            XCTAssertEqual(popup.progress.phase, .cancelling)
            install()
        }
        install()
        await coordinator.installTask?.value
        XCTAssertFalse(installer.installed)
        XCTAssertNil(window.alertTitle)
        XCTAssertEqual(popup.progress.phase, .available)

        installer.onDownload = nil
        installer.onInstalling = {
            XCTAssertEqual(popup.progress.phase, .installing)
            popup.cancelDownload()
            popup.restartNow()
            popup.skipThisVersion()
            popup.openReleasePage()
            popup.notNow()
        }
        install()
        install()
        await coordinator.installTask?.value
        XCTAssertTrue(installer.installed)
        XCTAssertEqual(popup.progress.phase, .installed)
        XCTAssertEqual(installer.events, ["install", "install"])
        XCTAssertNil(runtime.updaterSkippedReleaseTag)
        XCTAssertEqual(window.closeCount, 0)

        popup.notNow()
        XCTAssertEqual(window.closeCount, 1)
        coordinator.checkForUpdatesManually()
        let reopened = try XCTUnwrap(window.configuration)
        XCTAssertEqual(reopened.progress.phase, .installed)
        reopened.restartNow()
        XCTAssertEqual(installer.events, ["install", "install", "relaunch"])
        XCTAssertEqual(window.closeCount, 2)
    }

    func testInstallAndRestartErrorsCanBeRetriedWithoutInstallingTwice() async throws {
        let window = WindowStub()
        let installer = InstallerStub()
        let (coordinator, _) = makeCoordinator(
            window: window, canary: true, archive: canaryArchive(), installer: installer
        )
        await coordinator.startAutomaticChecks()?.value
        let popup = try XCTUnwrap(window.configuration)
        let install = try XCTUnwrap(popup.installUpdate)

        installer.failure = AppSelfUpdateError.digestMismatch
        install()
        await coordinator.installTask?.value
        XCTAssertEqual(window.alertTitle, "Could Not Install Update")
        XCTAssertEqual(popup.progress.phase, .available)

        installer.failure = nil
        install()
        await coordinator.installTask?.value
        installer.relaunchFailure = AppSelfUpdateError.missingApp
        popup.restartNow()
        XCTAssertEqual(window.alertTitle, "Could Not Relaunch Pomni")
        XCTAssertEqual(popup.progress.phase, .installed)
        XCTAssertEqual(window.closeCount, 0)

        installer.relaunchFailure = nil
        install()
        popup.restartNow()
        XCTAssertEqual(installer.events, ["install", "install", "relaunch", "relaunch"])
        XCTAssertEqual(window.closeCount, 1)
    }

    func testCanaryPopupCopiesCanaryCommandAndSkipsOnlyItsExactRelease() async throws {
        let window = WindowStub()
        let shown = expectation(description: "Canary update shown")
        window.onEvent = { shown.fulfill() }
        var command: String?
        let (coordinator, runtime) = makeCoordinator(window: window, canary: true, copiedCommand: { command = $0 })

        coordinator.checkForUpdatesManually()
        await fulfillment(of: [shown], timeout: failureBound)

        let configuration = try XCTUnwrap(window.configuration)
        XCTAssertEqual(configuration.currentVersion, installedCanaryTag)
        XCTAssertEqual(configuration.latestVersion, nextCanaryTag)
        configuration.copyCommand()
        XCTAssertEqual(command, "brew upgrade --cask pomni@canary")
        configuration.skipThisVersion()
        XCTAssertEqual(runtime.updaterSkippedReleaseTag, nextCanaryTag)

        window.onEvent = nil
        window.configuration = nil
        coordinator.checkForUpdatesManually()
        XCTAssertEqual(window.configuration?.latestVersion, nextCanaryTag)
    }

    func testStablePopupKeepsStableChannelAndCommand() async throws {
        let window = WindowStub()
        let shown = expectation(description: "Stable update shown")
        window.onEvent = { shown.fulfill() }
        let (coordinator, runtime) = makeCoordinator(window: window, canary: false)

        coordinator.checkForUpdatesManually()
        await fulfillment(of: [shown], timeout: failureBound)

        let configuration = try XCTUnwrap(window.configuration)
        XCTAssertEqual(configuration.latestVersion, "0.8.0")
        XCTAssertEqual(configuration.homebrewUpdateCommand, "brew upgrade pomni")
        configuration.skipThisVersion()
        XCTAssertEqual(runtime.updaterSkippedReleaseTag, "0.8")
    }

    func testInstallActionsFitThePopupWithoutWrappingOnEitherChannel() async throws {
        _ = NSApplication.shared
        let availableWidth = UpdatePopupView.size.width - 2 * UpdatePopupView.contentPadding
        for canary in [false, true] {
            let window = WindowStub()
            let (coordinator, _) = makeCoordinator(window: window, canary: canary)
            await coordinator.startAutomaticChecks()?.value
            var configuration = try XCTUnwrap(window.configuration)
            configuration.installUpdate = {}
            for phase in [UpdateProgress.Phase.available, .downloading, .cancelling, .installing, .installed] {
                configuration.progress.phase = phase
                let row = NSHostingView(rootView: UpdatePopupActions(configuration: configuration).fixedSize())
                XCTAssertLessThanOrEqual(row.fittingSize.width, availableWidth, configuration.latestVersion)
            }
        }
    }

    func testOnlyExplicitSkipSuppressesFutureAutomaticPrompts() async throws {
        for action in ["not now", "close", "skip"] {
            let window = WindowStub()
            let (coordinator, runtime) = makeCoordinator(window: window, canary: false)
            runtime.updaterSkippedReleaseTag = "0.7.5"
            await coordinator.startAutomaticChecks()?.value
            let configuration = try XCTUnwrap(window.configuration)

            switch action {
            case "not now": configuration.notNow()
            case "close": window.close()
            default: configuration.skipThisVersion()
            }

            XCTAssertNotNil(runtime.updaterLastCheckedAt, action)
            XCTAssertEqual(runtime.updaterSkippedReleaseTag, action == "skip" ? "0.8" : "0.7.5", action)
        }
    }

    func testMissingPublishedCanaryShowsUpToDateWithoutPopup() async {
        let window = WindowStub()
        let checked = expectation(description: "No Canary update available")
        window.onEvent = { checked.fulfill() }
        let (coordinator, _) = makeCoordinator(window: window, canary: true, noRelease: true)

        coordinator.checkForUpdatesManually()
        await fulfillment(of: [checked], timeout: failureBound)

        XCTAssertEqual(window.alertTitle, "You're Up to Date")
        XCTAssertNil(window.configuration)
    }

    func testInstalledVersionChangeInvalidatesCachedCanaryUpdate() async {
        let window = WindowStub()
        let shown = expectation(description: "Canary update shown")
        window.onEvent = { shown.fulfill() }
        var installedVersion = installedCanaryTag
        let (coordinator, _) = makeCoordinator(
            window: window, canary: true, currentVersion: { installedVersion }
        )
        coordinator.checkForUpdatesManually()
        await fulfillment(of: [shown], timeout: failureBound)

        installedVersion = nextCanaryTag
        window.configuration = nil
        let checked = expectation(description: "Installed Canary is up to date")
        window.onEvent = { checked.fulfill() }
        coordinator.checkForUpdatesManually()
        await fulfillment(of: [checked], timeout: failureBound)

        XCTAssertEqual(window.alertTitle, "You're Up to Date")
        XCTAssertNil(window.configuration)
    }

    private func makeCoordinator(
        window: WindowStub, canary: Bool, noRelease: Bool = false,
        currentVersion: (() -> String?)? = nil, copiedCommand: @escaping (String) -> Void = { _ in },
        archive: ReleaseArchive? = nil, installer: InstallerStub = InstallerStub()
    ) -> (UpdateCoordinator, RuntimeStateStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let runtime = RuntimeStateStore(directory: directory, deferSaves: false)
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: runtime, autosaveEnabled: false
        )
        settings.updateChecksEnabled = true
        var release = makeRelease(canary ? nextCanaryTag : "v0.8.0", published: 200)
        release.archive = archive
        let service = ReleaseStub(noRelease ? nil : release, expectedCanary: canary)
        return (UpdateCoordinator(
            settings: settings, runtimeState: runtime, releaseService: service,
            currentVersionProvider: currentVersion ?? { canary ? installedCanaryTag : "0.7.6" },
            windowController: window,
            infoAlertPresenter: { title, _ in window.alertTitle = title
                window.onEvent?()
            },
            openURL: { _ in }, copyCommandToPasteboard: copiedCommand, installer: installer
        ), runtime)
    }
}
