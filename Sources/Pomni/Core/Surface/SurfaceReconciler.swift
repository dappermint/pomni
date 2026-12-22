// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import PomniLayerCorners
import ScreenCaptureKit

@MainActor
final class SurfaceReconciler {
    typealias TabRailApply = @MainActor (WMController, [TabRailInfo], Bool) -> Void
    typealias NativeFullscreenPlaceholderApply = @MainActor (
        WMController,
        [NativeFullscreenPlaceholderUpdate],
        Bool
    ) -> Void

    weak var controller: WMController?
    private(set) var reconcileScheduled = false
    private(set) var forceOrderingOnNextReconcile = false
    private(set) var pendingReconcileScope: ReconcileScope?
    var overlayOrderCheckTask: Task<Void, Never>?
    var pendingOverlaySelection: WindowToken?
    private let applyTabRails: TabRailApply
    private let applyNativeFullscreenPlaceholders: NativeFullscreenPlaceholderApply
    let overlaysBelow: @MainActor (CGWindowID, CGWindowID?) -> Bool?
    let nativeFullscreenState = NativeFullscreenSurfaceState()
    private(set) var appliedScene = DesiredSurfaceScene.empty

    init(
        controller: WMController,
        applyTabRails: @escaping TabRailApply = { controller, infos, forceOrdering in
            controller.tabRailManager.updateRails(
                infos, forceOrdering: forceOrdering, style: controller.tabRailStyle
            )
        },
        applyNativeFullscreenPlaceholders: @escaping NativeFullscreenPlaceholderApply = {
            controller,
            placeholders,
            forceOrdering in
            controller.nativeFullscreenPlaceholderManager.apply(
                placeholders,
                forceOrdering: forceOrdering
            )
        },
        overlaysBelow: @escaping @MainActor (CGWindowID, CGWindowID?) -> Bool? =
            SurfaceReconciler.liveOverlaysBelow
    ) {
        self.controller = controller
        self.applyTabRails = applyTabRails
        self.applyNativeFullscreenPlaceholders = applyNativeFullscreenPlaceholders
        self.overlaysBelow = overlaysBelow
    }

    fileprivate func scheduleReconcile(_ scope: ReconcileScope) {
        let pending = pendingReconcileScope ?? scope
        pendingReconcileScope = pending.coalesced(with: scope)
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        let mainRunLoop = CFRunLoopGetMain()
        CFRunLoopPerformBlock(mainRunLoop, CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                self.flushScheduledReconcile()
            }
        }
        CFRunLoopWakeUp(mainRunLoop)
    }

    func noteRestackOccurred() {
        forceOrderingOnNextReconcile = true
        noteWorldChanged()
    }

    func reconcileWorkspacePresentationNow() {
        if pendingReconcileScope == .barsOnly { pendingReconcileScope = .fullScene }
        reconcileNow()
    }

    func reconcileNow() {
        let scope = pendingReconcileScope ?? .fullScene
        let forceOrdering = forceOrderingOnNextReconcile
        reconcileScheduled = false
        forceOrderingOnNextReconcile = false
        pendingReconcileScope = nil
        switch scope {
        case .barsOnly:
            runBarsReconcile()
        case .fullScene:
            runFullReconcile(forceOrdering: forceOrdering)
        }
    }

    func applyAcceptedNativeFullscreenSlots(
        _ slots: [WindowToken: NativeFullscreenSlotProjection],
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID,
        displayContext: NativeFullscreenDisplayContext
    ) {
        guard let controller else { return }
        let update = NativeFullscreenSurfaceProjectionUpdate(
            slots: slots,
            workspaceId: workspaceId,
            displayId: displayId,
            displayContext: displayContext
        )
        guard nativeFullscreenState.accept(update, controller: controller) else { return }

        var needsManagerApply = false
        for index in appliedScene.placeholders.indices {
            let previous = appliedScene.placeholders[index]
            guard previous.workspaceId == workspaceId,
                  let descriptor = nativeFullscreenState.descriptor(for: previous.originalToken)
            else { continue }

            let resolution = nativeFullscreenState.resolvedNativeFullscreenPlaceholder(
                descriptor,
                previous: previous,
                controller: controller
            )
            let next = resolution.update
            guard next != previous else { continue }

            appliedScene.placeholders[index] = next
            if previous.originalToken == next.originalToken,
               previous.currentToken == next.currentToken,
               previous.workspaceId == next.workspaceId,
               previous.selected == next.selected,
               previous.visible == next.visible
            {
                controller.nativeFullscreenPlaceholderManager.moveForAnimation(next)
            } else {
                needsManagerApply = true
            }
        }

        if needsManagerApply {
            controller.nativeFullscreenPlaceholderManager.apply(appliedScene.placeholders)
        }
    }

    func applyAcceptedTabRailGeometry(
        _ commands: [TabRailGeometryCommand],
        workspaceId: WorkspaceDescriptor.ID,
        displayId: CGDirectDisplayID
    ) {
        guard !commands.isEmpty,
              let controller,
              controller.hasStartedServices,
              let monitor = controller.workspaceManager.monitor(for: workspaceId),
              monitor.displayId == displayId,
              controller.workspaceManager.activeWorkspaceOrFirst(on: monitor.id)?.id == workspaceId
        else {
            return
        }
        controller.tabRailManager.applyAnimationGeometry(commands, in: workspaceId)
    }

    private func flushScheduledReconcile() {
        guard reconcileScheduled else { return }
        reconcileNow()
    }
}

extension SurfaceReconciler {
    private func runFullReconcile(forceOrdering: Bool) {
        guard let controller else { return }
        let world = WorldView(controller: controller)
        nativeFullscreenState.prepareForReconcile(
            servicesStarted: world.hasStartedServices,
            workspaceManager: controller.workspaceManager
        )
        var desired = SurfaceDerivation.derive(world: world)
        nativeFullscreenState.replaceDescriptors(desired.placeholders)
        desired.placeholders = desired.placeholders.map { descriptor in
            let previous = appliedScene.placeholders.first {
                $0.originalToken == descriptor.originalToken
            }
            let resolution = nativeFullscreenState.resolvedNativeFullscreenPlaceholder(
                descriptor,
                previous: previous,
                controller: controller
            )
            let resolved = resolution.update
            if resolved != previous {
            }
            return resolved
        }
        applyFull(desired, on: controller, forceOrdering: forceOrdering)
    }

    private func applyFull(
        _ desired: DesiredSurfaceScene,
        on controller: WMController,
        forceOrdering: Bool
    ) {
        controller.workspaceBarManager.apply(desired.bars)
        controller.publishWorkspaceDataChanges(from: appliedScene, to: desired)
        if desired.tabRails != appliedScene.tabRails || desired.tabRailStyle != appliedScene
            .tabRailStyle || forceOrdering
        {
            applyTabRails(controller, desired.tabRails, forceOrdering)
        }
        if desired.placeholders != appliedScene.placeholders || forceOrdering {
            applyNativeFullscreenPlaceholders(controller, desired.placeholders, forceOrdering)
        }
        appliedScene = desired
    }
}

extension SurfaceReconciler {
    func noteWorldChanged() {
        scheduleReconcile(.fullScene)
    }

    fileprivate func runBarsReconcile() {
        guard let controller else { return }
        let world = WorldView(controller: controller)
        let bars = world.hasStartedServices ? world.barSurfaces() : []
        controller.workspaceBarManager.apply(bars)
        controller.publishWorkspaceBarDataChanges(from: appliedScene.bars, to: bars)
        appliedScene.bars = bars
    }
}

extension SurfaceReconciler {
    func cleanup() {
        overlayOrderCheckTask?.cancel()
        overlayOrderCheckTask = nil
        pendingOverlaySelection = nil
        reconcileScheduled = false
        forceOrderingOnNextReconcile = false
        pendingReconcileScope = nil
        nativeFullscreenState.cleanup()
        appliedScene = .empty
    }

    func noteInvalidation(_ scope: SessionSurfaceInvalidationScope) {
        switch scope {
        case .full:
            noteWorldChanged()
        case .bars:
            scheduleReconcile(.barsOnly)
        case .layoutEdge:
            noteLayoutEdgeChanged(refreshBadges: true)
        }
    }

    func noteLayoutEdgeChanged(refreshBadges _: Bool) {
        let needsFullScene = !appliedScene.tabRails.isEmpty || controller?.hasNiriColumnSummaryConsumers == true
        if needsFullScene {
            scheduleReconcile(.fullScene)
        }
    }
}

extension SurfaceReconciler {
    static func liveOverlaysBelow(_ target: CGWindowID, rail: CGWindowID?) -> Bool? {
        guard let rail, let windows = pomni_copy_window_ids_below(target) else { return nil }
        for index in 0 ..< CFArrayGetCount(windows) {
            guard let id = UInt32(exactly: UInt(bitPattern: CFArrayGetValueAtIndex(windows, index))) else { continue }
            if id == rail { return true }
        }
        return false
    }

    func noteTabSelection(_ token: WindowToken) {
        guard controller?.settings.tabRailModeUntracked == .overlay else { return }
        overlayOrderCheckTask?.cancel()
        overlayOrderCheckTask = nil
        pendingOverlaySelection = token
        checkSelectedTabWhenFocused()
    }

    func checkSelectedTabWhenFocused() {
        guard let token = pendingOverlaySelection,
              controller?.workspaceManager.nativeManagedFocusToken == token else { return }
        pendingOverlaySelection = nil
        scheduleOverlayOrderCheck(for: token)
    }

    func recheckOverlayOrderingAfterMouseUp(at location: CGPoint, in controller: WMController) {
        guard let token = controller.workspaceManager.nativeManagedFocusToken,
              overlayRail(for: token, in: controller, at: location) != nil else { return }
        scheduleOverlayOrderCheck(for: token)
    }

    private func overlayRail(
        for token: WindowToken,
        in controller: WMController,
        at location: CGPoint? = nil
    ) -> TabRailWindow? {
        guard controller.settings.tabRailModeUntracked == .overlay else { return nil }
        return controller.tabRailManager.rail(orderedAbove: token.windowId, at: location)
    }

    private func scheduleOverlayOrderCheck(for token: WindowToken) {
        guard let target = CGWindowID(exactly: token.windowId) else { return }
        overlayOrderCheckTask?.cancel()
        overlayOrderCheckTask = Task { [weak self] in
            defer {
                if !Task.isCancelled { self?.overlayOrderCheckTask = nil }
            }
            for delay in [Duration.milliseconds(100), .milliseconds(400)] {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled,
                      let controller, controller.isEnabled, !controller.isLockScreenActive,
                      controller.workspaceManager.nativeManagedFocusToken == token
                else { return }
                checkOverlayOrdering(for: token, target: target, in: controller)
            }
        }
    }

    private func checkOverlayOrdering(
        for token: WindowToken,
        target: CGWindowID,
        in controller: WMController
    ) {
        guard let rail = overlayRail(for: token, in: controller),
              let railBelow = overlaysBelow(target, CGWindowID(exactly: rail.windowNumber)),
              railBelow
        else { return }
        rail.restoreOrdering()
    }
}

@MainActor
final class SurfaceCoordinator {
    static let shared = SurfaceCoordinator()

    private let scene: SurfaceScene

    init(scene: SurfaceScene = SurfaceScene()) {
        self.scene = scene
    }

    func register(
        window: NSWindow,
        id: String,
        policy: SurfacePolicy,
        regionProvider: (@MainActor () -> [CGRect])? = nil,
        frameProvider: (@MainActor () -> CGRect?)? = nil,
        visibilityProvider: (@MainActor () -> Bool)? = nil
    ) {
        scene.register(
            window: window,
            node: SurfaceScene.SurfaceNode(
                id: id,
                policy: policy,
                window: window,
                windowObjectIdentifier: ObjectIdentifier(window),
                windowNumber: window.windowNumber > 0 ? window.windowNumber : nil,
                frameProvider: frameProvider,
                visibilityProvider: visibilityProvider,
                regionProvider: regionProvider
            )
        )
    }

    func registerWindowNumber(
        id: String,
        windowNumber: Int,
        frameProvider: @escaping @MainActor () -> CGRect?,
        visibilityProvider: @escaping @MainActor () -> Bool,
        policy: SurfacePolicy
    ) {
        scene.registerWindowNumber(
            node: SurfaceScene.SurfaceNode(
                id: id,
                policy: policy,
                window: nil,
                windowObjectIdentifier: nil,
                windowNumber: windowNumber,
                frameProvider: frameProvider,
                visibilityProvider: visibilityProvider
            )
        )
    }

    @discardableResult
    func setManagedFocusRecoverySuppressed(_ suppressed: Bool, for window: NSWindow) -> Bool? {
        scene.setManagedFocusRecoverySuppressed(suppressed, for: window)
    }

    func unregister(window: NSWindow) {
        scene.unregister(window: window)
    }

    func unregister(id: String) {
        scene.unregister(id: id)
    }

    func contains(window: NSWindow?) -> Bool {
        scene.contains(window: window)
    }

    func contains(windowNumber: Int) -> Bool {
        scene.contains(windowNumber: windowNumber)
    }

    func containsInteractive(
        point: CGPoint, excluding kinds: [SurfaceKind] = [], excludingWindow: NSWindow? = nil
    ) -> Bool {
        scene.containsInteractive(point: point, excluding: kinds, excludingWindow: excludingWindow)
    }

    func containsGeometric(point: CGPoint) -> Bool {
        scene.containsGeometric(point: point)
    }

    func visibleSurfaceInfos() -> [SurfaceScene.VisibleSurfaceInfo] {
        scene.visibleSurfaceInfos()
    }

    var hasFrontmostSuppressingWindow: Bool {
        scene.hasFrontmostSuppressingWindow
    }

    var hasVisibleSuppressingWindow: Bool {
        scene.hasVisibleSuppressingWindow
    }

    func isCaptureEligible(windowNumber: Int) -> Bool {
        scene.isCaptureEligible(windowNumber: windowNumber)
    }

    func visibleSurfaceIDs(
        kind: SurfaceKind? = nil,
        capturePolicy: CapturePolicy? = nil,
        suppressesManagedFocusRecovery: Bool? = nil
    ) -> [String] {
        scene.visibleSurfaceIDs(
            kind: kind,
            capturePolicy: capturePolicy,
            suppressesManagedFocusRecovery: suppressesManagedFocusRecovery
        )
    }

    func visibleWindows(
        kind: SurfaceKind? = nil,
        capturePolicy: CapturePolicy? = nil,
        suppressesManagedFocusRecovery: Bool? = nil
    ) -> [NSWindow] {
        scene.visibleWindows(
            kind: kind,
            capturePolicy: capturePolicy,
            suppressesManagedFocusRecovery: suppressesManagedFocusRecovery
        )
    }

    func beginRuntimeCapture() {
        scene.beginRuntimeCapture()
    }

    func endRuntimeCapture() {
        scene.endRuntimeCapture()
    }

    func runtimeSnapshot() -> SurfaceSceneRuntimeSnapshot {
        scene.runtimeSnapshot()
    }
}

@MainActor
final class ScreenCapturePermissionMonitor {
    static let shared = ScreenCapturePermissionMonitor()

    private let preflight: @MainActor () -> Bool
    private let notificationCenter: NotificationCenter
    private var deactivationObserver: NotificationCenter.ObservationToken?
    private var granted: Bool?
    private var changeObservers: [UUID: @MainActor (Bool) -> Void] = [:]

    init(
        preflight: @escaping @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() },
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.preflight = preflight
        self.notificationCenter = notificationCenter
        deactivationObserver = notificationCenter.addObserver(
            for: NSWorkspace.DidDeactivateApplicationMessage.self
        ) { [weak self] message in
            self?.applicationDidDeactivate(bundleIdentifier: message.application.bundleIdentifier)
        }
    }

    isolated deinit {
        if let deactivationObserver { notificationCenter.removeObserver(deactivationObserver) }
    }

    var isGranted: Bool {
        granted ?? refresh()
    }

    @discardableResult
    func refresh() -> Bool {
        let value = { preflight() }()
        updateGranted(value)
        return value
    }

    func addChangeObserver(_ observer: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        changeObservers[id] = observer
        return id
    }

    func removeChangeObserver(_ id: UUID) {
        changeObservers.removeValue(forKey: id)
    }

    private func updateGranted(_ value: Bool) {
        let previous = granted
        granted = value
        guard let previous, previous != value else { return }
        for observer in changeObservers.values { observer(value) }
    }

    func applicationDidDeactivate(bundleIdentifier: String?) {
        guard bundleIdentifier == "com.apple.systempreferences" else { return }
        refresh()
    }

    func noteCaptureFailure(_ error: any Error) {
        guard (error as? SCStreamError)?.code == .userDeclined else { return }
        updateGranted(false)
    }
}
