// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import Pomni
import XCTest

@MainActor
final class LaunchConflictCheckerTests: XCTestCase {
    func testReturnsNilWhenOnlyCurrentInstanceIsRunning() {
        let checker = LaunchConflictChecker(environment: .init(
            bundleIdentifier: { "io.github.dappermint.Pomni" },
            currentPID: { 100 },
            runningInstances: { _ in
                [.init(pid: 100, isTerminated: false)]
            }
        ))
        XCTAssertNil(checker.otherRunningInstancePID())
    }

    func testIgnoresTerminatedInstancesAndMissingBundleIdentifier() {
        let terminated = LaunchConflictChecker(environment: .init(
            bundleIdentifier: { "io.github.dappermint.Pomni" },
            currentPID: { 100 },
            runningInstances: { _ in
                [.init(pid: 200, isTerminated: true)]
            }
        ))
        XCTAssertNil(terminated.otherRunningInstancePID())

        let noBundle = LaunchConflictChecker(environment: .init(
            bundleIdentifier: { nil },
            currentPID: { 100 },
            runningInstances: { _ in
                [.init(pid: 200, isTerminated: false)]
            }
        ))
        XCTAssertNil(noBundle.otherRunningInstancePID())
    }

    func testDetectsAnotherRunningInstanceWithSameBundleIdentifier() {
        var queriedBundleID: String?
        let checker = LaunchConflictChecker(environment: .init(
            bundleIdentifier: { "io.github.dappermint.Pomni" },
            currentPID: { 100 },
            runningInstances: { bundleID in
                queriedBundleID = bundleID
                return [
                    .init(pid: 100, isTerminated: false),
                    .init(pid: 200, isTerminated: true),
                    .init(pid: 300, isTerminated: false)
                ]
            }
        ))
        XCTAssertEqual(checker.otherRunningInstancePID(), 300)
        XCTAssertEqual(queriedBundleID, "io.github.dappermint.Pomni")
    }
}
