// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

@MainActor final class LayoutRefreshController: NSObject {
    typealias PostLayoutAction = @MainActor () -> Void

    weak var controller: WMController?
    static let hiddenWindowEdgeRevealEpsilon: CGFloat = 1.0
    private static let delayedRevealVerificationDelay: Duration = .milliseconds(50)

    enum HideReason {
        case workspaceInactive
        case layoutTransient
    }

    enum HiddenRevealTerminalOutcome {
        case success
        case delayedVerification
        case failure
    }

    struct ScratchpadRevealOutcome {
        let revealedHandles: [WindowHandle]
    }

    struct PendingRevealTransaction {
        let id: UInt64
        var token: WindowToken
        var pid: pid_t
        var windowId: Int
        var workspaceId: WorkspaceDescriptor.ID
        var plannedSeq: UInt64
        let targetFrame: CGRect
        let targetMonitorId: Monitor.ID
        let hiddenState: HiddenState
        var postSuccessActions: [RefreshPostLayoutAction]
        var delayedVerificationScheduled: Bool = false
        var revealGroupId: UInt64?
    }

    var layoutState = LayoutRefreshState()
    var carriedWindowDrawStamp: CarriedWindowDrawStamp?
    var performanceCounters: PerformanceCounters?
    var displayLinkActivationForTests: ((CGDirectDisplayID) -> Bool)?
    var screenParametersHandledForTests: (() -> Void)?
    var displayLinkCreationAllowedForTests: ((CGDirectDisplayID) -> Bool)?
    var activeDisplayLinkCountForTests: (() -> Int)?
    var fullRescanEnumerationSnapshotForTests: AXManager.FullRescanEnumerationSnapshot?
    private var activeFrameContext: LayoutRefreshFrameContext?
    private var nextPendingRevealTransactionId: UInt64 = 1
    private var pendingRevealTransactionsByWindowId: [Int: PendingRevealTransaction] = [:]
    private var pendingRevealVerificationTasksByWindowId: [Int: Task<Void, Never>] = [:]
    var closingAnimationIdsByObjectId: [ObjectIdentifier: UUID] = [:]
    var lastSubmittedClosingFramesByAnimationId: [UUID: CGRect] = [:]
    var nativeFullscreenRestoredFrameApplyTokens: Set<WindowToken> = []

    var fastFrameProvider: (WindowToken, AXWindowRef) -> CGRect? = { _, axRef in
        AXWindowService.framePreferFast(axRef)
    }

    var nativeSpaceWindowInventoryProvider: (Set<UInt64>) -> NativeSpaceWindowInventoryResult = {
        SkyLight.shared.nativeSpaceWindowInventory(spaceIds: $0)
    }

    var windowBoundsProvider: ([UInt32]) -> [UInt32: CGRect] = { SkyLight.shared.getWindowBounds($0) }
    var parkFrameRegistrationsAvailableForTesting: Bool?

    func primeFrames(for targets: [HideTarget], skipping isKnown: (HideTarget) -> Bool) {
        activeFrameContext?.prime(targets, skipping: isKnown, using: windowBoundsProvider)
    }

    @inline(never)
    func withTerminalHideBounds(
        for targets: borrowing [HideTarget],
        eligible: Bool,
        _ apply: ([UInt32: CGRect]?) -> Void
    ) {
        guard eligible, targets.count > 1, activeFrameContext == nil, SkyLight.shared.isTransactionScopeActive else {
            return apply(nil)
        }
        let ids = targets.compactMap { target in
            target.entry.axRef == nil ? nil : UInt32(exactly: target.entry.windowId)
        }
        guard ids.count > 1 else { return apply(nil) }
        apply(windowBoundsProvider(ids))
    }

    func fastFrame(for token: WindowToken, axRef: AXWindowRef?) -> CGRect? {
        guard let axRef else { return controller?.hostedWindowManager.frame(for: token) }
        return activeFrameContext?.fastFrame(for: token, axRef: axRef)
            ?? fastFrameProvider(token, axRef)
    }

    private(set) lazy var niriHandler = NiriLayoutHandler(controller: controller)
    lazy var workspaceSwipe = WorkspaceSwipePresentation(refreshController: self)
    private(set) lazy var diffExecutor = LayoutDiffExecutor(refreshController: self)

    var isDiscoveryInProgress: Bool {
        layoutState.activeFullEnumerationCount > 0
    }

    init(controller: WMController) {
        self.controller = controller
        super.init()
    }

    func executeEffectPlan(_ plan: EffectPlan, generation: UInt64) -> Bool {
        guard let controller else { return false }
        guard isCurrentRefreshGeneration(generation) else { return false }

        activeFrameContext = LayoutRefreshFrameContext()
        defer { activeFrameContext = nil }

        applyEffectPlan(plan, controller: controller)

        return true
    }

    func resetState() {
        workspaceSwipe.cancelAll(reason: "reset")
        layoutState.activeRefreshTask?.cancel()
        layoutState.activeRefreshTask = nil
        layoutState.pendingDebounceTask?.cancel()
        layoutState.pendingDebounceTask = nil
        layoutState.missingConfirmationTask?.cancel()
        layoutState.missingConfirmationTask = nil
        layoutState.pendingMissingConfirmationScope = nil
        layoutState.consecutiveMissCountByHandle.removeAll(keepingCapacity: true)
        layoutState.inventoryStabilityBarrierActive = false
        layoutState.inventoryStabilityHoldFullRescans = false
        layoutState.inventoryStabilityHeldFullRescan = nil
        layoutState.trailingAuditTask?.cancel()
        layoutState.trailingAuditTask = nil
        layoutState.activeRefresh = nil
        layoutState.pendingRefresh = nil
        layoutState.isRefreshSuspendedForLockScreen = false
        layoutState.isAwaitingPostUnlockTopologySample = false
        layoutState.didExecuteEffectPlan = false
        layoutState.refreshGeneration &+= 1
        for (_, task) in pendingRevealVerificationTasksByWindowId {
            task.cancel()
        }
        pendingRevealVerificationTasksByWindowId.removeAll()
        pendingRevealTransactionsByWindowId.removeAll()
        nextPendingRevealTransactionId = 1
        nativeFullscreenRestoredFrameApplyTokens.removeAll()

        resetDisplayLinkAndAnimationState()

        controller?.axManager.clearInactiveWorkspaceWindows()
        layoutState.backingScaleByDisplay = nil

        if let observer = layoutState.screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            layoutState.screenChangeObserver = nil
        }
    }
}

extension LayoutRefreshController {
    func recordCompletedLayoutCycle() {}

    func pendingRevealTransaction(for windowId: Int) -> PendingRevealTransaction? {
        pendingRevealTransactionsByWindowId[windowId]
    }

    func takePendingRevealTransaction(for windowId: Int, matching transactionId: UInt64?) -> PendingRevealTransaction? {
        guard let pending = pendingRevealTransactionsByWindowId.removeValue(forKey: windowId) else { return nil }
        if let transactionId, pending.id != transactionId {
            pendingRevealTransactionsByWindowId[windowId] = pending
            return nil
        }
        return pending
    }

    func cancelPendingRevealVerification(for windowId: Int) {
        pendingRevealVerificationTasksByWindowId.removeValue(forKey: windowId)?.cancel()
    }
}

extension LayoutRefreshController {
    var isRefreshQueued: Bool {
        layoutState.activeRefresh != nil || layoutState.pendingRefresh != nil || layoutState.pendingDebounceTask != nil
    }

    func hasPendingRevealTransaction(for windowId: Int) -> Bool {
        pendingRevealTransactionsByWindowId[windowId] != nil
    }

    func pendingRevealTransactionId(forWindowId windowId: Int) -> UInt64? {
        pendingRevealTransactionsByWindowId[windowId]?.id
    }

    func shouldUsePendingRevealTransaction(
        for entry: WindowState,
        hiddenState: HiddenState
    ) -> Bool {
        false
    }

    func beginPendingRevealTransaction(
        for entry: WindowState,
        hiddenState: HiddenState,
        targetFrame: CGRect,
        monitor: Monitor,
        onSuccess: PostLayoutAction? = nil,
        revealGroupId: UInt64? = nil
    ) -> UInt64? {
        guard let controller else { return nil }
        let entry = controller.workspaceManager.entry(for: entry.token) ?? entry
        if var pendingTransaction = pendingRevealTransactionsByWindowId[entry.windowId] {
            if let revealGroupId {
                pendingTransaction.revealGroupId = revealGroupId
                pendingRevealTransactionsByWindowId[entry.windowId] = pendingTransaction
                return nil
            }
            if let onSuccess = makePostLayoutAction(
                onSuccess,
                workspaceIds: [entry.workspaceId]
            ) {
                pendingTransaction.postSuccessActions.append(onSuccess)
                pendingRevealTransactionsByWindowId[entry.windowId] = pendingTransaction
            }
            return nil
        }

        let transactionId = nextPendingRevealTransactionId
        pendingRevealTransactionsByWindowId[entry.windowId] = PendingRevealTransaction(
            id: transactionId,
            token: entry.token,
            pid: entry.pid,
            windowId: entry.windowId,
            workspaceId: entry.workspaceId,
            plannedSeq: controller.workspaceManager.worldSeq,
            targetFrame: targetFrame,
            targetMonitorId: monitor.id,
            hiddenState: hiddenState,
            postSuccessActions: makePostLayoutAction(
                onSuccess,
                workspaceIds: [entry.workspaceId]
            ).map { [$0] } ?? [],
            revealGroupId: revealGroupId
        )
        nextPendingRevealTransactionId &+= 1
        return transactionId
    }

    func rekeyPendingRevealTransaction(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        entry: WindowState
    ) {
        let oldWindowId = oldToken.windowId
        let newWindowId = newToken.windowId
        guard oldWindowId != newWindowId || oldToken != newToken else { return }
        guard var transaction = pendingRevealTransactionsByWindowId.removeValue(forKey: oldWindowId) else {
            return
        }

        transaction.token = newToken
        transaction.pid = entry.pid
        transaction.windowId = entry.windowId
        transaction.workspaceId = entry.workspaceId
        if let controller {
            transaction.plannedSeq = controller.workspaceManager.worldSeq
        }
        pendingRevealTransactionsByWindowId[newWindowId] = transaction

        if let verificationTask = pendingRevealVerificationTasksByWindowId.removeValue(forKey: oldWindowId) {
            verificationTask.cancel()
            if transaction.delayedVerificationScheduled {
                scheduleDelayedRevealVerification(forWindowId: newWindowId)
            }
        }
    }

    func refreshPendingRevealTransactionPlannedSeq(
        forWindowId windowId: Int,
        transactionId: UInt64
    ) {
        guard let controller,
              var transaction = pendingRevealTransactionsByWindowId[windowId],
              transaction.id == transactionId
        else {
            return
        }
        transaction.plannedSeq = controller.workspaceManager.worldSeq
        pendingRevealTransactionsByWindowId[windowId] = transaction
    }

    func completePendingRevealTransaction(
        with result: AXFrameApplyResult,
        transactionId: UInt64
    ) {
        guard let transaction = pendingRevealTransactionsByWindowId[result.windowId],
              transaction.id == transactionId
        else {
            return
        }

        let outcome = hiddenRevealTerminalOutcome(for: result, transaction: transaction)

        switch outcome {
        case .success:
            finalizePendingRevealTransactionSuccess(
                forWindowId: result.windowId,
                confirmedFrame: result.confirmedFrame,
                transactionId: transaction.id
            )
        case .delayedVerification:
            guard var pendingTransaction = pendingRevealTransactionsByWindowId[result.windowId],
                  !pendingTransaction.delayedVerificationScheduled
            else {
                return
            }
            pendingTransaction.delayedVerificationScheduled = true
            pendingRevealTransactionsByWindowId[result.windowId] = pendingTransaction
            scheduleDelayedRevealVerification(forWindowId: result.windowId)
        case .failure:
            finalizePendingRevealTransactionFailure(
                forWindowId: result.windowId,
                transactionId: transaction.id
            )
        }
    }

    func pendingRevealTransactionIsCurrent(
        _ transaction: PendingRevealTransaction,
        using workspaceManager: WorkspaceManager
    ) -> Bool {
        workspaceManager.isSeqCurrent(
            transaction.plannedSeq,
            for: transaction.workspaceId,
            domains: .layoutCommit
        )
    }

    private func scheduleDelayedRevealVerification(forWindowId windowId: Int) {
        pendingRevealVerificationTasksByWindowId[windowId]?.cancel()
        guard let transactionId = pendingRevealTransactionsByWindowId[windowId]?.id else { return }
        pendingRevealVerificationTasksByWindowId[windowId] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.delayedRevealVerificationDelay)
            } catch {
                return
            }
            guard let self else { return }
            let verifiedFrame = self.delayedVerifiedRevealFrame(
                forWindowId: windowId,
                transactionId: transactionId
            )
            if let verifiedFrame {
                self.finalizePendingRevealTransactionSuccess(
                    forWindowId: windowId,
                    confirmedFrame: verifiedFrame,
                    transactionId: transactionId
                )
            } else {
                self.finalizePendingRevealTransactionFailure(
                    forWindowId: windowId,
                    transactionId: transactionId
                )
            }
        }
    }
}

extension LayoutRefreshController {
    func applyLayoutMutations(_ plan: WorkspaceLayoutPlan, controller: WMController) {
        controller.withRuntimeFrameJobCancellationSuppressed {
            if plan.sessionPatch.viewportState != nil || plan.sessionPatch.rememberedFocusToken != nil {
                controller.workspaceManager.applySessionPatch(plan.sessionPatch)
            }
            diffExecutor.execute(plan, controller: controller)
            if !plan.isAnimationTick {
                controller.hostedWindowManager.reconcileAttachedGeometry(in: plan.workspaceId)
            }
            controller.workspaceManager.setNiriRestorePlacements(plan.niriRestorePlacements)
        }
    }
}
