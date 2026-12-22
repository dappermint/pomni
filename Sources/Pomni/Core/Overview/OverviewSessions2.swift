// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import Foundation
import QuartzCore

@MainActor
final class OverviewInputHandler {
    enum KeyAction: Equatable {
        case cancel
        case activateSelection
        case closeSelection
        case navigate(Direction)
        case cycleSelection(forward: Bool)
        case cycleMonitor(forward: Bool)
        case editSearch
        case consume
    }

    struct KeyHandlingResult: Equatable {
        let action: KeyAction
        let shouldConsume: Bool
    }

    private enum KeyCode {
        static let escape = UInt16(kVK_Escape)
        static let returnKey = UInt16(kVK_Return)
        static let keypadEnter = UInt16(kVK_ANSI_KeypadEnter)
        static let leftArrow = UInt16(kVK_LeftArrow)
        static let rightArrow = UInt16(kVK_RightArrow)
        static let downArrow = UInt16(kVK_DownArrow)
        static let upArrow = UInt16(kVK_UpArrow)
        static let delete = UInt16(kVK_Delete)
    }

    private var gestureScrollGate = OverviewScrollInput.GestureScrollGate()
    private weak var controller: OverviewController?
    private let projection: OverviewViewportProjection
    private let windowSession: OverviewWindowSession
    private let overviewSnapshot: OverviewSnapshot
    var shortcuts = PresentationShortcuts.defaults
    private var state: OverviewState {
        controller?.state ?? .closed
    }

    var searchQuery: String {
        get { projection.searchQuery }
        set { projection.searchQuery = newValue }
    }

    init(
        projection: OverviewViewportProjection,
        windowSession: OverviewWindowSession,
        snapshot: OverviewSnapshot
    ) {
        self.projection = projection
        self.windowSession = windowSession
        overviewSnapshot = snapshot
    }

    func connect(controller: OverviewController) {
        self.controller = controller
    }

    private func updateWindowDisplays(update: OverviewLayoutUpdate = .preserve, on monitorId: Monitor.ID? = nil) {
        windowSession.updateWindowDisplays(state: state, update: update, on: monitorId)
    }

    func handleMagnification(_ event: NSEvent) -> Bool {
        guard let pinch = OverviewPinch(event, pointer: { controller?.wmController?.currentMouseLocation() })
        else { return false }
        return windowSession.magnify(pinch)
    }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let controller else { return false }
        guard controller.state.isOpen else { return false }
        guard !windowSession.isTabPickerOpen else { return false }

        let result = Self.keyHandlingResult(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            isRepeat: event.isARepeat,
            shortcuts: shortcuts
        )
        guard result.shouldConsume else { return false }

        switch controller.state {
        case .closed:
            return false
        case .closing:
            return true
        case .opening:
            switch result.action {
            case .cancel:
                cancel()
            case .activateSelection:
                dismissToSelection(animated: true)
            case .closeSelection,
                 .navigate,
                 .cycleSelection,
                 .cycleMonitor,
                 .editSearch,
                 .consume:
                break
            }
            return true
        case .open:
            break
        }

        if controller.hasActiveDragSession, result.action != .cancel { return true }
        if let view = windowSession.searchView,
           view.handleSearchKey(event, action: result.action) { return true }
        performAction(result.action, controller: controller)
        return true
    }

    private func performAction(_ action: KeyAction, controller: OverviewController) {
        switch action {
        case .cancel:
            cancel()
        case .activateSelection:
            activateSelectedWindow()
        case .closeSelection:
            closeSelectedWindow()
        case let .navigate(direction):
            navigateSelection(direction)
        case let .cycleSelection(forward):
            cycleSelection(forward: forward)
        case let .cycleMonitor(forward):
            cycleMonitor(forward: forward, controller: controller)
        case .editSearch,
             .consume:
            break
        }
    }

    private func cancel() {
        let cancelledPress = windowSession.cancelPointerInteraction()
        if controller?.hasActiveDragSession == true {
            controller?.drag.cancelDrag()
        } else if !cancelledPress {
            controller?.dismiss(reason: .cancel, animated: true)
        }
    }

    static func keyHandlingResult(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        charactersIgnoringModifiers: @autoclosure () -> String?,
        isRepeat: Bool = false,
        shortcuts: borrowing PresentationShortcuts = .defaults
    ) -> KeyHandlingResult {
        if let shortcut = shortcuts.overviewAction(keyCode: keyCode, modifiers: modifierFlags) {
            let action: KeyAction = switch shortcut {
            case .nextDisplay: isRepeat ? .consume : .cycleMonitor(forward: true)
            case .previousDisplay: isRepeat ? .consume : .cycleMonitor(forward: false)
            case .nextSelection: .cycleSelection(forward: true)
            case .previousSelection: .cycleSelection(forward: false)
            case .closeSelection: isRepeat ? .consume : .closeSelection
            }
            return .init(action: action, shouldConsume: true)
        }

        let relevantModifiers = modifierFlags.intersection([.shift, .command, .control, .option])
        switch keyCode {
        case KeyCode.escape:
            guard !isRepeat else { return .init(action: .consume, shouldConsume: true) }
            return .init(action: .cancel, shouldConsume: true)
        case KeyCode.returnKey,
             KeyCode.keypadEnter:
            guard relevantModifiers.isEmpty else { break }
            guard !isRepeat else { return .init(action: .consume, shouldConsume: true) }
            return .init(action: .activateSelection, shouldConsume: true)
        case KeyCode.leftArrow,
             KeyCode.rightArrow,
             KeyCode.downArrow,
             KeyCode.upArrow:
            guard relevantModifiers.isEmpty, let direction = navigationDirection(for: keyCode) else { break }
            return .init(action: .navigate(direction), shouldConsume: true)
        case KeyCode.delete:
            return .init(action: .editSearch, shouldConsume: true)
        default:
            break
        }

        if relevantModifiers.isDisjoint(with: [.command, .control]),
           let text = charactersIgnoringModifiers(), !text.isEmpty,
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0)
                   && !(0xF700 ... 0xF8FF).contains($0.value) })
        {
            return .init(action: .editSearch, shouldConsume: true)
        }

        return .init(action: .consume, shouldConsume: true)
    }

    private static func navigationDirection(for keyCode: UInt16) -> Direction? {
        switch keyCode {
        case KeyCode.leftArrow: .left
        case KeyCode.rightArrow: .right
        case KeyCode.downArrow: .down
        case KeyCode.upArrow: .up
        default: nil
        }
    }

    func beginGestureScrollSuppression() {
        gestureScrollGate.awaitingNewGesture = true
    }

    func reset() {
        gestureScrollGate = OverviewScrollInput.GestureScrollGate()
        searchQuery = ""
    }
}

extension OverviewInputHandler {
    func handleHotkeyInvocation(_ invocation: HotkeyInvocation) -> OverviewHotkeyDisposition {
        guard state.isOpen else { return .inactive }
        guard !windowSession.isTabPickerOpen else { return .blocked }
        if let trigger = invocation.trigger, let action = Self.physicalHotkeyAction(for: trigger) {
            guard !trigger.isRepeat else { return .handled }
            switch action {
            case .cancel:
                cancel()
            case .activateSelection:
                guard controller?.hasActiveDragSession == false else { return .handled }
                if case .opening = state {
                    dismissToSelection(animated: true)
                } else {
                    activateSelectedWindow()
                }
            }
            return .handled
        }
        return handleHotkeyCommand(invocation.command)
    }

    static func physicalHotkeyAction(for trigger: PhysicalHotkeyTrigger) -> OverviewPhysicalHotkeyAction? {
        let relevantModifiers = trigger.modifiers
            & UInt32(controlKey | optionKey | shiftKey | cmdKey)
        switch trigger.keyCode {
        case UInt32(kVK_Escape):
            return .cancel
        case UInt32(kVK_Return),
             UInt32(kVK_ANSI_KeypadEnter):
            return relevantModifiers == 0 ? .activateSelection : nil
        default:
            return nil
        }
    }

    func handleHotkeyCommand(_ command: HotkeyCommand) -> OverviewHotkeyDisposition {
        guard state.isOpen else { return .inactive }
        guard !windowSession.isTabPickerOpen else { return .blocked }

        switch command {
        case .presentation(.overview):
            controller?.toggle()
            return .handled
        case let .focus(direction):
            guard case .open = state, controller?.hasActiveDragSession == false else { return .handled }
            navigateSelection(direction)
            return .handled
        default:
            guard OverviewStructuralActions.isStructuralHotkey(command) else { return .blocked }
            guard case .open = state,
                  controller?.hasActiveDragSession == false,
                  controller?.canPerformStructuralHotkey == true
            else {
                return .handled
            }
            guard let selectedWindowHandle = projection.selectedWindowHandle else { return .handled }
            controller?.executeStructuralHotkey(command, selectedHandle: selectedWindowHandle)
            return .handled
        }
    }

    func selectTab(_ handle: WindowHandle, on monitorId: Monitor.ID) {
        guard case .open = state, controller?.hasActiveDragSession == false,
              projection.layoutsByMonitor[monitorId]?.window(for: handle)?.matchesSearch == true
        else { return }
        projection.activeInteractionMonitorId = monitorId
        projection.setSelectedWindowHandle(handle)
        projection.revealSelectedWindow(on: monitorId)
        updateWindowDisplays()
    }

    func panStrip(at point: CGPoint, by delta: CGFloat, on monitorId: Monitor.ID) {
        guard case .open = state, controller?.hasActiveDragSession == false,
              let section = projection.layoutsByMonitor[monitorId]?.ribbonSection(at: point)
        else { return }
        projection.panStrip(section.workspaceId, by: delta, on: monitorId)
        updateWindowDisplays(update: .immediate, on: monitorId)
    }

    func selectAndActivateWindow(_ handle: WindowHandle) {
        guard case .open = state else { return }
        projection.setSelectedWindowHandle(handle)
        controller?.dismiss(reason: .selection, targetWindow: handle, animated: true)
    }

    func updateSearchQuery(_ query: String) {
        searchQuery = query
        projection.rebuildProjectedLayouts(revealingSelection: false)
        updateWindowDisplays()
    }

    func navigateSelection(_ direction: Direction, on monitorId: Monitor.ID? = nil) {
        guard case .open = state else { return }
        let result = projection.performSelectionNavigation(on: monitorId) { layout, selection in
            OverviewNavigation.nextSelection(
                in: layout,
                from: selection,
                direction: direction,
                searching: !searchQuery.isEmpty
            )
        }
        if result.changed {
            updateWindowDisplays(
                update: result.revealed ? .viewport : .preserve,
                on: projection.activeInteractionMonitorId
            )
        }
    }

    func cycleSelection(forward: Bool, on monitorId: Monitor.ID? = nil) {
        guard case .open = state else { return }
        let result = projection.performSelectionNavigation(on: monitorId) { layout, selection in
            OverviewNavigation.cycledSelection(
                in: layout,
                from: selection,
                forward: forward,
                searching: !searchQuery.isEmpty
            )
        }
        if result.changed {
            updateWindowDisplays(
                update: result.revealed ? .viewport : .preserve,
                on: projection.activeInteractionMonitorId
            )
        }
    }

    private func cycleMonitor(forward: Bool, controller: OverviewController) {
        guard let manager = controller.wmController?.workspaceManager,
              let current = projection.activeInteractionMonitorId ?? manager.monitors.first?.id,
              let monitor = forward ? manager.nextMonitor(from: current) : manager.previousMonitor(from: current),
              let layout = projection.layoutsByMonitor[monitor.id]
        else { return }
        projection.activeInteractionMonitorId = monitor.id
        projection.selection = OverviewNavigation.firstSelection(in: layout, searching: !searchQuery.isEmpty)
        let revealed = projection.revealSelectedWindow(on: monitor.id)
        updateWindowDisplays(update: revealed ? .viewport : .preserve, on: monitor.id)
    }

    func activateSelectedWindow() {
        guard case .open = state, let selection = projection.selection else { return }
        switch selection {
        case let .window(handle): selectAndActivateWindow(handle)
        case let .workspace(id): controller?.activateWorkspace(id)
        case let .newWorkspace(id): controller?.createWorkspace(on: id)
        }
    }

    func selectionDismissal() -> (reason: OverviewController.OverviewDismissReason, targetWindow: WindowHandle?) {
        guard let selectedWindowHandle = projection.selectedWindowHandle,
              overviewSnapshot.windows[selectedWindowHandle] != nil
        else { return (.cancel, nil) }
        return (.selection, selectedWindowHandle)
    }

    func dismissToSelection(animated: Bool) {
        let dismissal = selectionDismissal()
        controller?.dismiss(reason: dismissal.reason, targetWindow: dismissal.targetWindow, animated: animated)
    }

    func closeSelectedWindow() {
        guard case .open = state, let selectedWindowHandle = projection.selectedWindowHandle else { return }
        controller?.closeWindow(selectedWindowHandle)
    }

    func adjustScrollOffset(by delta: CGFloat, on monitorId: Monitor.ID) {
        projection.adjustScrollOffset(by: delta, on: monitorId)
        updateWindowDisplays(update: .immediate, on: monitorId)
    }

    func handleScroll(_ event: OverviewScrollInput.Event, on monitorId: Monitor.ID) {
        let suppressed = gestureScrollGate.consumes(event, state: state)
        guard !suppressed else { return }
        let zoom = event.modifiers.contains([.option, .shift])
        let immediate = event.isPrecise || zoom
        if projection.handleScroll(event, on: monitorId) || immediate {
            updateWindowDisplays(update: immediate ? .immediate : .viewport, on: zoom ? nil : monitorId)
        }
    }

    func pageStrip(_ pill: OverviewOverflowPill, on monitorId: Monitor.ID) {
        guard case .open = state else { return }
        if projection.pageStrip(pill, on: monitorId) {
            updateWindowDisplays(update: .viewport, on: monitorId)
        }
    }
}

@MainActor
final class OverviewInputSession {
    private let environment: OverviewEnvironment
    private weak var wmController: WMController?
    private var reservesKeyboard = false
    private var localEventMonitor: Any?
    private var applicationDidResignObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var inputHandler: OverviewInputHandler?
    private var onResignActive: (() -> Void)?
    private var onDisplayChange: (() -> Void)?

    init(environment: OverviewEnvironment, wmController: WMController) {
        self.environment = environment
        self.wmController = wmController
    }

    func start(
        inputHandler: OverviewInputHandler?,
        onResignActive: @escaping () -> Void,
        onDisplayChange: @escaping () -> Void
    ) {
        self.inputHandler = inputHandler
        self.onResignActive = onResignActive
        self.onDisplayChange = onDisplayChange
        refreshShortcutsIfActive()
        installLocalEventMonitor()
        installApplicationDidResignObserver()
        installScreenParametersObserver()
    }

    func claimKeyboard() {
        guard !reservesKeyboard, let inputHandler, let wmController else { return }
        reservesKeyboard = true
        wmController.hotkeys.setOverviewShortcutChords(inputHandler.shortcuts.overviewChords)
    }

    func refreshShortcutsIfActive() {
        guard let inputHandler, let wmController else { return }
        let shortcuts = wmController.presentationShortcuts()
        inputHandler.shortcuts = shortcuts
        if reservesKeyboard {
            wmController.hotkeys.setOverviewShortcutChords(shortcuts.overviewChords)
        }
    }

    func releaseKeyboard() {
        guard reservesKeyboard else { return }
        reservesKeyboard = false
        wmController?.hotkeys.setOverviewShortcutChords([])
    }

    func stop() {
        releaseKeyboard()
        removeLocalEventMonitor()
        removeApplicationDidResignObserver()
        removeScreenParametersObserver()
        inputHandler = nil
        onResignActive = nil
        onDisplayChange = nil
    }

    private func installLocalEventMonitor() {
        removeLocalEventMonitor()
        localEventMonitor = environment.addLocalEventMonitor([.keyDown, .magnify]) { [weak self] event in
            guard let self else { return event }
            let handled = if event.type == .magnify {
                self.inputHandler?.handleMagnification(event) == true
            } else {
                self.inputHandler?.handleKeyDown(event) == true
            }
            return handled ? nil : event
        }
    }

    private func removeLocalEventMonitor() {
        if let localEventMonitor {
            environment.removeEventMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func installApplicationDidResignObserver() {
        removeApplicationDidResignObserver()
        applicationDidResignObserver = environment.notificationCenter.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onResignActive?()
            }
        }
    }

    private func removeApplicationDidResignObserver() {
        if let applicationDidResignObserver {
            environment.notificationCenter.removeObserver(applicationDidResignObserver)
            self.applicationDidResignObserver = nil
        }
    }

    private func installScreenParametersObserver() {
        removeScreenParametersObserver()
        screenParametersObserver = environment.notificationCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onDisplayChange?()
            }
        }
    }

    private func removeScreenParametersObserver() {
        if let screenParametersObserver {
            environment.notificationCenter.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
    }
}

@MainActor
final class OverviewMutationSession {
    private weak var wmController: WMController?
    private weak var overview: OverviewController?
    private let projection: OverviewViewportProjection
    private let windowFacts: OverviewWindowFacts
    private let structuralActions: OverviewStructuralActions
    private var structuralTransferGeneration: UInt64 = 0
    private var activeStructuralTransferGeneration: UInt64?
    private var projectionMutationGeneration: UInt64 = 0
    private var pendingProjectionWorkspaceIds: Set<WorkspaceDescriptor.ID> = []

    private var state: OverviewState {
        overview?.state ?? .closed
    }

    var isTransferring: Bool {
        activeStructuralTransferGeneration != nil
    }

    init(
        wmController: WMController,
        projection: OverviewViewportProjection,
        windowFacts: OverviewWindowFacts,
        structuralActions: OverviewStructuralActions
    ) {
        self.wmController = wmController
        self.projection = projection
        self.windowFacts = windowFacts
        self.structuralActions = structuralActions
    }

    func connect(overview: OverviewController) {
        self.overview = overview
    }

    func reset() {
        releaseViewportPreservation()
        activeStructuralTransferGeneration = nil
        projectionMutationGeneration &+= 1
        pendingProjectionWorkspaceIds.removeAll(keepingCapacity: true)
    }

    func releaseViewportPreservation() {
        wmController?.niriLayoutHandler.preservedOverviewViewports.removeAll()
    }

    func completeStructuralMutation(_ mutation: StructuralMutation, floatingPlacement: CGRect? = nil) {
        guard let wmController, activateStructuralDestination(mutation) else { return }
        if let floatingPlacement {
            wmController.placeFloatingWindow(mutation.selectedHandle, frame: floatingPlacement)
        }
        let transferGeneration = serializesTransfer(mutation) ? beginStructuralTransfer() : nil
        let projectionGeneration = beginProjectionMutation(
            affectedWorkspaceIds: projectionWorkspaceIds(for: mutation)
        )

        wmController.layoutRefreshController.requestImmediateRelayout(
            reason: .overviewMutation,
            affectedWorkspaceIds: mutation.affectedWorkspaceIds,
            postLayout: { [weak self] in
                self?.finishStructuralMutation(
                    mutation,
                    projectionGeneration: projectionGeneration,
                    transferGeneration: transferGeneration
                )
            },
            postLayoutInvalidated: { [weak self] in
                self?.finishStructuralMutation(
                    mutation,
                    projectionGeneration: projectionGeneration,
                    transferGeneration: transferGeneration,
                    update: .immediate
                )
            }
        )
        if let scrollWorkspaceId = mutation.scrollWorkspaceId {
            wmController.layoutRefreshController.startScrollAnimation(for: scrollWorkspaceId)
        }
    }

    private func beginProjectionMutation(
        affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    ) -> UInt64 {
        pendingProjectionWorkspaceIds.formUnion(affectedWorkspaceIds)
        projectionMutationGeneration &+= 1
        return projectionMutationGeneration
    }

    private func finishStructuralMutation(
        _ mutation: StructuralMutation,
        projectionGeneration: UInt64,
        transferGeneration: UInt64?,
        update: OverviewLayoutUpdate = .structural
    ) {
        defer { finishStructuralTransfer(transferGeneration) }
        guard projectionMutationGeneration == projectionGeneration else { return }
        synchronizeStructuralSelection(mutation)
        pendingProjectionWorkspaceIds.formUnion(projectionWorkspaceIds(for: mutation))
        let affectedWorkspaceIds = pendingProjectionWorkspaceIds
        pendingProjectionWorkspaceIds.removeAll(keepingCapacity: true)
        overview?.refreshCachedOverviewProjection(
            affectedWorkspaceIds: affectedWorkspaceIds,
            preservingViewport: mutation.sourceWorkspaceId == mutation.destinationWorkspaceId,
            update: update
        )
    }

    private func projectionWorkspaceIds(
        for mutation: StructuralMutation
    ) -> Set<WorkspaceDescriptor.ID> {
        var workspaceIds = mutation.affectedWorkspaceIds
        if let workspaceId = wmController?.workspaceManager.workspace(for: mutation.selectedHandle.id) {
            workspaceIds.insert(workspaceId)
        }
        return workspaceIds
    }

    private func activateStructuralDestination(_ mutation: StructuralMutation) -> Bool {
        guard let wmController,
              let monitor = wmController.workspaceManager.monitorForWorkspace(mutation.destinationWorkspaceId)
        else {
            return false
        }
        guard wmController.workspaceManager.setActiveWorkspace(
            mutation.destinationWorkspaceId,
            on: monitor.id
        ) else {
            return false
        }
        _ = wmController.workspaceManager.setInteractionMonitor(monitor.id)
        if mutation.preservesViewport {
            wmController.niriLayoutHandler.preservedOverviewViewports.insert(mutation.destinationWorkspaceId)
        } else {
            wmController.niriLayoutHandler.preservedOverviewViewports.subtract(mutation.affectedWorkspaceIds)
        }
        synchronizeStructuralSelection(mutation)
        projection.activeInteractionMonitorId = monitor.id
        projection.setSelectedWindowHandle(mutation.selectedHandle)
        return true
    }

    private func synchronizeStructuralSelection(_ mutation: StructuralMutation) {
        guard let wmController,
              wmController.workspaceManager.workspace(for: mutation.selectedHandle.id)
              == mutation.destinationWorkspaceId,
              let monitor = wmController.workspaceManager.monitorForWorkspace(mutation.destinationWorkspaceId)
        else {
            return
        }

        let nodeId = wmController.niriEngine?
            .findNode(for: mutation.selectedHandle, in: mutation.destinationWorkspaceId)?.id
        _ = wmController.workspaceManager.commitWorkspaceSelection(
            nodeId: nodeId,
            focusedToken: mutation.selectedHandle.id,
            in: mutation.destinationWorkspaceId,
            onMonitor: monitor.id
        )
    }

    private func serializesTransfer(_: StructuralMutation) -> Bool {
        false
    }

    private func beginStructuralTransfer() -> UInt64? {
        guard activeStructuralTransferGeneration == nil else { return nil }
        structuralTransferGeneration &+= 1
        activeStructuralTransferGeneration = structuralTransferGeneration
        return structuralTransferGeneration
    }

    private func finishStructuralTransfer(_ generation: UInt64?) {
        guard let generation, activeStructuralTransferGeneration == generation else { return }
        activeStructuralTransferGeneration = nil
    }
}

extension OverviewMutationSession {
    func completeDeferredDragMutation(
        _ mutation: StructuralMutation,
        target: OverviewDragTarget
    ) {
        guard let wmController, activateStructuralDestination(mutation) else { return }
        guard let transferGeneration = beginStructuralTransfer() else { return }
        let projectionGeneration = beginProjectionMutation(
            affectedWorkspaceIds: projectionWorkspaceIds(for: mutation)
        )
        wmController.layoutRefreshController.requestImmediateRelayout(
            reason: .overviewMutation,
            affectedWorkspaceIds: mutation.affectedWorkspaceIds,
            postLayout: { [weak self] in
                self?.applyDeferredDragPlacement(
                    mutation,
                    target: target,
                    transferGeneration: transferGeneration,
                    projectionGeneration: projectionGeneration
                )
            },
            postLayoutInvalidated: { [weak self] in
                self?.finishDeferredDragMutation(
                    mutation,
                    transferGeneration: transferGeneration,
                    projectionGeneration: projectionGeneration,
                    update: .immediate
                )
            }
        )
    }

    private func applyDeferredDragPlacement(
        _ mutation: StructuralMutation,
        target: OverviewDragTarget,
        transferGeneration: UInt64,
        projectionGeneration: UInt64
    ) {
        guard let wmController,
              case .open = state,
              projectionMutationGeneration == projectionGeneration,
              activeStructuralTransferGeneration == transferGeneration,
              let selectedEntry = windowFacts.visibleManagedEntry(for: mutation.selectedHandle),
              selectedEntry.workspaceId == mutation.destinationWorkspaceId
        else {
            finishDeferredDragMutation(
                mutation,
                transferGeneration: transferGeneration,
                projectionGeneration: projectionGeneration,
                update: .immediate
            )
            return
        }

        let inserted = structuralActions.placeAdmittedWindow(mutation.selectedHandle, target: target)

        guard inserted else {
            finishDeferredDragMutation(
                mutation,
                transferGeneration: transferGeneration,
                projectionGeneration: projectionGeneration,
                update: .immediate
            )
            return
        }
        wmController.layoutRefreshController.requestImmediateRelayout(
            reason: .overviewMutation,
            affectedWorkspaceIds: mutation.affectedWorkspaceIds,
            postLayout: { [weak self] in
                self?.finishDeferredDragMutation(
                    mutation,
                    transferGeneration: transferGeneration,
                    projectionGeneration: projectionGeneration
                )
            },
            postLayoutInvalidated: { [weak self] in
                self?.finishDeferredDragMutation(
                    mutation,
                    transferGeneration: transferGeneration,
                    projectionGeneration: projectionGeneration,
                    update: .immediate
                )
            }
        )
        wmController.layoutRefreshController.startScrollAnimation(for: mutation.destinationWorkspaceId)
    }

    private func finishDeferredDragMutation(
        _ mutation: StructuralMutation,
        transferGeneration: UInt64,
        projectionGeneration: UInt64,
        update: OverviewLayoutUpdate = .structural
    ) {
        defer { finishStructuralTransfer(transferGeneration) }
        guard self.projectionMutationGeneration == projectionGeneration else { return }
        synchronizeStructuralSelection(mutation)
        pendingProjectionWorkspaceIds.formUnion(projectionWorkspaceIds(for: mutation))
        let affectedWorkspaceIds = pendingProjectionWorkspaceIds
        pendingProjectionWorkspaceIds.removeAll(keepingCapacity: true)
        overview?.refreshCachedOverviewProjection(
            affectedWorkspaceIds: affectedWorkspaceIds,
            preservingViewport: mutation.sourceWorkspaceId == mutation.destinationWorkspaceId,
            update: update
        )
    }
}

enum OverviewScrollInput {
    static let axisEpsilon: CGFloat = 0.0001

    enum Axis: Equatable {
        case horizontal
        case vertical
    }

    struct Event {
        let deltaX: CGFloat
        let deltaY: CGFloat
        let modifiers: NSEvent.ModifierFlags
        let isPrecise: Bool
        let location: CGPoint
        var phase: NSEvent.Phase = []
        var momentumPhase: NSEvent.Phase = []

        var dominantAxis: Axis {
            abs(deltaY) >= abs(deltaX) ? .vertical : .horizontal
        }

        var dominantDelta: CGFloat {
            OverviewScrollInput.dominantDelta(deltaX: deltaX, deltaY: deltaY)
        }
    }

    struct GestureScrollGate {
        var awaitingNewGesture = false

        mutating func consumes(_ event: Event, state: OverviewState) -> Bool {
            guard event.isPrecise, awaitingNewGesture else { return false }
            if state.isAnimating { return true }
            if event.phase.contains(.began), event.momentumPhase.isEmpty {
                awaitingNewGesture = false
            }
            return awaitingNewGesture
        }
    }

    static func dominantDelta(deltaX: CGFloat, deltaY: CGFloat) -> CGFloat {
        let dominant = abs(deltaY) >= abs(deltaX) ? deltaY : deltaX
        return abs(dominant) <= axisEpsilon ? 0 : dominant
    }
}

@MainActor
final class OverviewStructuralActions {
    private(set) weak var wmController: WMController?
    let windowFacts: OverviewWindowFacts

    init(wmController: WMController, windowFacts: OverviewWindowFacts) {
        self.wmController = wmController
        self.windowFacts = windowFacts
    }

    func performStructuralHotkey(
        _ command: HotkeyCommand,
        selectedHandle: WindowHandle
    ) -> StructuralMutationOutcome? {
        guard let wmController,
              let entry = windowFacts.visibleManagedEntry(for: selectedHandle),
              windowFacts.isStructurallyMutable(entry)
        else {
            return .unchanged
        }
        let isNiri = true

        switch command {
        case let .move(direction):
            let outcome = wmController.niriLayoutHandler.moveWindow(
                handle: selectedHandle,
                direction: direction
            )
            if case .atWorkspaceEdge = outcome,
               wmController.settings.focus.moveCrossesMonitorAtEdge
            {
                return wmController.workspaceNavigationHandler.moveWindowToMonitor(
                    handle: selectedHandle,
                    direction: direction
                )
            }
            return outcome
        case let .moveColumn(direction):
            return wmController.niriLayoutHandler.moveOverviewColumn(
                containing: selectedHandle,
                target: .direction(direction)
            )
        case let .windowMovement(action):
            return performWindowMovement(
                action,
                selectedHandle: selectedHandle,
                isNiri: isNiri,
                wmController: wmController
            )
        case let .column(action):
            return performColumn(action, selectedHandle: selectedHandle, isNiri: isNiri, wmController: wmController)
        case let .workspace(action):
            return performWorkspace(action, selectedHandle: selectedHandle, isNiri: isNiri, wmController: wmController)
        default:
            return nil
        }
    }

    static func isStructuralHotkey(_ command: HotkeyCommand) -> Bool {
        switch command {
        case .move,
             .workspace(.moveToMonitor),
             .windowMovement(.down),
             .windowMovement(.up),
             .windowMovement(.downOrToWorkspaceDown),
             .windowMovement(.upOrToWorkspaceUp),
             .windowMovement(.consumeIntoColumn),
             .windowMovement(.expelFromColumn),
             .moveColumn,
             .column(.moveToFirst),
             .column(.moveToLast),
             .column(.moveToIndex),
             .workspace(.moveTo),
             .workspace(.moveUp),
             .workspace(.moveDown),
             .column(.moveToWorkspace),
             .column(.moveToWorkspaceUp),
             .column(.moveToWorkspaceDown):
            true
        default:
            false
        }
    }
}

extension OverviewStructuralActions {
    private func performWindowMovement(
        _ action: WindowMovementAction,
        selectedHandle: WindowHandle,
        isNiri: Bool,
        wmController: WMController
    ) -> StructuralMutationOutcome? {
        switch action {
        case .down:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveWindowWithinContainer(
                handle: selectedHandle,
                direction: .down
            )
        case .up:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveWindowWithinContainer(
                handle: selectedHandle,
                direction: .up
            )
        case .downOrToWorkspaceDown:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveWindowOrToAdjacentWorkspace(
                handle: selectedHandle,
                direction: .down
            )
        case .upOrToWorkspaceUp:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveWindowOrToAdjacentWorkspace(
                handle: selectedHandle,
                direction: .up
            )
        case .consumeIntoColumn:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.consumeWindowIntoColumn(containing: selectedHandle)
        case .expelFromColumn:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.expelWindowFromColumn(containing: selectedHandle)
        default: return nil
        }
    }

    private func performColumn(
        _ action: ColumnAction,
        selectedHandle: WindowHandle,
        isNiri: Bool,
        wmController: WMController
    ) -> StructuralMutationOutcome? {
        switch action {
        case .moveToFirst:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveOverviewColumn(containing: selectedHandle, target: .first)
        case .moveToLast:
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveOverviewColumn(containing: selectedHandle, target: .last)
        case let .moveToIndex(index):
            guard isNiri else { return .unchanged }
            return wmController.niriLayoutHandler.moveOverviewColumn(containing: selectedHandle, target: .index(index))
        case let .moveToWorkspace(index):
            guard isNiri else { return .unchanged }
            return wmController.workspaceNavigationHandler.moveColumn(
                containing: selectedHandle,
                toWorkspaceIndex: index
            )
        case .moveToWorkspaceUp:
            guard isNiri else { return .unchanged }
            return wmController.workspaceNavigationHandler.moveColumnToAdjacentWorkspace(
                containing: selectedHandle,
                direction: .up
            )
        case .moveToWorkspaceDown:
            guard isNiri else { return .unchanged }
            return wmController.workspaceNavigationHandler.moveColumnToAdjacentWorkspace(
                containing: selectedHandle,
                direction: .down
            )
        default: return nil
        }
    }

    private func performWorkspace(
        _ action: WorkspaceAction,
        selectedHandle: WindowHandle,
        isNiri: Bool,
        wmController: WMController
    ) -> StructuralMutationOutcome? {
        switch action {
        case let .moveToMonitor(direction):
            return wmController.workspaceNavigationHandler.moveWindowToMonitor(
                handle: selectedHandle,
                direction: direction
            )
        case let .moveTo(index):
            return wmController.workspaceNavigationHandler.moveWindow(
                handle: selectedHandle,
                toWorkspaceIndex: index
            )
        case .moveUp:
            return wmController.workspaceNavigationHandler.moveWindowToAdjacentWorkspace(
                handle: selectedHandle,
                direction: .up
            )
        case .moveDown:
            return wmController.workspaceNavigationHandler.moveWindowToAdjacentWorkspace(
                handle: selectedHandle,
                direction: .down
            )
        default: return nil
        }
    }
}

@MainActor
final class OverviewWindowSession {
    private let projection: OverviewViewportProjection
    private let ownedWindowRegistry: OwnedWindowRegistry
    private let motionPolicy: MotionPolicy
    var onLayoutsUpdated: (() -> Void)?
    var previewForHandle: ((WindowHandle) -> OverviewPreviewFrame?)?
    var wallpaperForDisplay: ((CGDirectDisplayID, Int) -> CGImage?)?
    private var dragPreview: (handle: WindowHandle, ghost: OverviewDragGhost)?

    var dragPreviewRequest: OverviewPreviewRequest? {
        guard let dragPreview else { return nil }
        let scale = dragPreview.ghost.backingScaleFactor
        return OverviewPreviewRequest(
            handle: dragPreview.handle,
            pixelWidth: Int(ceil(dragPreview.ghost.frame.width * scale)),
            pixelHeight: Int(ceil(dragPreview.ghost.frame.height * scale))
        )
    }

    func beginDragPreview(for handle: WindowHandle, originalFrame: CGRect, cursorLocation: CGPoint) {
        endDragPreview()
        let ghost = OverviewDragGhost(originalFrame: originalFrame, ownedWindowRegistry: ownedWindowRegistry)
        dragPreview = (handle, ghost)
        ghost.updatePreview(previewForHandle?(handle))
        ghost.showAt(cursorLocation: cursorLocation)
        onLayoutsUpdated?()
    }

    func updateDragPreviewPosition(cursorLocation: CGPoint) {
        dragPreview?.ghost.moveTo(cursorLocation: cursorLocation)
    }

    func updateDragPreviewFeedback(_ text: String, isValid: Bool) {
        dragPreview?.ghost.updateFeedback(text, isValid: isValid)
    }

    func endDragPreview() {
        guard let dragPreview else { return }
        self.dragPreview = nil
        dragPreview.ghost.destroy()
        onLayoutsUpdated?()
    }

    private var windows: [OverviewWindow] = []
    private var windowsByDisplayId: [CGDirectDisplayID: OverviewWindow] = [:]
    private var magnificationWindow: OverviewWindow?
    var isTabPickerOpen: Bool {
        windows.contains(where: \.isTabPickerOpen)
    }

    init(
        projection: OverviewViewportProjection,
        ownedWindowRegistry: OwnedWindowRegistry,
        motionPolicy: MotionPolicy
    ) {
        self.projection = projection
        self.ownedWindowRegistry = ownedWindowRegistry
        self.motionPolicy = motionPolicy
    }

    var displayIds: [CGDirectDisplayID] {
        windows.map(\.displayId)
    }

    func updatePalette(_ palette: OverviewRenderPalette) {
        for window in windows { window.updatePalette(palette) }
    }

    func createWindows(controller: OverviewController, monitors: [Monitor], palette: OverviewRenderPalette) {
        closeWindows()

        for monitor in monitors {
            let window = OverviewWindow(monitor: monitor, palette: palette)
            window.previewForHandle = previewForHandle
            window.wallpaperForDisplay = wallpaperForDisplay

            window.onWindowSelected = { [weak controller, weak self] monitorId, handle in
                self?.projection.activeInteractionMonitorId = monitorId
                controller?.input.selectAndActivateWindow(handle)
            }
            window.onWindowClosed = { [weak controller, weak self] monitorId, handle in
                self?.projection.activeInteractionMonitorId = monitorId
                controller?.closeWindow(handle)
            }
            bindRibbonEvents(window, controller: controller)
            window.onWorkspaceSelected = { [weak controller, weak self] monitorId, workspaceId in
                self?.projection.activeInteractionMonitorId = monitorId
                controller?.activateWorkspace(workspaceId)
            }
            window.onOverflowPillPressed = { [weak controller] monitorId, pill in
                controller?.input.pageStrip(pill, on: monitorId)
            }
            window.onDismiss = { [weak controller, weak self] monitorId in
                self?.projection.activeInteractionMonitorId = monitorId
                controller?.dismiss(reason: .cancel, animated: true)
            }
            window.onScroll = { [weak controller] monitorId, delta in
                controller?.input.adjustScrollOffset(by: delta, on: monitorId)
            }
            window.onScrollEvent = { [weak controller] monitorId, event in
                controller?.input.handleScroll(event, on: monitorId)
            }
            window.onDragBegin = { [weak controller] monitorId, handle, start in
                controller?.drag.beginDrag(on: monitorId, handle: handle, startPoint: start)
            }
            window.onDragUpdate = { [weak controller] monitorId, point in
                controller?.drag.updateDrag(on: monitorId, at: point)
            }
            window.onDragEnd = { [weak controller] monitorId, point in
                controller?.drag.endDrag(on: monitorId, at: point)
            }

            windows.append(window)
            windowsByDisplayId[monitor.displayId] = window
        }
    }

    private func bindRibbonEvents(_ window: OverviewWindow, controller: OverviewController) {
        window.onSearchChanged = { [weak controller, weak self] monitorId, query in
            self?.projection.activeInteractionMonitorId = monitorId
            controller?.input.updateSearchQuery(query)
        }
        window.onNewWorkspace = { [weak controller] monitorId in
            controller?.createWorkspace(on: monitorId)
        }
        window.onTabSelected = { [weak controller] monitorId, handle in
            controller?.input.selectTab(handle, on: monitorId)
        }
        window.onStripPan = { [weak controller] monitorId, point, delta in
            controller?.input.panStrip(at: point, by: delta, on: monitorId)
        }
    }

    func showWindows() {
        let primaryWindow = primaryOverviewWindow()

        if let primaryWindow {
            primaryWindow.show(asKeyWindow: true)
            ownedWindowRegistry.register(
                primaryWindow,
                surfaceId: "overview-\(String(describing: primaryWindow.monitorId))",
                policy: SurfacePolicy(
                    kind: .overview,
                    hitTestPolicy: .interactive,
                    capturePolicy: .included,
                    suppressesManagedFocusRecovery: true
                )
            )
        }

        for window in windows where primaryWindow == nil || window !== primaryWindow {
            window.show(asKeyWindow: false)
            ownedWindowRegistry.register(
                window,
                surfaceId: "overview-\(String(describing: window.monitorId))",
                policy: SurfacePolicy(
                    kind: .overview,
                    hitTestPolicy: .interactive,
                    capturePolicy: .included,
                    suppressesManagedFocusRecovery: true
                )
            )
        }
    }

    var searchView: OverviewView? {
        (windows.first(where: \.isKeyWindow) ?? primaryOverviewWindow())?.overlayView
    }

    func cancelPointerInteraction() -> Bool {
        var cancelled = false
        for window in windows where window.overlayView.cancelPointerInteraction() { cancelled = true }
        magnificationWindow = nil
        return cancelled
    }

    func primaryOverviewWindow() -> OverviewWindow? {
        guard let primaryMonitorId = projection.activeInteractionMonitorId ?? windows.first?.monitorId
        else { return nil }
        return windows.first(where: { $0.monitorId == primaryMonitorId })
    }

    func magnify(_ pinch: OverviewPinch) -> Bool {
        if case let .began(screenPoint, _) = pinch {
            magnificationWindow = windows.first { $0.isVisible && $0.frame.contains(screenPoint) }
        }
        guard let magnificationWindow else { return false }
        switch pinch {
        case .ended,
             .cancelled:
            self.magnificationWindow = nil
        case .began,
             .changed:
            break
        }
        magnificationWindow.magnify(pinch)
        return true
    }

    func closeWindows() {
        endDragPreview()
        magnificationWindow = nil
        for window in windows {
            ownedWindowRegistry.unregister(surfaceId: "overview-\(String(describing: window.monitorId))")
            window.hide()
            window.close()
        }
        windows.removeAll()
        windowsByDisplayId.removeAll(keepingCapacity: true)
    }

    func updateWindowDisplays(
        state: OverviewState,
        palette: OverviewRenderPalette? = nil,
        update: OverviewLayoutUpdate = .preserve,
        on monitorId: Monitor.ID? = nil
    ) {
        for window in windows {
            let layout = projection.layoutsByMonitor[window.monitorId] ?? .init()
            window.updateLayout(
                layout,
                state: state,
                searchQuery: projection.searchQuery,
                selectedWindowHandle: projection.selectedWindowHandle,
                palette: palette,
                animationsEnabled: motionPolicy.animationsEnabled,
                selection: projection.selection,
                update: monitorId == nil || monitorId == window.monitorId ? update : .preserve
            )
        }
        onLayoutsUpdated?()
    }

    func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle) {
        if dragPreview?.handle === handle { dragPreview?.ghost.updatePreview(frame) }
        for window in windows where projection.layoutsByMonitor[window.monitorId]?.window(for: handle) != nil {
            window.updatePreview(frame, for: handle, animated: motionPolicy.animationsEnabled)
        }
    }

    func installAnimation(
        _ transition: OverviewNativeTransition,
        on displayId: CGDirectDisplayID,
        completion: OverviewAnimationCompletion
    ) -> Bool {
        windowsByDisplayId[displayId]?.installAnimation(transition, completion: completion) ?? false
    }

    func cancelAnimations() {
        for window in windows { window.cancelAnimation() }
    }

    func presentProgress(_ progress: Double) {
        for window in windows { window.presentProgress(progress) }
    }
}
