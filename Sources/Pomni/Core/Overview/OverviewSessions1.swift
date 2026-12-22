// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import IOSurface
import QuartzCore

extension OverviewStructuralActions {
    enum DragMutationOutcome {
        case changed(StructuralMutation)
        case placedFloating(StructuralMutation, CGRect)
        case awaitingAdmission(StructuralMutation, OverviewDragTarget)
        case unchanged
    }

    struct DragSession {
        let handle: WindowHandle
        let windowId: Int
        let workspaceId: WorkspaceDescriptor.ID
        let monitorId: Monitor.ID
        let startPoint: CGPoint
    }
}

extension OverviewStructuralActions {
    func performDragAction(session: DragSession, target: OverviewDragTarget) -> DragMutationOutcome {
        guard let wmController,
              let entry = windowFacts.visibleManagedEntry(for: session.handle),
              entry.workspaceId == session.workspaceId,
              windowFacts.isStructurallyMutable(entry)
        else {
            return .unchanged
        }

        switch target {
        case let .floatingPlacement(destination, frame, _):
            guard entry.mode == .floating, frame.size.hasFinitePositiveDimensions(),
                  frame.origin.x.isFinite, frame.origin.y.isFinite
            else { return .unchanged }
            return placeFloatingWindow(session: session, destination: destination, frame: frame)

        case let .newWorkspace(monitorId):
            guard let workspace = wmController.workspaceNavigationHandler.createOverviewWorkspace(on: monitorId) else {
                return .unchanged
            }
            let outcome = performDragAction(session: session, target: .workspaceMove(workspaceId: workspace.id))
            if case .unchanged = outcome { wmController.workspaceManager.removeWorkspaces([workspace.id]) }
            return outcome

        case let .workspaceMove(targetWsId):
            guard targetWsId != session.workspaceId else { return .unchanged }
            guard case let .changed(mutation) = wmController.workspaceNavigationHandler.moveWindow(
                handle: session.handle,
                toWorkspaceId: targetWsId
            ) else { return .unchanged }
            return .changed(mutation)

        case let .niriWindowInsert(targetWsId, targetHandle, position):
            return insertWindow(
                session: session,
                target: target,
                targetWsId: targetWsId,
                targetHandle: targetHandle,
                position: position
            )

        case let .niriColumnInsert(targetWsId, insertIndex):
            return insertColumn(session: session, target: target, targetWsId: targetWsId, insertIndex: insertIndex)
        }
    }

    private func placeFloatingWindow(
        session: DragSession,
        destination: OverviewFloatingDestination,
        frame: CGRect
    ) -> DragMutationOutcome {
        guard let wmController else { return .unchanged }
        switch destination {
        case let .newWorkspace(monitorId):
            guard let workspace = wmController.workspaceNavigationHandler.createOverviewWorkspace(on: monitorId) else {
                return .unchanged
            }
            let outcome = placeFloatingWindow(session: session, destination: .workspace(workspace.id), frame: frame)
            if case .unchanged = outcome { wmController.workspaceManager.removeWorkspaces([workspace.id]) }
            return outcome
        case let .workspace(workspaceId):
            guard wmController.workspaceManager.descriptor(for: workspaceId) != nil,
                  let monitor = wmController.workspaceManager.monitorForWorkspace(workspaceId)
            else { return .unchanged }
            let mutation: StructuralMutation
            if workspaceId == session.workspaceId {
                mutation = StructuralMutation(
                    sourceWorkspaceId: session.workspaceId,
                    destinationWorkspaceId: workspaceId,
                    selectedHandle: session.handle,
                    scrollWorkspaceId: nil
                )
            } else {
                guard case let .changed(transfer) = wmController.workspaceNavigationHandler.moveWindow(
                    handle: session.handle,
                    toWorkspaceId: workspaceId
                ) else { return .unchanged }
                mutation = transfer
            }
            return .placedFloating(mutation, FloatingFrameGeometry.clamped(frame, in: monitor.visibleFrame))
        }
    }

    private func insertWindow(
        session: DragSession,
        target: OverviewDragTarget,
        targetWsId: WorkspaceDescriptor.ID,
        targetHandle: WindowHandle,
        position: InsertPosition
    ) -> DragMutationOutcome {
        guard let wmController else { return .unchanged }
        guard windowFacts.isNiriLayout(workspaceId: targetWsId),
              let targetEntry = windowFacts.visibleManagedEntry(for: targetHandle),
              windowFacts.isStructurallyMutable(targetEntry)
        else {
            return .unchanged
        }
        var transferMutation: StructuralMutation?
        if targetWsId != session.workspaceId {
            guard case let .changed(mutation) = wmController.workspaceNavigationHandler.moveWindow(
                handle: session.handle,
                toWorkspaceId: targetWsId
            ) else { return .unchanged }
            transferMutation = mutation
            if !windowFacts.isNiriLayout(workspaceId: session.workspaceId) {
                return .awaitingAdmission(mutation, target)
            }
        }
        let niriPosition = NiriMemberOrder.storageInsertPosition(for: position)
        guard wmController.niriLayoutHandler.insertWindow(
            handle: session.handle,
            targetHandle: targetHandle,
            position: niriPosition,
            in: targetWsId,
            source: .mouse
        ) else {
            return transferMutation.map(DragMutationOutcome.changed) ?? .unchanged
        }
        return .changed(insertionMutation(session: session, destination: targetWsId))
    }

    private func insertColumn(
        session: DragSession,
        target: OverviewDragTarget,
        targetWsId: WorkspaceDescriptor.ID,
        insertIndex: Int
    ) -> DragMutationOutcome {
        guard let wmController else { return .unchanged }
        guard windowFacts.isNiriLayout(workspaceId: targetWsId) else { return .unchanged }
        let shouldInheritSizing = targetWsId != session.workspaceId
            && windowFacts.isNiriLayout(workspaceId: session.workspaceId)
        let sizingPolicy: NiriLayoutEngine.NewContainerSizingPolicy = shouldInheritSizing
            ? .inheritSource
            : .workspaceDefault
        var transferMutation: StructuralMutation?
        if targetWsId != session.workspaceId {
            guard case let .changed(mutation) = wmController.workspaceNavigationHandler.moveWindow(
                handle: session.handle,
                toWorkspaceId: targetWsId
            ) else { return .unchanged }
            transferMutation = mutation
            if !windowFacts.isNiriLayout(workspaceId: session.workspaceId) {
                return .awaitingAdmission(mutation, target)
            }
        }
        guard wmController.niriLayoutHandler.insertWindowInNewColumn(
            handle: session.handle,
            insertIndex: insertIndex,
            in: targetWsId,
            sizingPolicy: sizingPolicy,
            source: .mouse
        ) else {
            return transferMutation.map(DragMutationOutcome.changed) ?? .unchanged
        }
        return .changed(insertionMutation(session: session, destination: targetWsId))
    }

    private func insertionMutation(session: DragSession, destination: WorkspaceDescriptor.ID) -> StructuralMutation {
        StructuralMutation(
            sourceWorkspaceId: session.workspaceId,
            destinationWorkspaceId: destination,
            selectedHandle: session.handle,
            scrollWorkspaceId: destination
        )
    }

    func placeAdmittedWindow(_ handle: WindowHandle, target: OverviewDragTarget) -> Bool {
        guard let wmController else { return false }
        switch target {
        case let .niriWindowInsert(workspaceId, targetHandle, position):
            guard windowFacts.visibleManagedEntry(for: targetHandle) != nil else { return false }
            return wmController.niriLayoutHandler.insertWindow(
                handle: handle,
                targetHandle: targetHandle,
                position: NiriMemberOrder.storageInsertPosition(for: position),
                in: workspaceId,
                source: .mouse
            )
        case let .niriColumnInsert(workspaceId, insertIndex):
            let admittedColumnIndex = wmController.niriEngine
                .flatMap { engine in
                    engine.findNode(for: handle, in: workspaceId)
                        .flatMap { engine.findColumn(containing: $0, in: workspaceId) }
                        .flatMap { column in
                            column.windowNodes.count == 1
                                ? engine.columnIndex(of: column, in: workspaceId)
                                : nil
                        }
                }
            return wmController.niriLayoutHandler.insertWindowInNewColumn(
                handle: handle,
                insertIndex: Self.deferredColumnInsertIndex(
                    requestedIndex: insertIndex,
                    admittedColumnIndex: admittedColumnIndex
                ),
                in: workspaceId,
                sizingPolicy: .workspaceDefault,
                source: .mouse
            )
        case .floatingPlacement,
             .workspaceMove,
             .newWorkspace:
            return false
        }
    }

    static func deferredColumnInsertIndex(
        requestedIndex: Int,
        admittedColumnIndex: Int?
    ) -> Int {
        if let admittedColumnIndex, admittedColumnIndex < requestedIndex {
            return requestedIndex + 1
        }
        return requestedIndex
    }
}

@MainActor
final class OverviewDragGhost: NSPanel {
    let thumbnail = CALayer()
    private let root = CALayer()
    private let feedback = CATextLayer()
    private let thumbnailFrame: CGRect
    private let ownedWindowRegistry: OwnedWindowRegistry
    private var surfaceId: String?
    private(set) var preview: OverviewPreviewFrame?

    init(originalFrame: CGRect, ownedWindowRegistry: OwnedWindowRegistry) {
        self.ownedWindowRegistry = ownedWindowRegistry
        let size = CGSize(width: max(240, originalFrame.width * 0.5), height: originalFrame.height * 0.5 + 32)
        thumbnailFrame = CGRect(x: 0, y: 32, width: size.width, height: size.height - 32)
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        ignoresMouseEvents = true
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 1
        configureLayers(size: size)

        let surfaceId = "overview-drag-ghost-\(ObjectIdentifier(self).hashValue)"
        self.surfaceId = surfaceId
        ownedWindowRegistry.register(
            self,
            surfaceId: surfaceId,
            policy: SurfacePolicy(
                kind: .dragGhost,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
    }

    private func configureLayers(size: CGSize) {
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer = root
        contentView = view
        root.frame = view.bounds
        root.backgroundColor = OverviewRenderStyle.Colors.windowBackground
        root.cornerRadius = OverviewRenderStyle.Metrics.windowCornerRadius
        root.masksToBounds = true
        thumbnail.contentsGravity = .resize
        thumbnail.frame = thumbnailFrame
        thumbnail.opacity = 0.5
        root.addSublayer(thumbnail)
        feedback.frame = CGRect(x: 10, y: 7, width: size.width - 20, height: 19)
        feedback.contentsScale = backingScaleFactor
        feedback.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        feedback.fontSize = 13
        feedback.alignmentMode = .center
        feedback.truncationMode = .end
        root.addSublayer(feedback)
    }

    isolated deinit {
        destroy()
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    func updatePreview(_ frame: OverviewPreviewFrame?) {
        guard surfaceId != nil, preview !== frame else { return }
        let previous = preview
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
        preview = frame
        thumbnail.contents = frame?.surface
        thumbnail.contentsRect = frame?.contentsRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let contentSize = frame.map {
            CGSize(
                width: CGFloat($0.surface.width) * $0.contentsRect.width,
                height: CGFloat($0.surface.height) * $0.contentsRect.height
            )
        } ?? .zero
        thumbnail.frame = OverviewRenderGeometry.aspectFitRect(contentSize: contentSize, in: thumbnailFrame)
        CATransaction.commit()
    }

    func updateFeedback(_ text: String, isValid: Bool) {
        guard feedback.string as? String != text else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        feedback.string = text
        feedback.foregroundColor = isValid
            ? OverviewRenderStyle.Colors.textWhite
            : NSColor.systemRed.cgColor
        CATransaction.commit()
    }

    func moveTo(cursorLocation: CGPoint) {
        guard surfaceId != nil else { return }
        var target = CGRect(origin: CGPoint(
            x: cursorLocation.x + 10,
            y: cursorLocation.y - frame.height - 10
        ), size: frame.size)
        if let screen = NSScreen.screen(containing: cursorLocation) {
            target = FloatingFrameGeometry.clamped(target, in: screen.frame)
        }
        setFrameOrigin(target.origin)
    }

    func showAt(cursorLocation: CGPoint) {
        guard surfaceId != nil else { return }
        moveTo(cursorLocation: cursorLocation)
        orderFrontRegardless()
    }

    func destroy() {
        guard let surfaceId else { return }
        updatePreview(nil)
        self.surfaceId = nil
        ownedWindowRegistry.unregister(surfaceId: surfaceId)
        orderOut(nil)
        close()
    }
}

@MainActor
final class OverviewDragAutoScroll: NSObject {
    private var link: CADisplayLink?
    private(set) var monitorId: Monitor.ID?
    var pointer: CGPoint = .zero
    var velocity: CGFloat = 0
    var horizontalVelocity: CGFloat = 0
    var stripWorkspaceId: WorkspaceDescriptor.ID?
    var onTick: ((Monitor.ID, CGFloat) -> Void)?
    var onStripTick: ((Monitor.ID, WorkspaceDescriptor.ID, CGFloat) -> Void)?

    func update(
        monitorId: Monitor.ID,
        pointer: CGPoint,
        velocity: CGFloat,
        horizontalVelocity: CGFloat = 0,
        stripWorkspaceId: WorkspaceDescriptor.ID? = nil
    ) {
        self.pointer = pointer
        guard velocity != 0 || horizontalVelocity != 0 else {
            stop()
            return
        }
        if self.monitorId != monitorId || link == nil {
            stop()
            guard let screen = NSScreen.screens.first(where: { $0.displayId == monitorId.displayId }) else { return }
            let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            self.monitorId = monitorId
        }
        self.velocity = velocity
        self.horizontalVelocity = horizontalVelocity
        self.stripWorkspaceId = stripWorkspaceId
    }

    func stop() {
        link?.invalidate()
        link = nil
        monitorId = nil
        velocity = 0
        horizontalVelocity = 0
        stripWorkspaceId = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        advance(by: link.targetTimestamp - link.timestamp)
    }

    func advance(by duration: CFTimeInterval) {
        guard let monitorId, velocity != 0 || horizontalVelocity != 0 else { return }
        if velocity != 0 {
            onTick?(monitorId, velocity * CGFloat(duration))
        }
        if let stripWorkspaceId, horizontalVelocity != 0 {
            onStripTick?(monitorId, stripWorkspaceId, horizontalVelocity * CGFloat(duration))
        }
    }
}

@MainActor
final class OverviewDragSession {
    private weak var overview: OverviewController?
    private let projection: OverviewViewportProjection
    private let overviewSnapshot: OverviewSnapshot
    private let windowSession: OverviewWindowSession
    private let structuralActions: OverviewStructuralActions
    private let mutationSession: OverviewMutationSession
    private var dragSession: OverviewStructuralActions.DragSession?
    let autoScroll = OverviewDragAutoScroll()

    private var state: OverviewState {
        overview?.state ?? .closed
    }

    private var windowFacts: OverviewWindowFacts {
        structuralActions.windowFacts
    }

    var isActive: Bool {
        dragSession != nil
    }

    var draggedHandle: WindowHandle? {
        dragSession?.handle
    }

    init(
        projection: OverviewViewportProjection,
        snapshot: OverviewSnapshot,
        windowSession: OverviewWindowSession,
        structuralActions: OverviewStructuralActions,
        mutationSession: OverviewMutationSession
    ) {
        self.projection = projection
        overviewSnapshot = snapshot
        self.windowSession = windowSession
        self.structuralActions = structuralActions
        self.mutationSession = mutationSession
    }

    func connect(overview: OverviewController) {
        self.overview = overview
        autoScroll.onTick = { [weak self] monitorId, delta in
            self?.autoScrollStep(on: monitorId, by: delta)
        }
        autoScroll.onStripTick = { [weak self] monitorId, workspaceId, delta in
            self?.autoScrollStripStep(on: monitorId, workspaceId: workspaceId, by: delta)
        }
    }

    func reset() {
        autoScroll.stop()
        dragSession = nil
        windowSession.endDragPreview()
        NSCursor.arrow.set()
    }

    private func autoScrollStep(on monitorId: Monitor.ID, by delta: CGFloat) {
        guard dragSession != nil, case .open = state,
              let before = projection.layoutsByMonitor[monitorId]?.scrollOffset
        else {
            autoScroll.stop()
            return
        }
        projection.adjustScrollOffset(by: delta, on: monitorId)
        guard projection.layoutsByMonitor[monitorId]?.scrollOffset != before else {
            autoScroll.velocity = 0
            if autoScroll.horizontalVelocity == 0 {
                autoScroll.stop()
            }
            return
        }
        updateAutoScrollDragResolution(on: monitorId)
    }

    private func autoScrollStripStep(
        on monitorId: Monitor.ID,
        workspaceId: WorkspaceDescriptor.ID,
        by delta: CGFloat
    ) {
        guard dragSession != nil, case .open = state else {
            autoScroll.stop()
            return
        }
        let panned = projection.panStrip(workspaceId, by: -delta, on: monitorId, dragging: true)
        guard panned else {
            autoScroll.horizontalVelocity = 0
            if autoScroll.velocity == 0 {
                autoScroll.stop()
            }
            return
        }
        updateAutoScrollDragResolution(on: monitorId)
    }

    private func updateAutoScrollDragResolution(on monitorId: Monitor.ID) {
        let stripScroll = stripAutoScrollParameters(at: autoScroll.pointer, on: monitorId)
        autoScroll.horizontalVelocity = stripScroll.velocity
        autoScroll.stripWorkspaceId = stripScroll.workspaceId
        let resolution = resolveDragTarget(at: autoScroll.pointer, on: monitorId)
        projection.setDragTarget(resolution.target, for: monitorId)
        updateFeedback(resolution)
        updateWindowDisplays()
    }

    private func updateWindowDisplays() {
        windowSession.updateWindowDisplays(state: state, update: .immediate)
    }

    func beginDrag(on monitorId: Monitor.ID, handle: WindowHandle, startPoint: CGPoint) {
        guard case .open = state,
              !mutationSession.isTransferring
        else {
            return
        }
        guard let entry = windowFacts.visibleManagedEntry(for: handle),
              windowFacts.isStructurallyMutable(entry)
        else { return }

        projection.activeInteractionMonitorId = monitorId
        dragSession = OverviewStructuralActions.DragSession(
            handle: handle,
            windowId: entry.windowId,
            workspaceId: entry.workspaceId,
            monitorId: monitorId,
            startPoint: startPoint
        )

        if let frame = overviewSnapshot.windows[handle]?.frame {
            windowSession.beginDragPreview(
                for: handle,
                originalFrame: frame,
                cursorLocation: projection.globalPoint(from: startPoint, on: monitorId)
            )
        }
        updateDrag(on: monitorId, at: startPoint)
    }

    private func stripAutoScrollParameters(
        at point: CGPoint,
        on monitorId: Monitor.ID
    ) -> (velocity: CGFloat, workspaceId: WorkspaceDescriptor.ID?) {
        guard let layout = projection.layoutsByMonitor[monitorId],
              let stripSection = layout.workspaceSection(at: point),
              !stripSection.ribbonFrame.isEmpty
        else { return (0, nil) }
        let velocity = OverviewLayoutCalculator.dragStripAutoScrollVelocity(
            pointer: CGPoint(x: point.x, y: point.y + layout.scrollOffset),
            stripFrame: stripSection.ribbonFrame,
            orientation: stripSection.orientation
        )
        return (velocity, stripSection.workspaceId)
    }

    func updateDrag(on originMonitorId: Monitor.ID, at originPoint: CGPoint) {
        guard case .open = state else {
            cancelDrag()
            return
        }
        guard dragSession != nil else { return }
        let (monitorId, point) = projection.pointerLocation(from: originPoint, on: originMonitorId)
        let previousMonitorId = projection.activeInteractionMonitorId
        projection.activeInteractionMonitorId = monitorId
        windowSession.updateDragPreviewPosition(cursorLocation: projection.globalPoint(from: point, on: monitorId))

        let resolution = resolveDragTarget(at: point, on: monitorId)
        updateFeedback(resolution)
        let currentTarget = projection.layoutsByMonitor[monitorId]?.dragTarget
        if previousMonitorId != monitorId || resolution.target != currentTarget {
            projection.setDragTarget(resolution.target, for: monitorId)
            updateWindowDisplays()
        }
        let stripScroll = stripAutoScrollParameters(at: point, on: monitorId)
        autoScroll.update(
            monitorId: monitorId,
            pointer: point,
            velocity: OverviewLayoutCalculator.dragAutoScrollVelocity(
                pointerY: point.y,
                viewportFrame: projection.viewportFrame(for: monitorId),
                scale: projection.layoutsByMonitor[monitorId]?.scale ?? 1
            ),
            horizontalVelocity: stripScroll.velocity,
            stripWorkspaceId: stripScroll.workspaceId
        )
    }

    func endDrag(on originMonitorId: Monitor.ID, at originPoint: CGPoint) {
        guard case .open = state else {
            cancelDrag()
            return
        }
        guard let session = dragSession else { return }
        autoScroll.stop()
        let (monitorId, point) = projection.pointerLocation(from: originPoint, on: originMonitorId)
        projection.activeInteractionMonitorId = monitorId
        windowSession.updateDragPreviewPosition(cursorLocation: projection.globalPoint(from: point, on: monitorId))

        let resolution = resolveDragTarget(at: point, on: monitorId)
        projection.clearDragTargets()
        dragSession = nil
        windowSession.endDragPreview()
        NSCursor.arrow.set()

        guard let target = resolution.target else {
            updateWindowDisplays()
            return
        }

        let outcome = structuralActions.performDragAction(
            session: session,
            target: target
        )
        switch outcome {
        case let .changed(mutation):
            mutationSession.completeStructuralMutation(mutation)
        case let .placedFloating(mutation, frame):
            mutationSession.completeStructuralMutation(mutation, floatingPlacement: frame)
        case let .awaitingAdmission(mutation, deferredTarget):
            mutationSession.completeDeferredDragMutation(mutation, target: deferredTarget)
        case .unchanged:
            updateWindowDisplays()
        }
    }

    func cancelDrag() {
        autoScroll.stop()
        projection.clearDragTargets()
        dragSession = nil
        windowSession.endDragPreview()
        NSCursor.arrow.set()
        updateWindowDisplays()
    }

    private func updateFeedback(_ resolution: OverviewDropResolution) {
        let isValid = resolution.target != nil
        windowSession.updateDragPreviewFeedback(resolution.label, isValid: isValid)
        (isValid ? NSCursor.closedHand : NSCursor.operationNotAllowed).set()
    }

    private func resolveDragTarget(at point: CGPoint, on monitorId: Monitor.ID) -> OverviewDropResolution {
        guard let session = dragSession,
              let entry = windowFacts.visibleManagedEntry(for: session.handle),
              entry.workspaceId == session.workspaceId,
              windowFacts.isStructurallyMutable(entry),
              let monitor = structuralActions.wmController?.workspaceManager.monitor(byId: monitorId),
              let layout = projection.layoutsByMonitor[monitorId]
        else { return .invalid }
        let floatingSize = entry.mode == .floating
            ? (windowFacts.floatingPreviewFrame(for: entry) ?? overviewSnapshot.windows[session.handle]?.frame)?.size
            : nil
        guard entry.mode != .floating || floatingSize != nil else { return .invalid }
        return layout.resolveDrop(
            at: point, draggedHandle: session.handle, sourceWorkspaceId: session.workspaceId,
            floatingSize: floatingSize, monitor: monitor
        )
    }
}

enum OverviewFloatingDestination: Equatable {
    case workspace(WorkspaceDescriptor.ID)
    case newWorkspace(Monitor.ID)
}

struct OverviewDropResolution: Equatable {
    let target: OverviewDragTarget?
    let label: String

    static var invalid: OverviewDropResolution {
        OverviewDropResolution(target: nil, label: "Can’t drop here")
    }
}

extension OverviewLayout {
    func resolveDrop(
        at point: CGPoint,
        draggedHandle: WindowHandle,
        sourceWorkspaceId: WorkspaceDescriptor.ID,
        floatingSize: CGSize?,
        monitor: Monitor
    ) -> OverviewDropResolution {
        guard viewportFrame.contains(point), point.y < searchBarFrame.minY else { return .invalid }
        if let floatingSize {
            return resolveFloatingDrop(at: point, size: floatingSize, monitor: monitor)
        }
        guard let target = resolveDragTarget(at: point, draggedHandle: draggedHandle) else { return .invalid }
        let label: String
        switch target {
        case .newWorkspace:
            label = "Create workspace on \(monitor.name)"
        case .niriColumnInsert:
            label = "New column"
        case let .niriWindowInsert(workspaceId, _, position):
            let vertical = workspaceSections.first { $0.workspaceId == workspaceId }?.orientation == .vertical
            if vertical {
                label = position == .before ? "Stack right" : "Stack left"
            } else {
                label = position == .before ? "Stack above" : "Stack below"
            }
        case let .workspaceMove(workspaceId):
            guard workspaceId != sourceWorkspaceId,
                  let section = workspaceSections.first(where: { $0.workspaceId == workspaceId })
            else { return .invalid }
            label = "Move to workspace \(section.name)"
        case .floatingPlacement:
            return .invalid
        }
        return OverviewDropResolution(target: target, label: label)
    }

    private func resolveFloatingDrop(at point: CGPoint, size: CGSize, monitor: Monitor) -> OverviewDropResolution {
        guard size.hasFinitePositiveDimensions() else { return .invalid }
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        let destination: OverviewFloatingDestination
        let visibleFrame: CGRect
        let label: String
        if let newWorkspaceTarget, newWorkspaceTarget.frame.contains(adjustedPoint) {
            destination = .newWorkspace(newWorkspaceTarget.monitorId)
            let scale = newWorkspaceTarget.frame.height / monitor.frame.height
            visibleFrame = CGRect(
                x: newWorkspaceTarget.frame.midX - monitor.frame.width * scale / 2,
                y: newWorkspaceTarget.frame.minY,
                width: monitor.frame.width * scale,
                height: newWorkspaceTarget.frame.height
            )
            label = "Create workspace on \(monitor.name)"
        } else if let section = workspaceSection(at: point), section.visibleFrame.contains(adjustedPoint) {
            destination = .workspace(section.workspaceId)
            visibleFrame = section.visibleFrame
            label = "Place floating window"
        } else {
            return .invalid
        }
        let scale = visibleFrame.width / monitor.frame.width
        guard scale.isFinite, scale > 0 else { return .invalid }
        let proposed = CGRect(
            x: monitor.frame.minX + (adjustedPoint.x - visibleFrame.minX) / scale - size.width / 2,
            y: monitor.frame.minY + (adjustedPoint.y - visibleFrame.minY) / scale - size.height / 2,
            width: size.width,
            height: size.height
        )
        let frame = FloatingFrameGeometry.clamped(proposed, in: monitor.visibleFrame)
        let previewFrame = CGRect(
            x: visibleFrame.minX + (frame.minX - monitor.frame.minX) * scale,
            y: visibleFrame.minY + (frame.minY - monitor.frame.minY) * scale,
            width: frame.width * scale,
            height: frame.height * scale
        ).intersection(visibleFrame)
        return OverviewDropResolution(
            target: .floatingPlacement(destination: destination, frame: frame, previewFrame: previewFrame),
            label: label
        )
    }
}

@MainActor
final class OverviewFocusSession {
    private weak var wmController: WMController?
    private weak var overview: OverviewController?
    private let environment: OverviewEnvironment
    private let projection: OverviewViewportProjection
    private let overviewSnapshot: OverviewSnapshot
    private var state: OverviewState {
        overview?.state ?? .closed
    }

    private enum PostCloseHandoff {
        case activateApplication(pid_t)
        case focusWindow(WindowHandle)
    }

    struct PostCloseHandoffValidity: Equatable {
        let intentIssuanceWatermark: IntentID
        let selectedManagedToken: WindowToken?
        let nativeFocusOwner: NativeFocusOwner
        let pendingFocusedToken: WindowToken?
    }

    var previousFrontmostApplicationPID: pid_t?
    var pendingDismissReason: OverviewController.OverviewDismissReason = .cancel
    var pendingFocusTargetWindow: WindowHandle?
    var pendingPostCloseHandoffValidity: PostCloseHandoffValidity?
    private var postCloseHandoffGeneration: UInt64 = 0

    init(
        wmController: WMController,
        environment: OverviewEnvironment,
        projection: OverviewViewportProjection,
        snapshot: OverviewSnapshot
    ) {
        self.wmController = wmController
        self.environment = environment
        self.projection = projection
        overviewSnapshot = snapshot
    }

    func connect(overview: OverviewController) {
        self.overview = overview
    }

    func completeCloseTransition(targetWindow: WindowHandle?, close: () -> Void) {
        let dismissReason = pendingDismissReason
        let previousFrontmostApplicationPID = previousFrontmostApplicationPID
        let requestedTargetWindow = pendingFocusTargetWindow ?? targetWindow
        let handoffValidity = pendingPostCloseHandoffValidity ?? currentPostCloseHandoffValidity()
        let resolvedTargetWindow = requestedTargetWindow.flatMap { handle in
            wmController?.workspaceManager.handle(for: handle.id) === handle ? handle : nil
        }
        let handoff: PostCloseHandoff?
        if dismissReason.shouldRestorePreviousApplication
            || dismissReason == .selection && resolvedTargetWindow == nil,
           let previousFrontmostApplicationPID
        {
            handoff = .activateApplication(previousFrontmostApplicationPID)
        } else if dismissReason == .selection,
                  let resolvedTargetWindow
        {
            handoff = .focusWindow(resolvedTargetWindow)
        } else {
            handoff = nil
        }
        let handoffGeneration = advancePostCloseHandoffGeneration()

        close()

        if let handoff, let handoffValidity {
            schedulePostCloseHandoff(
                handoff,
                validity: handoffValidity,
                generation: handoffGeneration
            )
        }
    }

    @discardableResult
    func advancePostCloseHandoffGeneration() -> UInt64 {
        postCloseHandoffGeneration &+= 1
        return postCloseHandoffGeneration
    }

    func currentPostCloseHandoffValidity() -> PostCloseHandoffValidity? {
        guard let wmController else { return nil }
        return PostCloseHandoffValidity(
            intentIssuanceWatermark: wmController.intentLedger.issuanceWatermark(),
            selectedManagedToken: wmController.workspaceManager.selectedManagedToken,
            nativeFocusOwner: wmController.workspaceManager.nativeFocusOwner,
            pendingFocusedToken: wmController.workspaceManager.pendingFocusedToken
        )
    }

    private func schedulePostCloseHandoff(
        _ handoff: PostCloseHandoff,
        validity: PostCloseHandoffValidity,
        generation: UInt64
    ) {
        guard let wmController else { return }
        environment.schedulePostCloseHandoff { [weak self, weak wmController] in
            guard let self,
                  let overview = self.overview,
                  let wmController,
                  self.postCloseHandoffGeneration == generation,
                  case .closed = self.state,
                  self.currentPostCloseHandoffValidity() == validity
            else {
                return
            }

            switch handoff {
            case let .activateApplication(pid):
                self.environment.activateApplication(pid)
            case let .focusWindow(handle):
                guard wmController.workspaceManager.handle(for: handle.id) === handle else { return }
                overview.focusTargetWindow(handle)
            }
        }
    }

    func capturePreviousFrontmostApplication() {
        guard let frontmostPID = environment.frontmostApplicationPID(),
              frontmostPID != environment.currentProcessID()
        else {
            previousFrontmostApplicationPID = nil
            return
        }

        previousFrontmostApplicationPID = frontmostPID
    }
}
