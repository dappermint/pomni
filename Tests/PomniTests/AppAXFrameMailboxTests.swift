// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Darwin
import Dispatch
@testable import Pomni
import Synchronization
import XCTest

@MainActor
final class AppAXFrameMailboxTests: XCTestCase {
    func testLatestPendingRequestReplacesOlderRequestWithExactlyOneCancellation() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        var completions: [[AXFrameApplyResult]] = []

        let first = request(id: 1, windowId: 41, generations: generations)
        let firstOutcome = mailbox.enqueue([first]) { completions.append($0) }
        let firstDrain = try XCTUnwrap(firstOutcome.drain)

        let second = request(id: 2, windowId: 41, generations: generations)
        XCTAssertNil(mailbox.enqueue([second]) { completions.append($0) }.drain)
        let third = request(id: 3, windowId: 41, generations: generations)
        let replacement = mailbox.enqueue([third]) { completions.append($0) }
        replacement.deliveries.forEach { $0.deliver() }

        XCTAssertNil(replacement.drain)
        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions[0].map(\.requestId), [2])
        XCTAssertEqual(completions[0][0].writeResult.failureReason, .cancelled)
        XCTAssertEqual(mailbox.pendingCount, 1)
        XCTAssertEqual(mailbox.inFlightCount, 1)

        let firstFinish = mailbox.finish(
            drainId: firstDrain.id,
            results: [skippedFrameApplyResult(for: first, reason: .suppressed)]
        )
        firstFinish.deliveries.forEach { $0.deliver() }
        let nextDrain = try XCTUnwrap(firstFinish.drain)
        let finalFinish = mailbox.finish(
            drainId: nextDrain.id,
            results: [skippedFrameApplyResult(for: third, reason: .suppressed)]
        )
        finalFinish.deliveries.forEach { $0.deliver() }

        XCTAssertEqual(completions.map { $0.first?.requestId }, [2, 1, 3])
    }

    func testCancelAllCompletesInFlightAndPendingSubmissionsOnlyOnce() throws {
        let mailbox = AppAXFrameMailbox()
        let generations = LockedWindowGenerationMap()
        var completions: [[AXFrameApplyResult]] = []
        let first = request(id: 1, windowId: 51, generations: generations)
        let firstDrain = try XCTUnwrap(mailbox.enqueue([first]) { completions.append($0) }.drain)
        let second = request(id: 2, windowId: 52, generations: generations)
        _ = mailbox.enqueue([second]) { completions.append($0) }

        mailbox.cancelAll().forEach { $0.deliver() }
        let lateFinish = mailbox.finish(
            drainId: firstDrain.id,
            results: [skippedFrameApplyResult(for: first, reason: .suppressed)]
        )

        XCTAssertNil(lateFinish.drain)
        XCTAssertTrue(lateFinish.deliveries.isEmpty)
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(Set(completions.compactMap { $0.first?.requestId }), [1, 2])
        XCTAssertTrue(completions.allSatisfy { $0.first?.writeResult.failureReason == .cancelled })
    }

    func testEnhancedUICacheExpiryRenewalAndPersistentPromotion() {
        let lifetime = LockedEnhancedUIStateMap.disabledStateLifetime
        let instant = Duration.nanoseconds(1)
        let initialNow = ContinuousClock.now
        let now = Mutex(initialNow)
        let cache = LockedEnhancedUIStateMap(clock: { now.withLock { $0 } })
        let pid = pid_t(410_203)
        cache.store(false, for: pid)
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: lifetime - instant) }
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: lifetime) }
        XCTAssertNil(cache.state(for: pid))
        XCTAssertNil(cache.state(for: pid))
        cache.store(false, for: pid)
        now.withLock { $0 = initialNow.advanced(by: lifetime * 2 - instant) }
        XCTAssertEqual(cache.state(for: pid), false)
        now.withLock { $0 = initialNow.advanced(by: lifetime * 2) }
        XCTAssertNil(cache.state(for: pid))
        cache.store(true, for: pid)
        now.withLock { $0 = initialNow.advanced(by: lifetime * 10_000) }
        XCTAssertEqual(cache.state(for: pid), true)
        cache.store(false, for: pid)
        XCTAssertEqual(cache.state(for: pid), true)
    }

    private func executeFrameWriteRequest(
        _ request: AppAXFrameWriteRequest,
        generations: LockedWindowGenerationMap
    ) -> [AXFrameApplyResult] {
        AppAXFrameBatchWriter(
            pid: request.pid,
            generations: generations,
            suppression: nil,
            hardSuppression: nil
        ).execute(
            [AppAXFrameMailbox.Item(submissionId: 0, index: 0, request: request, enqueuedAt: nil)].span,
            axApp: AppAXEnhancedUISession(AXUIElementCreateApplication(request.pid)),
            isCancelled: { false }
        )
    }

    func request(
        id: UInt64,
        windowId: Int,
        generations: LockedWindowGenerationMap,
        pid sharedPid: pid_t? = nil
    ) -> AppAXFrameWriteRequest {
        let pid = sharedPid ?? pid_t(700_000 + windowId)
        return AppAXFrameWriteRequest(
            requestId: id,
            pid: pid,
            windowId: windowId,
            expectedWindow: AXWindowRef(
                element: AXUIElementCreateApplication(pid),
                windowId: windowId
            ),
            frame: CGRect(x: 10, y: 20, width: 300, height: 200),
            currentFrameHint: nil,
            generation: generations.nextGeneration(for: windowId),
            verify: true
        )
    }

    private func closingRequest(windowId: Int) -> AppAXClosingFrameWriteRequest {
        let pid = pid_t(800_000 + windowId)
        return AppAXClosingFrameWriteRequest(
            target: AXClosingFrameTarget(
                animationId: UUID(),
                pid: pid,
                expectedWindow: AXWindowRef(
                    element: AXUIElementCreateApplication(pid),
                    windowId: windowId
                ),
                frame: CGRect(x: 20, y: 30, width: 200, height: 100),
                currentFrameHint: nil
            ),
            generation: 1
        )
    }
}
