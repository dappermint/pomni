// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

@MainActor
final class OverviewController {
    private(set) weak var wmController: WMController?
    let motionPolicy: MotionPolicy
    private let environment: OverviewEnvironment

    private(set) var state: OverviewState = .closed {
        didSet { if state.isOpen != oldValue.isOpen { onVisibilityChanged?() } }
    }

    var onVisibilityChanged: (() -> Void)?
    private let overviewSnapshot: OverviewSnapshot
    let drag: OverviewDragSession
    private let mutationSession: OverviewMutationSession
    private let structuralActions: OverviewStructuralActions
    private let projection: OverviewViewportProjection
    var selectedWindowHandle: WindowHandle? {
        projection.selectedWindowHandle
    }

    var activeInteractionMonitorId: Monitor.ID? {
        projection.activeInteractionMonitorId
    }

    private var presentation: OverviewPresentation

    private let thumbnailCapture: OverviewThumbnailCapture
    let windowSession: OverviewWindowSession
    private(set) var animator: OverviewAnimator?

    let focusSession: OverviewFocusSession
    private let inputSession: OverviewInputSession
    let input: OverviewInputHandler

    var canPerformStructuralHotkey: Bool {
        !mutationSession.isTransferring
    }

    var onPrepareActivation: ((WindowHandle, WorkspaceDescriptor.ID) -> Void)?
    var onActivateWindow: ((WindowHandle, WorkspaceDescriptor.ID) -> Void)?
    var onActivateWorkspace: ((WorkspaceDescriptor.ID) -> Bool)?
    var onCloseWindow: ((WindowHandle) -> Bool)?
    private let wallpaperCache = OverviewWallpaperCache()
    var isOpen: Bool {
        state.isOpen
    }

    init(
        wmController: WMController,
        motionPolicy: MotionPolicy,
        environment: OverviewEnvironment = .init(),
        ownedWindowRegistry: OwnedWindowRegistry = .shared,
        previewCapture: OverviewThumbnailCapture? = nil,
        animationInstaller: OverviewAnimator.AnimationInstaller? = nil,
        animationMediaTimeProvider: @escaping OverviewAnimator.MediaTimeProvider = CACurrentMediaTime
    ) {
        presentation = OverviewPresentation(settings: wmController.settings)
        let windowFacts = OverviewWindowFacts(wmController: wmController, environment: environment)
        structuralActions = OverviewStructuralActions(wmController: wmController, windowFacts: windowFacts)
        overviewSnapshot = OverviewSnapshot(wmController: wmController, facts: windowFacts)
        projection = OverviewViewportProjection(
            wmController: wmController,
            snapshot: overviewSnapshot,
            scale: presentation.configuredScale
        )
        focusSession = OverviewFocusSession(
            wmController: wmController,
            environment: environment,
            projection: projection,
            snapshot: overviewSnapshot
        )
        mutationSession = OverviewMutationSession(
            wmController: wmController,
            projection: projection,
            windowFacts: windowFacts,
            structuralActions: structuralActions
        )
        windowSession = OverviewWindowSession(
            projection: projection,
            ownedWindowRegistry: ownedWindowRegistry,
            motionPolicy: motionPolicy
        )
        drag = OverviewDragSession(
            projection: projection,
            snapshot: overviewSnapshot,
            windowSession: windowSession,
            structuralActions: structuralActions,
            mutationSession: mutationSession
        )
        thumbnailCapture = previewCapture ?? OverviewThumbnailCapture()
        input = OverviewInputHandler(
            projection: projection,
            windowSession: windowSession,
            snapshot: overviewSnapshot
        )
        self.wmController = wmController
        self.motionPolicy = motionPolicy
        self.environment = environment
        inputSession = OverviewInputSession(environment: environment, wmController: wmController)
        connectSession(animationInstaller: animationInstaller, animationMediaTimeProvider: animationMediaTimeProvider)
    }

    private func connectSession(
        animationInstaller: OverviewAnimator.AnimationInstaller?,
        animationMediaTimeProvider: @escaping OverviewAnimator.MediaTimeProvider
    ) {
        drag.connect(overview: self)
        focusSession.connect(overview: self)
        mutationSession.connect(overview: self)
        animator = OverviewAnimator(
            controller: self,
            animationInstaller: animationInstaller,
            mediaTimeProvider: animationMediaTimeProvider
        )
        input.connect(controller: self)
        windowSession.onLayoutsUpdated = { [weak self] in
            self?.updatePreviewVisibility()
        }
        windowSession.previewForHandle = { [weak thumbnailCapture] handle in
            thumbnailCapture?.preview(for: handle)
        }
        wallpaperCache.onCapture = { [weak self] in
            guard let self, state.isOpen else { return }
            updateWindowDisplays()
        }
        windowSession.wallpaperForDisplay = { [weak wallpaperCache] displayId, maxPixelSize in
            wallpaperCache?.image(for: displayId, maxPixelSize: maxPixelSize)
        }
        thumbnailCapture.onPreview = { [weak windowSession] handle, frame in
            windowSession?.updatePreview(frame, for: handle)
        }
        thumbnailCapture.onCaptureStarted = { [weak self] in self?.environment.onThumbnailCaptureStarted() }
    }

    isolated deinit {
        endOwnedSession()
        cleanup()
    }
}

extension OverviewController {
    func performStructuralHotkey(_ command: HotkeyCommand, selectedHandle: WindowHandle) -> StructuralMutationOutcome? {
        structuralActions.performStructuralHotkey(command, selectedHandle: selectedHandle)
    }

    @discardableResult
    func executeStructuralHotkey(
        _ command: HotkeyCommand,
        selectedHandle: WindowHandle
    ) -> StructuralMutationOutcome? {
        guard !mutationSession.isTransferring else { return .unchanged }
        let outcome = performStructuralHotkey(command, selectedHandle: selectedHandle)
        if let outcome, case let .changed(mutation) = outcome {
            mutationSession.completeStructuralMutation(mutation)
        }
        return outcome
    }

    func open() {
        guard beginOpening() else { return }
        activateForInteraction()
        if motionPolicy.animationsEnabled {
            animator?.startOpenAnimation(displayIds: windowSession.displayIds)
        }
    }

    func beginOpening() -> Bool {
        guard case .closed = state, wmController != nil else { return false }

        focusSession.advancePostCloseHandoffGeneration()
        focusSession.pendingPostCloseHandoffValidity = nil

        prepareOpenState()
        windowSession.createWindows(
            controller: self,
            monitors: wmController?.workspaceManager.monitors ?? [],
            palette: presentation.renderPalette
        )
        beginOwnedSession()

        if motionPolicy.animationsEnabled {
            state = .opening
        } else {
            state = .open
            animator?.settle(at: 1)
        }

        updateWindowDisplays()
        windowSession.showWindows()
        return true
    }

    func resumeOpening() {
        focusSession.advancePostCloseHandoffGeneration()
        focusSession.pendingDismissReason = .cancel
        focusSession.pendingFocusTargetWindow = nil
        focusSession.pendingPostCloseHandoffValidity = nil
        state = motionPolicy.animationsEnabled ? .opening : .open
        projection.settleRestFrames(targetWindow: nil)
        updateWindowDisplays()
    }

    func prepareOpenState() {
        guard let wmController else { return }

        projection.activeInteractionMonitorId = wmController.monitorForInteraction()?.id
        presentation = OverviewPresentation(settings: wmController.settings)
        projection.scale = presentation.configuredScale
        overviewSnapshot.build()

        let manager = wmController.workspaceManager
        let focusedToken = manager.selectedManagedToken.map { token in
            manager.entry(for: token)?.target.hostedMetadata?.role.isSheet == true
                ? manager.hostedFamilyRoot(for: token) ?? token : token
        }
        if let focusedHandle = focusedToken.flatMap({ manager.handle(for: $0) }),
           overviewSnapshot.windows[focusedHandle] != nil
        {
            projection.selectedWindowHandle = focusedHandle
        }

        projection.rebuildProjectedLayouts()
    }

    func updateSettings() {
        guard let wmController else { return }

        let (scaleChanged, appearanceChanged) = presentation.update(settings: wmController.settings)

        guard state.isOpen else {
            projection.scale = presentation.configuredScale
            return
        }
        guard scaleChanged || appearanceChanged else { return }

        if scaleChanged {
            let anchors = projection.captureSelectedViewportAnchors()
            projection.scale = presentation.configuredScale
            projection.rebuildProjectedLayouts(preservingSelectedAnchors: anchors)
            updateWindowDisplays(palette: appearanceChanged ? presentation.renderPalette : nil)
        } else {
            windowSession.updatePalette(presentation.renderPalette)
        }
    }

    func dismiss(
        reason: OverviewDismissReason = .cancel,
        targetWindow: WindowHandle? = nil,
        animated: Bool
    ) {
        switch state {
        case .closed:
            return
        case .closing:
            if reason == .externalDeactivation {
                focusSession.pendingDismissReason = .externalDeactivation
                focusSession.pendingFocusTargetWindow = nil
                focusSession.pendingPostCloseHandoffValidity = nil
            }
            return
        case .opening,
             .open:
            break
        }

        if hasActiveDragSession {
            drag.cancelDrag()
        }

        mutationSession.releaseViewportPreservation()
        commitOverviewPans()
        let resolvedTargetWindow = reason == .selection ? targetWindow : nil
        if let resolvedTargetWindow {
            prepareActivation(resolvedTargetWindow)
        }
        focusSession.pendingDismissReason = reason
        focusSession.pendingFocusTargetWindow = resolvedTargetWindow
        focusSession.pendingPostCloseHandoffValidity = focusSession.currentPostCloseHandoffValidity()

        projection.settleRestFrames(targetWindow: resolvedTargetWindow)
        state = .closing(targetWindow: resolvedTargetWindow)
        updateWindowDisplays()

        if animated && motionPolicy.animationsEnabled {
            animator?.startCloseAnimation(
                targetWindow: resolvedTargetWindow,
                displayIds: windowSession.displayIds
            )
        } else {
            completeCloseTransition(targetWindow: resolvedTargetWindow)
        }
    }

    func commitOverviewPans() {
        guard let wmController else { return }
        let pans = projection.drainStripPans()
        guard !pans.isEmpty else { return }
        let affected = wmController.niriLayoutHandler.commitOverviewPans(pans)
        overviewSnapshot.refresh(affectedWorkspaceIds: affected, settledNiriFrames: true)
        projection.rebuildProjectedLayouts(revealingSelection: false)
    }

    func refreshCachedOverviewProjection(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>,
        selectedHandle: WindowHandle? = nil,
        settledNiriFrames: Bool = false,
        revealingSelection: Bool = true,
        preservingViewport: Bool = false,
        update: OverviewLayoutUpdate = .preserve
    ) {
        guard state.isOpen, let wmController else { return }
        environment.onCachedProjectionRefreshed(affectedWorkspaceIds)
        let workspaceManager = wmController.workspaceManager
        let selected = selectedHandle ?? projection.selectedWindowHandle
        let preservesViewport = preservingViewport && selected.map {
            overviewSnapshot.windows[$0]?.workspaceId == workspaceManager.workspace(for: $0.id)
        } == true
        let anchors = preservesViewport ? [:] : projection.captureSelectedViewportAnchors()
        let stripViewportOrigins = preservesViewport
            ? projection.captureStripViewportOrigins(in: affectedWorkspaceIds)
            : [:]

        overviewSnapshot.refresh(affectedWorkspaceIds: affectedWorkspaceIds, settledNiriFrames: settledNiriFrames)

        if let selectedHandle,
           overviewSnapshot.windows[selectedHandle] != nil,
           workspaceManager.entry(for: selectedHandle) != nil
        {
            projection.selectedWindowHandle = selectedHandle
        }
        projection.rebuildProjectedLayouts(
            preservingSelectedAnchors: anchors,
            preservingStripViewportOrigins: stripViewportOrigins,
            revealingSelection: revealingSelection && !preservesViewport
        )
        windowSession.updateWindowDisplays(state: state, update: update)
    }

    private func updateWindowDisplays(palette: OverviewRenderPalette? = nil) {
        windowSession.updateWindowDisplays(state: state, palette: palette)
    }

    private func updatePreviewVisibility() {
        let represented = Set(overviewSnapshot.windows.keys)
        switch state {
        case .closed:
            return
        case .closing:
            thumbnailCapture.reconcile(represented: represented, visible: [])
            return
        case .opening,
             .open:
            break
        }
        guard let wmController, !windowSession.displayIds.isEmpty else {
            thumbnailCapture.reconcile(represented: represented, visible: [])
            return
        }
        let screens = NSScreen.screens
        let projections: [OverviewPreviewProjection] = wmController.workspaceManager.monitors.compactMap { monitor in
            guard let layout = projection.layoutsByMonitor[monitor.id] else { return nil }
            return OverviewPreviewProjection(
                layout: layout,
                viewportFrame: OverviewLayoutCalculator.viewportFrame(for: monitor.frame),
                backingScaleFactor: screens.first(where: { $0.displayId == monitor.displayId })?.backingScaleFactor ?? 1
            )
        }
        var requests = OverviewThumbnailSizing.captureRequests(projections: projections)
        if let request = windowSession.dragPreviewRequest, represented.contains(request.handle) {
            requests.append(request)
        }
        thumbnailCapture.reconcile(represented: represented, visible: requests, prioritizing: selectedWindowHandle)
    }

    func onAnimationComplete(state: OverviewState) {
        self.state = state
        updateWindowDisplays()
    }

    func completeCloseTransition(targetWindow: WindowHandle?) {
        guard state.isOpen else { return }
        let rememberedZoom = Double(projection.scale)
        focusSession.completeCloseTransition(targetWindow: targetWindow) {
            animator?.settle(at: 0)
            state = .closed
            if let settings = wmController?.settings.overview,
               abs(settings.zoom - rememberedZoom) > Double(OverviewViewportProjection.zoomEpsilon)
            {
                settings.zoom = rememberedZoom
            }
            cleanup()
            endOwnedSession()
            updateWindowDisplays()
        }
        wmController?.layoutRefreshController.collectUnusedWorkspacesIfIdle()
    }

    func handleManagedWindowRemoved(_ entry: WindowState) {
        guard state.isOpen else { return }
        guard let removedHandle = overviewSnapshot.windows.first(where: { $0.value.token == entry.token })?.key else {
            return
        }
        if drag.draggedHandle === removedHandle { drag.cancelDrag() }
        thumbnailCapture.remove(handle: removedHandle)
        let visibleOrder = projection.canonicalLayout()?.allWindows
            .filter(\.matchesSearch)
            .map(\.handle) ?? []
        guard overviewSnapshot.remove(removedHandle) != nil else { return }

        var nextSelection = projection.selectedWindowHandle
        if projection.selectedWindowHandle == removedHandle {
            nextSelection = OverviewNavigation.selectionAfterRemoving(
                removedHandle,
                from: visibleOrder,
                availableHandles: Set(overviewSnapshot.windows.keys)
            )
            projection.selectedWindowHandle = nextSelection
        }
        if focusSession.pendingFocusTargetWindow == removedHandle {
            focusSession.pendingFocusTargetWindow = nextSelection
        }

        refreshCachedOverviewProjection(
            affectedWorkspaceIds: [entry.workspaceId],
            selectedHandle: nextSelection
        )
    }

    func beginOwnedSession() {
        focusSession.capturePreviousFrontmostApplication()
        inputSession.start(
            inputHandler: input,
            onResignActive: { [weak self] in self?.handleApplicationDidResignActive() },
            onDisplayChange: { [weak self] in self?.completeCloseTransition(targetWindow: nil) }
        )
        focusSession.pendingDismissReason = .cancel
        focusSession.pendingFocusTargetWindow = nil
        focusSession.pendingPostCloseHandoffValidity = nil
    }

    func activateForInteraction() {
        environment.activatePomni()
        guard let window = windowSession.primaryOverviewWindow() else { return }
        inputSession.claimKeyboard()
        window.show(asKeyWindow: true)
    }

    func refreshOverviewShortcutsIfActive() {
        inputSession.refreshShortcutsIfActive()
    }

    func handleApplicationDidResignActive() {
        guard state.isOpen else { return }
        inputSession.releaseKeyboard()
        dismiss(reason: .externalDeactivation, animated: true)
    }

    private func cleanup() {
        thumbnailCapture.clear()
        wallpaperCache.clear()
        input.reset()
        projection.searchQuery = ""
        projection.scale = 1.0
        projection.selectedWindowHandle = nil
        projection.activeInteractionMonitorId = nil
        overviewSnapshot.reset()
        projection.resetLayouts()
        drag.reset()
        mutationSession.reset()
        windowSession.closeWindows()
    }

    private func endOwnedSession() {
        inputSession.stop()
        focusSession.previousFrontmostApplicationPID = nil
        focusSession.pendingDismissReason = .cancel
        focusSession.pendingFocusTargetWindow = nil
        focusSession.pendingPostCloseHandoffValidity = nil
    }

    var hasActiveDragSession: Bool {
        drag.isActive
    }
}

extension OverviewController {
    func focusTargetWindow(_ handle: WindowHandle) {
        guard let workspaceId = activationWorkspaceId(for: handle) else { return }
        onActivateWindow?(handle, workspaceId)
    }

    func activateWorkspace(_ workspaceId: WorkspaceDescriptor.ID) {
        guard case .open = state, let wmController else { return }
        guard !hasActiveDragSession else { return }
        commitOverviewPans()
        let workspaceManager = wmController.workspaceManager
        let previousWorkspaceId = workspaceManager.monitorForWorkspace(workspaceId)
            .flatMap { workspaceManager.activeWorkspace(on: $0.id)?.id }
        guard onActivateWorkspace?(workspaceId) == true else {
            dismiss(reason: .cancel, animated: true)
            return
        }
        refreshCachedOverviewProjection(
            affectedWorkspaceIds: Set([previousWorkspaceId, workspaceId].compactMap { $0 }),
            settledNiriFrames: true,
            revealingSelection: false
        )
        dismiss(reason: .workspaceActivation, animated: true)
    }

    func createWorkspace(on monitorId: Monitor.ID) {
        guard case .open = state, !hasActiveDragSession,
              let workspace = wmController?.workspaceNavigationHandler.createOverviewWorkspace(on: monitorId)
        else { return }
        activateWorkspace(workspace.id)
    }

    func prepareActivation(_ handle: WindowHandle) {
        guard let wmController, let workspaceId = activationWorkspaceId(for: handle) else { return }
        let workspaceManager = wmController.workspaceManager
        let previousWorkspaceId = workspaceManager.monitorForWorkspace(workspaceId)
            .flatMap { workspaceManager.activeWorkspace(on: $0.id)?.id }
        onPrepareActivation?(handle, workspaceId)
        refreshCachedOverviewProjection(
            affectedWorkspaceIds: Set([previousWorkspaceId, workspaceId].compactMap { $0 }),
            selectedHandle: handle,
            settledNiriFrames: true
        )
    }

    func activationWorkspaceId(for handle: WindowHandle) -> WorkspaceDescriptor.ID? {
        guard let wmController,
              wmController.workspaceManager.handle(for: handle.id) === handle
        else { return nil }
        return wmController.workspaceManager.entry(for: handle)?.workspaceId
    }

    @discardableResult
    func closeWindow(_ handle: WindowHandle) -> Bool {
        guard case .open = state else { return false }
        return onCloseWindow?(handle) == true
    }
}

extension OverviewController {
    func installAnimation(
        _ transition: OverviewNativeTransition,
        on displayId: CGDirectDisplayID,
        completion: OverviewAnimationCompletion
    ) -> Bool {
        windowSession.installAnimation(transition, on: displayId, completion: completion)
    }

    func cancelAnimations() {
        windowSession.cancelAnimations()
    }

    func commitOpen() {
        activateForInteraction()
        animator?.startOpenAnimation(displayIds: windowSession.displayIds)
    }

    func reverseClosingTransition() {
        guard case .closing = state else { return }
        resumeOpening()
        activateForInteraction()
        if motionPolicy.animationsEnabled {
            animator?.startOpenAnimation(displayIds: windowSession.displayIds)
        } else {
            animator?.settle(at: 1)
        }
    }

    func invalidateDeferredActionsForServiceStop() {
        focusSession.advancePostCloseHandoffGeneration()
        focusSession.pendingDismissReason = .externalDeactivation
        focusSession.pendingFocusTargetWindow = nil
        focusSession.pendingPostCloseHandoffValidity = nil
        guard state.isOpen else { return }
        completeCloseTransition(targetWindow: nil)
    }

    var isInteractiveTransitionActive: Bool {
        animator?.isTracking == true
    }

    var transitionProgress: Double {
        animator?.currentProgress ?? 0
    }

    func presentProgress(_ progress: Double) {
        windowSession.presentProgress(progress)
    }

    func beginInteractiveTransition() -> Bool {
        guard motionPolicy.animationsEnabled, let animator else { return false }
        guard !animator.isTracking else { return true }
        switch state {
        case .closed:
            guard beginOpening() else { return false }
        case .open:
            let dismissal = input.selectionDismissal()
            resumeOpening()
            focusSession.pendingDismissReason = dismissal.reason
            focusSession.pendingFocusTargetWindow = dismissal.targetWindow
        case .closing:
            let reason = focusSession.pendingDismissReason
            let targetWindow = focusSession.pendingFocusTargetWindow
            resumeOpening()
            focusSession.pendingDismissReason = reason
            focusSession.pendingFocusTargetWindow = targetWindow
        case .opening:
            break
        }
        input.beginGestureScrollSuppression()
        animator.beginTracking()
        return true
    }

    func updateInteractiveTransition(
        cumulativeUnits: Double, timestamp: TimeInterval, recognitionMovement: SwipeEvent? = nil
    ) {
        animator?.track(
            cumulativeProgress: TrackpadGestureIntent.overviewProgress(units: cumulativeUnits),
            timestamp: timestamp,
            recognitionMovement: recognitionMovement.map {
                SwipeEvent(delta: TrackpadGestureIntent.overviewProgress(units: $0.delta), timestamp: $0.timestamp)
            }
        )
    }

    func endInteractiveTransition(timestamp: TimeInterval?) {
        guard let animator, let target = animator.endTracking(timestamp: timestamp) else { return }
        guard case .opening = state else {
            animator.cancelAnimation()
            return
        }
        if target == 1 {
            windowSession.updateWindowDisplays(state: state)
            commitOpen()
        } else {
            dismiss(
                reason: focusSession.pendingDismissReason,
                targetWindow: focusSession.pendingFocusTargetWindow,
                animated: true
            )
        }
    }
}

extension OverviewController {
    func toggle() {
        switch state {
        case .closed:
            open()
        case .opening:
            if isInteractiveTransitionActive, transitionProgress < 0.5 {
                commitOpen()
            } else {
                input.dismissToSelection(animated: true)
            }
        case .open:
            input.dismissToSelection(animated: true)
        case .closing:
            reverseClosingTransition()
        }
    }
}

@MainActor
final class OverviewAnimationCompletion: NSObject, CAAnimationDelegate {
    weak var animator: OverviewAnimator?
    let displayId: CGDirectDisplayID
    let generation: UInt64

    init(animator: OverviewAnimator, displayId: CGDirectDisplayID, generation: UInt64) {
        self.animator = animator
        self.displayId = displayId
        self.generation = generation
    }

    func complete() {
        animator?.animationCompleted(displayId: displayId, generation: generation)
    }

    nonisolated func animationDidStop(_: CAAnimation, finished flag: Bool) {
        guard flag else { return }
        Task { @MainActor [self] in
            complete()
        }
    }
}

@MainActor
final class OverviewAnimator {
    typealias AnimationInstaller = @MainActor (
        CGDirectDisplayID,
        OverviewNativeTransition,
        OverviewAnimationCompletion
    ) -> Bool

    typealias MediaTimeProvider = @MainActor () -> CFTimeInterval

    private enum Transition {
        case opening
        case closing(targetWindow: WindowHandle?)
    }

    private struct Gesture {
        let baseline: Double
        let tracker = SwipeTracker(historyLimit: 0.15)
        var origin: Double?
        var progress: Double
        var velocity = 0.0
        var released = false
    }

    private weak var controller: OverviewController?
    private let animationInstaller: AnimationInstaller?
    private let mediaTimeProvider: MediaTimeProvider

    private var animation: OverviewNativeTransition?
    private var transition: Transition?
    private var gesture: Gesture?
    private var pendingDisplayIds: Set<CGDirectDisplayID> = []
    private var lastProgress = 0.0
    private var installing = false

    private(set) var generation: UInt64 = 0
    private(set) var completedGeneration: UInt64?
    private(set) var completionCount: UInt64 = 0

    var isAnimating: Bool {
        animation != nil
    }

    var isTracking: Bool {
        gesture.map { !$0.released } ?? false
    }

    var currentProgress: Double {
        animation?.value(at: mediaTimeProvider()) ?? gesture?.progress ?? lastProgress
    }

    var currentVelocity: Double {
        animation?.velocity(at: mediaTimeProvider()) ?? gesture?.velocity ?? 0
    }

    var activeDisplayIds: Set<CGDirectDisplayID> {
        pendingDisplayIds
    }

    init(
        controller: OverviewController,
        animationInstaller: AnimationInstaller? = nil,
        mediaTimeProvider: @escaping MediaTimeProvider = CACurrentMediaTime
    ) {
        self.controller = controller
        self.animationInstaller = animationInstaller
        self.mediaTimeProvider = mediaTimeProvider
    }

    func startOpenAnimation(displayIds: [CGDirectDisplayID]) {
        beginTransition(.opening, to: 1, displayIds: displayIds)
    }

    func startCloseAnimation(targetWindow: WindowHandle?, displayIds: [CGDirectDisplayID]) {
        beginTransition(.closing(targetWindow: targetWindow), to: 0, displayIds: displayIds)
    }

    func cancelAnimation() {
        settle(at: currentProgress)
    }

    func settle(at progress: Double) {
        lastProgress = progress
        gesture = nil
        discardAnimation()
    }

    func beginTracking() {
        guard !isTracking else { return }
        let progress = currentProgress
        discardAnimation()
        gesture = Gesture(baseline: OverviewNativeTransition.rubberBandInverse(progress), progress: progress)
        controller?.presentProgress(progress)
    }

    func track(cumulativeProgress: Double, timestamp: TimeInterval, recognitionMovement: SwipeEvent? = nil) {
        guard var gesture, !gesture.released else { return }
        let origin: Double
        if let latched = gesture.origin {
            origin = latched
        } else {
            origin = cumulativeProgress
            gesture.origin = origin
            gesture.tracker.seed(recognitionMovement, endingAt: timestamp)
        }
        let progress = OverviewNativeTransition.rubberBand(gesture.baseline + cumulativeProgress - origin)
        gesture.tracker.push(delta: progress - gesture.progress, timestamp: timestamp)
        gesture.progress = progress
        gesture.velocity = gesture.tracker.velocity()
        self.gesture = gesture
        controller?.presentProgress(progress)
    }

    func endTracking(timestamp: TimeInterval?) -> Double? {
        guard var gesture, !gesture.released else { return nil }
        if let timestamp, gesture.origin != nil {
            gesture.tracker.push(delta: 0, timestamp: timestamp)
            gesture.velocity = gesture.tracker.velocity()
        } else {
            gesture.velocity = 0
        }
        gesture.released = true
        self.gesture = gesture
        let target = OverviewNativeTransition.releaseTarget(progress: gesture.progress, velocity: gesture.velocity)
        return target
    }

    func targetWindow() -> WindowHandle? {
        guard case let .closing(targetWindow) = transition else { return nil }
        return targetWindow
    }

    func animationCompleted(displayId: CGDirectDisplayID, generation: UInt64) {
        guard generation == self.generation,
              pendingDisplayIds.remove(displayId) != nil,
              animation != nil
        else { return }
        completeTransition(generation: generation)
    }

    private func discardAnimation() {
        generation &+= 1
        pendingDisplayIds.removeAll(keepingCapacity: true)
        animation = nil
        transition = nil
        controller?.cancelAnimations()
    }

    private func beginTransition(
        _ transition: Transition,
        to: Double,
        displayIds: [CGDirectDisplayID]
    ) {
        let startTime = mediaTimeProvider()
        let from = animation?.value(at: startTime) ?? gesture?.progress ?? (to == 1 ? 0 : 1)
        let initialVelocity = animation?.velocity(at: startTime) ?? gesture?.velocity ?? 0
        let response = gesture.map { OverviewNativeTransition.compressedResponse(forReleaseVelocity: $0.velocity) }
            ?? OverviewNativeTransition.response
        gesture = nil
        generation &+= 1
        let animation = OverviewNativeTransition(
            generation: generation,
            startTime: startTime,
            from: from,
            to: to,
            initialVelocity: initialVelocity,
            response: response
        )
        completedGeneration = nil
        self.transition = transition
        self.animation = animation
        lastProgress = from
        pendingDisplayIds = Set(displayIds)
        installing = true
        for displayId in pendingDisplayIds {
            let completion = OverviewAnimationCompletion(
                animator: self,
                displayId: displayId,
                generation: generation
            )
            let installed = if let animationInstaller {
                animationInstaller(displayId, animation, completion)
            } else {
                controller?.installAnimation(animation, on: displayId, completion: completion) ?? false
            }
            if !installed {
                pendingDisplayIds.remove(displayId)
            }
        }
        installing = false
        completeTransition(generation: generation)
    }

    private func completeTransition(generation: UInt64) {
        guard generation == self.generation,
              !installing,
              pendingDisplayIds.isEmpty,
              let transition
        else { return }

        completedGeneration = generation
        completionCount &+= 1
        animation = nil
        self.transition = nil

        switch transition {
        case .opening:
            lastProgress = 1
            controller?.onAnimationComplete(state: .open)
        case let .closing(targetWindow):
            lastProgress = 0
            controller?.completeCloseTransition(targetWindow: targetWindow)
        }
    }
}

struct OverviewNativeTransition {
    static let response = 0.25
    static let closeHandoffProgress = 0.01
    static let closeRevealProgress = 0.08
    static let settleTimeResolution: CFTimeInterval = 0.001
    private static let rubberBandCoefficient = 0.55
    private static let rubberBandDimension = 0.30
    private static let flickVelocity = 0.5
    private static let inertia = 0.15
    private static let responseCompression = 0.25

    let generation: UInt64
    let startTime: CFTimeInterval
    let from: Double
    let target: Double
    let initialVelocity: Double
    let response: Double
    let duration: CFTimeInterval
    private let spring: CriticalSpring

    var chromeExitResponse: Double? {
        target == 0 ? response / 2 : nil
    }

    private var normalizedVelocity: Double {
        target == from ? 0 : initialVelocity / (target - from)
    }

    init(
        generation: UInt64,
        startTime: CFTimeInterval,
        from: Double,
        to: Double,
        initialVelocity: Double = 0,
        response: Double = Self.response
    ) {
        self.generation = generation
        self.startTime = startTime
        self.from = from
        target = to
        self.initialVelocity = initialVelocity
        self.response = response
        let frequency = 2 * .pi / response
        spring = CriticalSpring(displacement: from - to, initialVelocity: initialVelocity, frequency: frequency)
        let normalizedVelocity = to == from ? 0 : initialVelocity / (to - from)
        let settlingDuration = to == from
            ? 0
            : Self.makeSpring(initialVelocity: normalizedVelocity, frequency: frequency).settlingDuration
        duration = to == 0
            ? spring.settleTime(within: Self.closeHandoffProgress, latest: settlingDuration)
            : settlingDuration
    }

    func value(at time: CFTimeInterval) -> Double {
        let elapsed = max(0, time - startTime)
        guard elapsed < duration else { return target }
        return target + spring.offset(at: elapsed)
    }

    func velocity(at time: CFTimeInterval) -> Double {
        let elapsed = max(0, time - startTime)
        guard elapsed < duration else { return 0 }
        return spring.velocity(at: elapsed)
    }

    func makeAnimation(keyPath: String, response: Double? = nil) -> CASpringAnimation {
        let animation = Self.makeSpring(
            initialVelocity: normalizedVelocity,
            frequency: response.map { 2 * .pi / $0 } ?? spring.frequency
        )
        animation.keyPath = keyPath
        animation.beginTime = startTime
        animation.duration = response == nil ? duration : animation.settlingDuration
        return animation
    }

    func makeCloseReveal() -> CAKeyframeAnimation? {
        guard target == 0, duration > 0 else { return nil }
        let revealStart = spring.settleTime(within: Self.closeRevealProgress, latest: duration)
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [Float(1), 1, 0]
        animation.keyTimes = [0, NSNumber(value: revealStart / duration), 1]
        animation.beginTime = startTime
        animation.duration = duration
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        return animation
    }

    static func rubberBand(_ raw: Double) -> Double {
        if raw < 0 { return -resist(-raw) }
        if raw > 1 { return 1 + resist(raw - 1) }
        return raw
    }

    static func rubberBandInverse(_ progress: Double) -> Double {
        if progress < 0 { return -unresist(-progress) }
        if progress > 1 { return 1 + unresist(progress - 1) }
        return progress
    }

    static func releaseTarget(progress: Double, velocity: Double) -> Double {
        if progress > 1 { return 1 }
        if progress < 0 { return 0 }
        if velocity >= flickVelocity { return 1 }
        if velocity <= -flickVelocity { return 0 }
        return progress + velocity * inertia >= 0.5 ? 1 : 0
    }

    static func compressedResponse(forReleaseVelocity velocity: Double) -> Double {
        response * (1 - responseCompression * tanh(abs(velocity) / flickVelocity))
    }

    private static func resist(_ excess: Double) -> Double {
        excess * rubberBandDimension * rubberBandCoefficient
            / (rubberBandDimension + rubberBandCoefficient * excess)
    }

    private static func unresist(_ stretch: Double) -> Double {
        let bounded = min(stretch, rubberBandDimension - 1e-9)
        return bounded * rubberBandDimension / (rubberBandCoefficient * (rubberBandDimension - bounded))
    }

    private struct CriticalSpring {
        let displacement: Double
        let initialVelocity: Double
        let frequency: Double

        private var coefficient: Double {
            frequency * displacement + initialVelocity
        }

        func offset(at elapsed: CFTimeInterval) -> Double {
            exp(-frequency * elapsed) * (displacement + coefficient * elapsed)
        }

        func velocity(at elapsed: CFTimeInterval) -> Double {
            exp(-frequency * elapsed) * (initialVelocity - frequency * coefficient * elapsed)
        }

        func settleTime(within offsetLimit: Double, latest: CFTimeInterval) -> CFTimeInterval {
            var time = latest
            while time > 0, abs(offset(at: time)) <= offsetLimit {
                time -= OverviewNativeTransition.settleTimeResolution
            }
            return time <= 0 ? 0 : min(latest, time + OverviewNativeTransition.settleTimeResolution)
        }
    }

    private static func makeSpring(initialVelocity: Double, frequency: Double) -> CASpringAnimation {
        let animation = CASpringAnimation()
        animation.mass = 1
        animation.stiffness = frequency * frequency
        animation.damping = 2 * frequency
        animation.initialVelocity = initialVelocity
        return animation
    }
}
