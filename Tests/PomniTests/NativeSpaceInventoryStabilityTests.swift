// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import Pomni
import XCTest

final class NativeSpaceInventoryStabilityTests: XCTestCase {
    @MainActor

    func testTwoConsecutiveMatchingUsableSamplesReleaseCurrentAndActiveSpaces() throws {
        let topology = makeTopology(
            displays: [
                .init(displayIdentifier: "primary", spaceIds: [1, 2], currentSpaceId: 1),
                .init(displayIdentifier: "secondary", spaceIds: [3, 4], currentSpaceId: 3)
            ],
            activeSpaceId: 1
        )
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: topology))
        var gate = NativeSpaceInventoryStabilityGate()

        XCTAssertEqual(
            gate.observe(sample),
            .init(topologyToApply: sample)
        )
        XCTAssertEqual(
            gate.observe(sample),
            .init(authoritativeTopologyToApply: sample)
        )
    }

    func testIncompleteSampleBreaksConsecutiveAgreement() throws {
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology()))
        var gate = NativeSpaceInventoryStabilityGate()

        XCTAssertEqual(gate.observe(sample), .init(topologyToApply: sample))
        XCTAssertEqual(gate.observe(nil), .init())
        XCTAssertEqual(gate.observe(sample), .init(topologyToApply: sample))
        XCTAssertEqual(gate.observe(sample), .init(authoritativeTopologyToApply: sample))
    }

    func testTopologyChangeRestartsAgreement() throws {
        let first = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 1)))
        let second = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 2)))
        var gate = NativeSpaceInventoryStabilityGate()

        XCTAssertEqual(gate.observe(first), .init(topologyToApply: first))
        XCTAssertEqual(gate.observe(second), .init(topologyToApply: second))
        XCTAssertEqual(gate.observe(second), .init(authoritativeTopologyToApply: second))
    }

    func testTenthUnavailableObservationRequestsOneFallbackAndLateStabilityStillCompletes() throws {
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology()))
        var gate = NativeSpaceInventoryStabilityGate()

        for _ in 1 ..< NativeSpaceInventoryStabilityGate.globalFallbackObservationCount {
            XCTAssertFalse(gate.observe(nil).requestsGlobalFallback)
            XCTAssertFalse(gate.usesRetryInterval)
        }

        XCTAssertTrue(gate.observe(nil).requestsGlobalFallback)
        XCTAssertTrue(gate.usesRetryInterval)
        XCTAssertFalse(gate.observe(nil).requestsGlobalFallback)
        XCTAssertEqual(gate.observe(sample), .init(topologyToApply: sample))
        XCTAssertEqual(
            gate.observe(sample),
            .init(authoritativeTopologyToApply: sample)
        )
    }

    func testOscillatingSamplesRequestOnlyOneFallback() throws {
        let first = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 1)))
        let second = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 2)))
        var gate = NativeSpaceInventoryStabilityGate()
        var fallbackCount = 0

        for index in 0 ..< (NativeSpaceInventoryStabilityGate.globalFallbackObservationCount + 5) {
            let observation = gate.observe(index.isMultiple(of: 2) ? first : second)
            fallbackCount += observation.requestsGlobalFallback ? 1 : 0
        }

        XCTAssertEqual(fallbackCount, 1)
    }

    @MainActor
    func testGlobalFallbackMergesWithHeldTargetBeforeRelease() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let refreshController = controller.layoutRefreshController
        defer { refreshController.resetState() }

        refreshController.beginInventoryStabilityBarrier()
        refreshController.requestFullRescan(
            reason: .activeSpaceChanged,
            scope: .targeted(appPIDs: [], nativeSpaceIds: [91])
        )
        refreshController.requestFullRescan(
            reason: .staleFullRescan,
            scope: .all
        )
        refreshController.releaseInventoryStabilityHold()

        let active = try XCTUnwrap(refreshController.layoutState.activeRefresh)
        XCTAssertEqual(active.kind, .fullRescan)
        XCTAssertEqual(active.rescanScope, .all)
        XCTAssertNil(refreshController.layoutState.pendingRefresh)
        XCTAssertNil(refreshController.layoutState.inventoryStabilityHeldFullRescan)
        XCTAssertTrue(refreshController.layoutState.inventoryStabilityBarrierActive)
    }

    func testEquivalentDisplayAndSpaceOrderingCountsAsAgreement() throws {
        let first = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(
            displays: [
                .init(displayIdentifier: "secondary", spaceIds: [4, 3], currentSpaceId: 3),
                .init(displayIdentifier: "primary", spaceIds: [2, 1], currentSpaceId: 1)
            ],
            activeSpaceId: 3
        )))
        let second = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(
            displays: [
                .init(displayIdentifier: "primary", spaceIds: [1, 2], currentSpaceId: 1),
                .init(displayIdentifier: "secondary", spaceIds: [3, 4], currentSpaceId: 3)
            ],
            activeSpaceId: 3
        )))
        var gate = NativeSpaceInventoryStabilityGate()

        XCTAssertEqual(gate.observe(first), .init(topologyToApply: first))
        XCTAssertEqual(gate.observe(second), .init(authoritativeTopologyToApply: second))
    }

    @MainActor
    func testStableTransitionQueriesMembershipAndReconcilesOnlyWhenAuthoritative() throws {
        let controller = WindowAdmissionTestSupport.controller()
        let workspaceId = try XCTUnwrap(
            controller.workspaceManager.workspaceId(for: "1", createIfMissing: true)
        )
        let token = WindowToken(pid: 468_300, windowId: 468_301)
        _ = WindowAdmissionTestSupport.track(token, in: workspaceId, controller: controller)
        var previousTopology = makeTopology()
        previousTopology.windowSpace[token.windowId] = 2
        controller.workspaceManager.commitSpaceTopology(previousTopology)
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(
            currentSpaceId: 2,
            fullscreenSpaceIds: [2]
        )))
        var gate = NativeSpaceInventoryStabilityGate()
        var membershipQueryCount = 0

        let provisional = try XCTUnwrap(gate.observe(sample).topologyToApply)
        controller.spaceTracker.refresh(
            using: provisional,
            windowMembershipUpdate: .carryForwardKnown,
            reconcilesNativeFullscreen: false,
            spaceIdsForWindow: { _ in
                membershipQueryCount += 1
                return [1]
            }
        )
        XCTAssertEqual(membershipQueryCount, 0)
        XCTAssertEqual(controller.workspaceManager.spaceTopology.activeSpaceId, 2)
        XCTAssertEqual(controller.workspaceManager.spaceTopology.displays.first?.currentSpaceId, 2)
        XCTAssertEqual(
            controller.workspaceManager.spaceTopology.windowSpace[token.windowId],
            2
        )
        XCTAssertEqual(controller.workspaceManager.layoutReason(for: token), .standard)

        let authoritative = try XCTUnwrap(gate.observe(sample).authoritativeTopologyToApply)
        controller.spaceTracker.refresh(
            using: authoritative,
            windowMembershipUpdate: .query(preservesKnownOnMissing: true),
            spaceIdsForWindow: { _ in
                membershipQueryCount += 1
                return [2]
            }
        )
        XCTAssertEqual(membershipQueryCount, 1)
        XCTAssertEqual(
            controller.workspaceManager.spaceTopology.windowSpace[token.windowId],
            2
        )
        XCTAssertEqual(controller.workspaceManager.layoutReason(for: token), .nativeFullscreen)
    }

    func testIncompleteTopologiesDoNotProduceUsableSamples() {
        XCTAssertNil(NativeSpaceTopologySample(topology: SpaceTopology()))
        XCTAssertNil(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 0)))
        XCTAssertNil(NativeSpaceTopologySample(topology: makeTopology(currentSpaceId: 9)))
        XCTAssertNil(NativeSpaceTopologySample(topology: makeTopology(activeSpaceId: 9)))
    }

    func testSampleRejectsPartialOrMismatchedDisplayInventory() throws {
        let firstUUID = "11111111-1111-1111-1111-111111111111"
        let secondUUID = "22222222-2222-2222-2222-222222222222"
        let sample = try XCTUnwrap(NativeSpaceTopologySample(topology: makeTopology(
            displays: [
                .init(displayIdentifier: firstUUID, spaceIds: [1, 2], currentSpaceId: 1)
            ]
        )))

        XCTAssertFalse(sample.matchesExpectedDisplays(count: 2, displayUUIDs: nil))
        XCTAssertFalse(sample.matchesExpectedDisplays(
            count: 1,
            displayUUIDs: [secondUUID]
        ))
        XCTAssertTrue(sample.matchesExpectedDisplays(
            count: 1,
            displayUUIDs: [firstUUID]
        ))
    }

    func testInventoryRequestCoalescingMatrix() {
        let cases: [(
            label: String,
            initial: RefreshReason,
            merged: [RefreshReason],
            currentSpace: UInt64,
            recordsEvent: Bool,
            rescan: RefreshReason?,
            reconcilesMonitors: Bool
        )] = [
            ("active no-op", .activeSpaceChanged, [], 1, false, nil, false),
            ("active delta", .activeSpaceChanged, [], 2, true, .activeSpaceChanged, false),
            ("unlock no-op", .unlock, [.activeSpaceChanged], 1, false, .unlock, false),
            (
                "monitor precedence", .activeSpaceChanged,
                [.unlock, .monitorConfigurationChanged, .activeSpaceChanged], 1, false, .monitorConfigurationChanged,
                true
            ),
            ("unlock with active delta", .unlock, [.activeSpaceChanged], 2, true, .unlock, false)
        ]
        for row in cases {
            var request = NativeSpaceInventoryRequest(reason: row.initial, baseline: makeTopology(currentSpaceId: 1))
            for reason in row.merged {
                request.merge(reason: reason)
            }
            let resolution = request.resolution(for: makeTopology(currentSpaceId: row.currentSpace))
            XCTAssertEqual(resolution.recordsActiveSpaceChange, row.recordsEvent, row.label)
            XCTAssertEqual(resolution.rescanReason, row.rescan, row.label)
            XCTAssertEqual(request.reconcilesWorkspaceMonitorState, row.reconcilesMonitors, row.label)
        }
    }

    func testScopeIncludesPIDsKnownOnSelectedSpacesBeforeOrAfterRefresh() {
        var previous = makeTopology()
        previous.windowSpace = [10: 2, 20: 1]
        var current = makeTopology()
        current.windowSpace = [30: 2, 40: 1]

        XCTAssertEqual(
            NativeSpaceInventoryScopeResolver.scope(
                spaceIds: [2],
                topologies: [previous, current],
                managedWindows: [
                    .init(pid: 100, windowId: 10),
                    .init(pid: 200, windowId: 20),
                    .init(pid: 300, windowId: 30),
                    .init(pid: 400, windowId: 40)
                ]
            ),
            .targeted(
                appPIDs: [],
                nativeSpaceIds: [2],
                nativeSpaceWindowIdsByPID: [100: [10], 300: [30]]
            )
        )
    }

    func testScopeIncludesManagedWindowsFromSpaceMissingInCurrentTopology() {
        var previous = makeTopology(
            displays: [
                .init(displayIdentifier: "primary", spaceIds: [1, 2, 99], currentSpaceId: 99)
            ],
            currentSpaceId: 99,
            activeSpaceId: 99,
            fullscreenSpaceIds: [99]
        )
        previous.windowSpace = [10: 99, 20: 2]
        var current = makeTopology(
            displays: [
                .init(displayIdentifier: "primary", spaceIds: [1, 2], currentSpaceId: 1)
            ]
        )
        current.windowSpace = [30: 1]

        XCTAssertEqual(
            NativeSpaceInventoryScopeResolver.scope(
                spaceIds: [1],
                topologies: [previous, current],
                managedWindows: [
                    .init(pid: 100, windowId: 10),
                    .init(pid: 200, windowId: 20),
                    .init(pid: 300, windowId: 30)
                ]
            ),
            .targeted(
                appPIDs: [],
                nativeSpaceIds: [1],
                nativeSpaceWindowIdsByPID: [100: [10], 300: [30]]
            )
        )
    }

    func testScopeFallsBackToAllForMissingOrInvalidSpaceEvidence() {
        XCTAssertEqual(
            NativeSpaceInventoryScopeResolver.scope(
                spaceIds: [],
                topologies: [makeTopology()],
                managedWindows: []
            ),
            .all
        )
        XCTAssertEqual(
            NativeSpaceInventoryScopeResolver.scope(
                spaceIds: [0],
                topologies: [makeTopology()],
                managedWindows: []
            ),
            .all
        )
    }

    private func makeTopology(
        displays: [SpaceTopology.DisplaySpaces]? = nil,
        currentSpaceId: UInt64 = 1,
        activeSpaceId: UInt64? = nil,
        fullscreenSpaceIds: Set<UInt64> = []
    ) -> SpaceTopology {
        SpaceTopology(
            displays: displays ?? [
                .init(displayIdentifier: "primary", spaceIds: [1, 2], currentSpaceId: currentSpaceId)
            ],
            activeSpaceId: activeSpaceId ?? currentSpaceId,
            fullscreenSpaceIds: fullscreenSpaceIds,
            windowSpace: [:]
        )
    }
}

@MainActor
private final class NativeSpaceInventoryTestProbe {
    private enum ProbeError: Error {
        case missingSleep
    }

    var sample: NativeSpaceTopologySample?
    private let sleepEntries: [XCTestExpectation]
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private(set) var sleepCount = 0

    init(sleepEntries: [XCTestExpectation]) {
        self.sleepEntries = sleepEntries
    }

    var isEmpty: Bool {
        sleepers.isEmpty
    }

    func sleep() async {
        await withCheckedContinuation { continuation in
            sleepers.append(continuation)
            if sleepCount < sleepEntries.count {
                sleepEntries[sleepCount].fulfill()
            } else {
                XCTFail("Unexpected topology sleep")
            }
            sleepCount += 1
        }
    }

    func resumeNext() throws {
        guard !sleepers.isEmpty else { throw ProbeError.missingSleep }
        sleepers.removeFirst().resume()
    }

    func resumeAll() {
        let pending = sleepers
        sleepers.removeAll()
        for sleeper in pending {
            sleeper.resume()
        }
    }
}
