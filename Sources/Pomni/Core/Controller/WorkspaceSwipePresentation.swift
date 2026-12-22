// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

extension WorkspaceSwipePresentation {
    func isCurrent(_ flight: Flight) -> Bool {
        flights[flight.preparation.monitor.id] === flight
    }

    func refuseOrFallBack(from predecessor: Flight, axis: WorkspaceSwipeAxis, cumulative: Double) -> Bool {
        guard let controller,
              let isNext = TrackpadGestureIntent.isNextWorkspace(
                  axis: axis, displacement: cumulative, naturalDirection: controller.settings.gestures.invertDirection
              ),
              let target = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: isNext,
                  from: predecessor.destination.id,
                  on: predecessor.preparation.monitor.id,
                  createIfNeeded: false
              ),
              target.id != predecessor.destination.id
        else {
            trace("chain-refused")
            return true
        }
        return fallBackWithoutAnimation(from: predecessor)
    }

    func fallBackWithoutAnimation(from predecessor: Flight) -> Bool {
        if !predecessor.committing { commit(predecessor) }
        if isCurrent(predecessor), predecessor.committing { cancel(predecessor, reason: "chain-fallback") }
        return false
    }

    func createdDestination(isNext: Bool, from preparation: Preparation) -> Workspace? {
        guard let controller, isNext,
              let created = controller.workspaceNavigationHandler.swipeTargetWorkspace(
                  isNext: true, from: preparation.source.id, on: preparation.monitor.id, createIfNeeded: true
              )
        else { return nil }
        return Workspace(id: created.id)
    }
}

extension WorkspaceSwipePresentation {
    struct Workspace {
        let id: WorkspaceDescriptor.ID
    }

    struct Preparation {
        let monitor: Monitor
        let frame: CGRect
        let source: Workspace
        let previous: Workspace?
        let next: Workspace?
    }

    enum Phase {
        case tracking, settling, committing, waitingForPlacement
    }

    final class Flight {
        let preparation: Preparation
        let destination: Workspace
        let axis: WorkspaceSwipeAxis
        let inputSign: Double
        let visualSign: CGFloat
        let motion: WorkspaceSwipeMotion
        var progress = 0.0
        var phase = Phase.tracking
        var committing: Bool {
            phase == .committing || phase == .waitingForPlacement
        }

        var settlement: AXFrameSettlement?
        var carry: ((TimeInterval) -> CGVector?)?
        var carried = CGVector.zero
        var chained = false
        var serial = 0
        var isKeyboard = false
        var motionFinished = false

        init(
            preparation: Preparation,
            destination: Workspace,
            axis: WorkspaceSwipeAxis,
            cumulative: Double,
            isNext: Bool,
            timestamp: TimeInterval,
            recognitionMovement: SwipeEvent?
        ) {
            self.preparation = preparation
            self.destination = destination
            self.axis = axis
            inputSign = cumulative < 0 ? -1 : 1
            visualSign = isNext ? 1 : -1
            motion = WorkspaceSwipeMotion(
                cumulativeUnits: abs(cumulative), timestamp: timestamp,
                recognitionMovement: recognitionMovement.map {
                    SwipeEvent(delta: $0.delta * (cumulative < 0 ? -1 : 1), timestamp: $0.timestamp)
                }
            )
        }

        var stride: CGFloat {
            (axis == .horizontal ? preparation.frame.width : preparation.frame.height) * 1.1
        }

        func offset(destination: Bool) -> CGVector {
            let own = vector((CGFloat(progress) - (destination ? 1 : 0)) * stride * visualSign)
            return CGVector(dx: own.dx + carried.dx, dy: own.dy + carried.dy)
        }

        func residual(at timestamp: TimeInterval) -> CGVector? {
            let inherited = carry?(timestamp)
            if inherited == nil { carry = nil }
            guard inherited != nil || !motion.isComplete(at: timestamp) else { return nil }
            let own = vector((CGFloat(motion.progress(at: timestamp)) - 1) * stride * visualSign)
            return CGVector(dx: own.dx + (inherited?.dx ?? 0), dy: own.dy + (inherited?.dy ?? 0))
        }

        private func vector(_ translation: CGFloat) -> CGVector {
            axis == .horizontal ? CGVector(dx: -translation, dy: 0) : CGVector(dx: 0, dy: translation)
        }
    }
}

extension WorkspaceSwipePresentation {
    func handleInvalidation(workspaceId: WorkspaceDescriptor.ID?, domains: InvalidationDomain) {
        func invalidatesLayout(of flight: Flight) -> Bool {
            !domains.isDisjoint(with: .layoutCommit)
                && (workspaceId == nil || workspaceId == flight.preparation.source.id
                    || workspaceId == flight.destination.id)
        }
        for flight in Array(flights.values) {
            if flight.committing {
                if !participantsAreCurrent(flight) { cancel(flight, reason: "commit-superseded") }
            } else if flight.chained {
                if !participantsAreCurrent(flight) { cancel(flight, reason: "world-invalidated") }
            } else if invalidatesLayout(of: flight) {
                cancel(flight, reason: "world-invalidated")
            }
        }
    }

    func makePreparation(
        monitorId: Monitor.ID, chainedSource: Workspace? = nil
    ) -> Preparation? {
        guard let refreshController, let controller = refreshController.controller,
              let monitor = controller.workspaceManager.monitor(byId: monitorId),
              let current = chainedSource.flatMap({ controller.workspaceManager.descriptor(for: $0.id) })
              ?? controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        else { return nil }
        let source = chainedSource ?? Workspace(id: current.id)
        let navigation = controller.workspaceNavigationHandler
        let previous = navigation.swipeTargetWorkspace(
            isNext: false, from: current.id, on: monitorId, createIfNeeded: false
        ).map { Workspace(id: $0.id) }
        let next = navigation.swipeTargetWorkspace(
            isNext: true, from: current.id, on: monitorId, createIfNeeded: false
        ).map { Workspace(id: $0.id) }
        return Preparation(
            monitor: monitor,
            frame: controller.workspaceSwipeFrame(for: monitor, scale: refreshController.backingScale(for: monitor)),
            source: source,
            previous: previous,
            next: next
        )
    }

    func currentPreparation() -> Preparation? {
        guard let preparation, let refreshController, let controller = refreshController.controller,
              let monitor = controller.workspaceManager.monitor(byId: preparation.monitor.id),
              monitor.frame == preparation.monitor.frame,
              monitor.visibleFrame == preparation.monitor.visibleFrame,
              controller.workspaceSwipeFrame(for: monitor, scale: refreshController.backingScale(for: monitor))
              == preparation.frame
        else { return nil }
        return Preparation(
            monitor: monitor, frame: preparation.frame, source: preparation.source,
            previous: preparation.previous, next: preparation.next
        )
    }

    func participantsAreCurrent(_ flight: Flight) -> Bool {
        guard let controller,
              let monitor = controller.workspaceManager.monitor(byId: flight.preparation.monitor.id),
              monitor.frame == flight.preparation.monitor.frame,
              monitor.visibleFrame == flight.preparation.monitor.visibleFrame,
              !controller.isOverviewOpen(),
              let activeId = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id,
              activeId == (flight.committing ? flight.destination.id : flight.preparation.source.id)
              || (flight.phase == .committing && activeId == flight.preparation.source.id)
        else { return false }
        let manager = controller.workspaceManager
        let context = manager.monitorResolutionContext()
        return manager.resolvedWorkspaceMonitorId(for: flight.preparation.source.id, context: context) == monitor.id
            && manager.resolvedWorkspaceMonitorId(for: flight.destination.id, context: context) == monitor.id
    }
}

extension WMController {
    func workspaceSwipeFrame(for monitor: borrowing Monitor, scale: CGFloat) -> CGRect {
        let revision = settings.layoutConfigurationRevision
        let cachedFrame = Self.cachedSwipeLayoutFrame(
            &cachedMonitorLayout, monitor: monitor, scale: scale, revision: revision
        )
        let layoutFrame = cachedFrame ?? layoutFrames(for: monitor, scale: scale).fullscreenLayoutFrame
        let visibleFrame = monitor.visibleFrame
        let slideFrame = visibleFrame.intersection(layoutFrame)
        return slideFrame.isEmpty ? visibleFrame : slideFrame
    }

    private static func cachedSwipeLayoutFrame(
        _ layout: inout MonitorLayoutCacheEntry?, monitor: borrowing Monitor, scale: CGFloat, revision: UInt64
    ) -> CGRect? {
        switch layout {
        case let .some(layout):
            guard layout.key.scale == scale, layout.key.revision == revision, layout.key.monitor == monitor
            else { return nil }
            return layout.value.fullscreenLayoutFrame
        case .none:
            return nil
        }
    }
}

extension WorkspaceSwipePresentation {
    func confirmHandoff(_ flight: Flight) {
        guard isCurrent(flight) else { return }
        let failed = flight.settlement?.failed == true
        cancel(flight, reason: failed ? "placement-failed" : "completed")
    }
}

extension WorkspaceSwipePresentation {
    func pendingSwitchTarget(on monitorId: Monitor.ID) -> WorkspaceDescriptor.ID? {
        guard let flight = flights[monitorId], !flight.committing, flight.motion.target == 1 else { return nil }
        return flight.destination.id
    }

    func animateSwitch(
        to _: WorkspaceDescriptor.ID,
        on _: Monitor.ID,
        isNext _: Bool?
    ) -> Bool {
        false
    }

    func finishKeyboardMotion(_ flight: Flight) {
        flight.motionFinished = true
        refreshController?.stopDisplayLinkIfIdle(for: flight.preparation.monitor.displayId)
    }
}

@MainActor
final class WorkspaceSwipePresentation {
    weak var refreshController: LayoutRefreshController?
    var preparation: Preparation?
    private(set) var flights: [Monitor.ID: Flight] = [:]
    private weak var gestureFlight: Flight?
    private var pendingPreviewMonitorId: Monitor.ID?
    private var chainMonitorId: Monitor.ID?
    private var latestSerial = 0
    private var latestGestureMonitorId: Monitor.ID?
    private var focusOwed = false
    let mediaTimeProvider: () -> TimeInterval

    init(
        refreshController: LayoutRefreshController,
        mediaTimeProvider: @escaping () -> TimeInterval = CACurrentMediaTime
    ) {
        self.refreshController = refreshController
        self.mediaTimeProvider = mediaTimeProvider
    }

    var controller: WMController? {
        refreshController?.controller
    }

    var flight: Flight? {
        gestureFlight.flatMap { isCurrent($0) ? $0 : nil }
    }

    var hasPresentation: Bool {
        !flights.isEmpty
    }

    func hasDisplayWork(_ displayId: CGDirectDisplayID) -> Bool {
        flights.values.contains { hasDisplayWork($0, displayId) }
    }

    private func hasDisplayWork(_ flight: Flight, _ displayId: CGDirectDisplayID) -> Bool {
        flight.preparation.monitor.displayId == displayId
            && (!flight.committing || flight.isKeyboard && !flight.motionFinished)
            && (flight.motion.target != nil || flight.carry != nil)
    }

    func prepare(monitorId: Monitor.ID, timestamp: TimeInterval, waitForDirection: Bool = false) -> Bool {
        gestureFlight = nil
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        let mediaTime = mediaTimeProvider()
        let existing = flights[monitorId]
        if let existing, existing.committing || existing.motion.target == 1 {
            chainMonitorId = monitorId
            return false
        }
        chainMonitorId = nil
        if let existing, !existing.committing,
           existing.motion.target != nil, existing.motion.catchMotion(
               cumulativeUnits: 0, timestamp: timestamp, animationTime: mediaTime
           )
        {
            existing.progress = existing.motion.progress(at: mediaTime)
            existing.phase = .tracking
            gestureFlight = existing
            trace("caught", progress: existing.progress)
            return true
        }
        if let existing { cancel(existing, reason: "new-contact") }
        preparation = nil
        pendingPreviewMonitorId = monitorId
        if !waitForDirection { preparePreview() }
        return false
    }

    func preparePreview() {
        guard let monitorId = pendingPreviewMonitorId else { return }
        pendingPreviewMonitorId = nil
        guard let controller, controller.motionPolicy.animationsEnabled else { return }
        preparation = makePreparation(monitorId: monitorId)
    }

    func warmPreviews() {}

    @discardableResult
    func begin(
        axis: WorkspaceSwipeAxis, cumulative: Double, timestamp: TimeInterval,
        recognitionMovement: SwipeEvent? = nil
    ) -> Bool {
        _ = (axis, cumulative, timestamp, recognitionMovement)
        guard let controller, controller.motionPolicy.animationsEnabled else { return false }
        preparePreview()
        return false
    }

    @discardableResult
    func update(cumulative: Double, timestamp: TimeInterval) -> Bool {
        guard let flight, !flight.committing, flight.motion.target == nil else { return false }
        guard participantsAreCurrent(flight) else {
            cancel(flight, reason: "invalidated")
            return true
        }
        flight.motion.update(cumulativeUnits: cumulative * flight.inputSign, timestamp: timestamp)
        present(flight, at: mediaTimeProvider())
        return true
    }

    @discardableResult
    func release(timestamp: TimeInterval, allowFlick: Bool) -> Bool {
        guard let flight, !flight.committing else { return false }
        guard flight.motion.release(
            timestamp: timestamp, allowFlick: allowFlick, animationTime: mediaTimeProvider(),
            motion: controller?.motionPolicy.snapshot() ?? .enabled
        ) else {
            cancel(flight, reason: "invalid-release")
            return true
        }
        flight.phase = .settling
        if !activateDisplayLink(for: flight) {
            if flight.motion.target == 1 {
                commit(flight)
            } else {
                cancel(flight, reason: "display-link-unavailable")
            }
        }
        return true
    }

    func activateDisplayLink(for flight: Flight) -> Bool {
        if refreshController?
            .displayLinkActivationForTests?(flight.preparation.monitor.displayId) == true { return true }
        guard let link = refreshController?.getOrCreateDisplayLink(for: flight.preparation.monitor.displayId) else {
            return false
        }
        link.add(to: .main, forMode: .common)
        return true
    }

    func otherGestureRecognized(on monitorId: Monitor.ID) {
        noteNewestGesture(on: monitorId)
        guard chainMonitorId == nil else {
            chainMonitorId = nil
            return
        }
        cancel(reason: "other-gesture")
    }

    func noteSwitchWithoutPresentation(on monitorId: Monitor.ID) {
        noteNewestGesture(on: monitorId)
    }

    func forgetNewestGesture(onDisplay displayId: CGDirectDisplayID) {
        guard latestGestureMonitorId?.displayId == displayId else { return }
        let survivor = flights.values.max { $0.serial < $1.serial }
        latestGestureMonitorId = survivor?.preparation.monitor.id
        if let survivor { latestSerial = survivor.serial }
    }

    private func noteNewestGesture(on monitorId: Monitor.ID) {
        latestSerial += 1
        latestGestureMonitorId = monitorId
    }

    func tick(displayId: CGDirectDisplayID, timestamp: TimeInterval) {
        for flight in flights.values where hasDisplayWork(flight, displayId) {
            guard participantsAreCurrent(flight) else {
                cancel(flight, reason: "invalidated")
                continue
            }
            present(flight, at: timestamp)
            if flight.motion.isComplete(at: timestamp) {
                if flight.committing {
                    finishKeyboardMotion(flight)
                } else if flight.motion.target == 1 {
                    commit(flight)
                } else {
                    cancel(flight, reason: "cancelled")
                }
            }
        }
    }

    func stopPreparing(warm: Bool = false) {
        pendingPreviewMonitorId = nil
        chainMonitorId = nil
        guard flight == nil else { return }
        preparation = nil
        if warm {
            refreshController?.collectUnusedWorkspacesIfIdle()
        }
    }

    func cancelFlights(onDisplay displayId: CGDirectDisplayID, reason: String) {
        for flight in Array(flights.values) where flight.preparation.monitor.displayId == displayId {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        forgetNewestGesture(onDisplay: displayId)
    }

    func windowRemoved(_: WindowToken) {}

    func windowFrameChanged(_: UInt32) {}

    func syncAvailability() {
        guard let controller else { return }
        let swipes = controller.settings.gestures.workspaceSwipeEnabled
        let slides = controller.settings.slideWorkspaceSwitchesUntracked
        for flight in Array(flights.values) where !(flight.isKeyboard ? slides : swipes) {
            cancel(flight, reason: "disabled", settlingFocus: false)
        }
    }

    func present(_ flight: Flight, at timestamp: TimeInterval) {
        flight.progress = flight.motion.progress(at: timestamp)
        flight.carried = flight.carry?(timestamp) ?? .zero
        if flight.carried == .zero { flight.carry = nil }
    }

    func trace(_ action: String, progress: Double = 0, flightSerial: Int? = nil) {
        _ = (action, progress, flightSerial)
    }
}

extension WorkspaceSwipePresentation {
    private func beginPreparation() -> (Preparation?, predecessor: Flight?) {
        guard let chainMonitorId else { return (currentPreparation(), nil) }
        self.chainMonitorId = nil
        if let existing = flights[chainMonitorId] {
            return (makePreparation(monitorId: chainMonitorId, chainedSource: existing.destination), existing)
        }
        return (currentPreparation() ?? makePreparation(monitorId: chainMonitorId), nil)
    }

    func install(_ flight: Flight, after predecessor: Flight?, tracksGesture: Bool = true) {
        let monitor = flight.preparation.monitor
        refreshController?.stopScrollAnimation(for: monitor.displayId)
        if let predecessor {
            flight.chained = true
            flight.carry = { predecessor.residual(at: $0) }
            _ = activateDisplayLink(for: flight)
        }
        noteNewestGesture(on: monitor.id)
        flight.serial = latestSerial
        flights[monitor.id] = flight
        if tracksGesture { gestureFlight = flight }
        trace(predecessor == nil ? "began" : "chained", flightSerial: flight.serial)
    }

    func cancel(reason: String) {
        guard let flight else {
            stopPreparing()
            return
        }
        cancel(flight, reason: reason)
    }

    func cancelAll(reason: String) {
        focusOwed = false
        for flight in Array(flights.values) {
            cancel(flight, reason: reason, settlingFocus: false)
        }
        stopPreparing()
    }

    func cancel(_ flight: Flight, reason: String, settlingFocus: Bool = true) {
        let monitorId = flight.preparation.monitor.id
        guard flights[monitorId] === flight else { return }
        flights[monitorId] = nil
        flight.settlement?.onChange = nil
        controller?.axManager.workspaceFrameSettlements.removeAll { $0 === flight.settlement }
        if preparation?.monitor.id == monitorId { preparation = nil }
        trace(reason, progress: flight.progress, flightSerial: flight.serial)
        controller?.surfaceReconciler.noteWorldChanged()
        refreshController?.stopDisplayLinkIfIdle(for: flight.preparation.monitor.displayId)
        if settlingFocus, flight.serial == latestSerial, !flight.committing, reason != "chained",
           focusOwed || flights.values.contains(where: { $0.preparation.monitor.id != monitorId })
        {
            settleOwedFocus(on: flight.preparation.monitor)
        }
        if ["completed", "placement-failed", "cancelled"].contains(reason) {
            refreshController?.collectUnusedWorkspacesIfIdle()
        }
    }

    func checkSettlement() {
        for flight in Array(flights.values) {
            guard flight.committing, let settlement = flight.settlement, settlement.isSettled else { continue }
            if settlement.tokens.contains(where: {
                refreshController?.hasPendingRevealTransaction(for: $0.windowId) == true
            }) { continue }
            let failed = flight.settlement?.failed == true
            cancel(flight, reason: failed ? "placement-failed" : "completed")
        }
    }

    func didSubmitPlacement() {
        guard let flight else { return }
        didSubmitPlacement(flight)
    }

    func didSubmitPlacement(_ flight: Flight) {
        guard isCurrent(flight), flight.committing else { return }
        flight.settlement?.seal()
    }

    func commit(_ flight: Flight) {
        let monitor = flight.preparation.monitor
        guard let controller, let refreshController,
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == flight.preparation.source.id
        else {
            cancel(flight, reason: "superseded")
            return
        }
        let takesFocus = flight.serial == latestSerial || latestGestureMonitorId == monitor.id
        flight.phase = .committing
        let settlement =
            AXFrameSettlement(tokens: Set(controller.workspaceManager.entries(in: flight.destination.id).map(\.token)))
        flight.settlement = settlement
        settlement.onChange = { [weak self] in self?.checkSettlement() }
        controller.axManager.workspaceFrameSettlements.append(settlement)
        controller.workspaceNavigationHandler.saveNiriViewportState(for: flight.preparation.source.id)
        guard controller.workspaceManager.setActiveWorkspace(
            flight.destination.id, on: monitor.id, updateInteractionMonitor: takesFocus
        ) else {
            flight.phase = .settling
            cancel(flight, reason: "commit-failed")
            return
        }
        trace(takesFocus ? "committed" : "committed-background", progress: flight.progress, flightSerial: flight.serial)
        let placementSubmitted: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight else { return }
            didSubmitPlacement(flight)
        }
        let placementInvalidated: LayoutRefreshController.PostLayoutAction = { [weak self, weak flight] in
            guard let self, let flight, isCurrent(flight) else { return }
            cancel(flight, reason: "placement-invalidated")
        }
        if takesFocus {
            focusOwed = false
            controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
                targetWorkspaceId: flight.destination.id, monitor: monitor, startScrollAnimation: false,
                placementSubmitted: placementSubmitted, placementInvalidated: placementInvalidated,
                keyboardFlight: flight.isKeyboard ? .init(flight) : nil
            )
        } else {
            focusOwed = flights.values.contains { $0.serial > flight.serial }
            refreshController.stopScrollAnimation(for: monitor.displayId)
            refreshController.commitWorkspaceTransition(
                postLayout: placementSubmitted,
                postLayoutInvalidated: placementInvalidated
            )
            if !focusOwed { keepFocusOffHiddenWorkspace(flight.preparation.source.id) }
        }
        flight.phase = .waitingForPlacement
        refreshController.stopDisplayLinkIfIdle(for: monitor.displayId)
    }

    func ownsKeyboardFocus(_ target: RefreshPostLayoutAction.KeyboardFocusTarget) -> Bool {
        guard let flight = flights[target.monitorId], ObjectIdentifier(flight) == target.flight,
              flight.isKeyboard, flight.committing
        else { return false }
        return flight.serial == latestSerial || latestGestureMonitorId == target.monitorId
    }

    private func keepFocusOffHiddenWorkspace(_ workspaceId: WorkspaceDescriptor.ID) {
        guard let controller, let monitorId = latestGestureMonitorId,
              let monitor = controller.workspaceManager.monitor(byId: monitorId),
              let token = controller.workspaceManager.nativeManagedFocusToken,
              controller.workspaceManager.entry(for: token)?.workspaceId == workspaceId
        else { return }
        settleOwedFocus(on: monitor)
    }

    private func settleOwedFocus(on monitor: Monitor) {
        focusOwed = false
        guard let controller, let workspace = controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        else { return }
        trace("focus-owed")
        _ = controller.workspaceManager.setInteractionMonitor(monitor.id)
        controller.workspaceNavigationHandler.commitWorkspaceTransitionFocusHandoff(
            targetWorkspaceId: workspace.id, monitor: monitor, startScrollAnimation: false
        )
    }
}
