// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniAutomation
import PomniIPC

extension CommandHandler {
    func perform(_ action: FocusNavigationAction, controller: WMController) -> ExternalCommandResult {
        switch action {
        case .previous:
            controller.niriLayoutHandler.focusPreviousInNiri(observation: .init(
                frontmostAppPidProvider: frontmostAppPidProvider,
                frontmostFocusedWindowTokenProvider: frontmostFocusedWindowTokenProvider
            ))
        case .downOrLeft:
            controller.niriLayoutHandler.focusDownOrLeftInNiri()
        case .upOrRight:
            controller.niriLayoutHandler.focusUpOrRightInNiri()
        case let .windowInColumn(index):
            controller.niriLayoutHandler.focusWindowInColumnInNiri(index: index)
        case .windowTop:
            controller.niriLayoutHandler.focusWindowTopInNiri()
        case .windowBottom:
            controller.niriLayoutHandler.focusWindowBottomInNiri()
        case .windowDownOrTop:
            focusWindowWrapping(direction: .down)
        case .windowUpOrBottom:
            focusWindowWrapping(direction: .up)
        case .windowOrWorkspaceDown:
            controller.niriLayoutHandler.focusWindowOrWorkspaceInNiri(direction: .down)
        case .windowOrWorkspaceUp:
            controller.niriLayoutHandler.focusWindowOrWorkspaceInNiri(direction: .up)
        case .columnFirst:
            controller.niriLayoutHandler.focusColumnFirstInNiri()
        case .columnLast:
            controller.niriLayoutHandler.focusColumnLastInNiri()
        case let .column(index):
            controller.niriLayoutHandler.focusColumnInNiri(index: index)
        case let .alignColumn(alignment):
            return controller.niriLayoutHandler.alignColumn(alignment) ? .executed : .noChange
        case .centerVisibleColumns:
            controller.niriLayoutHandler.centerVisibleColumns()
        }
        return .executed
    }

    func perform(_ action: WorkspaceAction, source: Source, controller: WMController) -> ExternalCommandResult {
        if detachesWindow(action), let token = controller.focusedManagedTokenForCommand(),
           controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role.parent != nil
        {
            return .attachedWindow
        }
        let navigation = controller.workspaceNavigationHandler
        switch action {
        case let .moveToMonitor(direction):
            return navigation.moveWindowToMonitor(direction: direction)
        case let .moveTo(index):
            return navigation.moveFocusedWindow(toWorkspaceIndex: index)
        case let .moveToOnMonitor(index, direction):
            return navigation.moveFocusedWindow(toWorkspaceIndex: index, onMonitor: direction)
        case .moveUp,
             .moveDown:
            return navigation.moveWindowToAdjacentWorkspace(direction: action == .moveUp ? .up : .down)
        case let .switchTo(number),
             let .switchSlot(number):
            let autoBackAndForth = source == .shortcut && controller.settings.workspaces.autoBackAndForth
            if case .switchTo = action {
                return navigation.switchWorkspace(index: number, autoBackAndForth: autoBackAndForth)
            }
            return navigation.switchWorkspaceSlotResult(
                number, autoBackAndForth: autoBackAndForth, on: source.originatingMonitor
            )
        case let .switchAnywhere(index):
            return navigation.switchWorkspace(index: index, anywhere: true)
        case let .moveToSlot(slot):
            return navigation.moveFocusedWindowToWorkspaceSlot(slot, on: source.originatingMonitor)
        case .next,
             .previous,
             .backAndForth:
            if let monitorId = source.originatingMonitor {
                return switchRelative(action, on: monitorId, navigation: navigation, controller: controller)
            }
            return switchRelative(action, navigation: navigation, controller: controller)
        case let .moveWorkspaceToMonitor(direction):
            moveActiveWorkspace(toMonitor: direction, on: source.originatingMonitor, controller: controller)
        case let .swapWithMonitor(direction):
            return navigation.swapCurrentWorkspaceWithMonitor(direction: direction, on: source.originatingMonitor)
        case let .setLayout(layout):
            return setWorkspaceLayout(layout, on: source.originatingMonitor)
        }
        return .executed
    }

    @inline(__always)
    private func switchRelative(
        _ action: WorkspaceAction,
        navigation: WorkspaceNavigationHandler,
        controller: WMController
    ) -> ExternalCommandResult {
        let origin = if action == .backAndForth {
            navigation.workspaceBackAndForth()
        } else {
            navigation.switchWorkspaceRelative(
                isNext: action == .next,
                wrapAround: controller.settings.workspaces.switchWrapAroundUntracked,
                interactionOrigin: .init(id: controller.activeWorkspace()?.id)
            )
        }
        guard let origin else { return .noChange }
        return controller.activeWorkspace()?.id == origin.id ? .noChange : .executed
    }

    private func switchRelative(
        _ action: WorkspaceAction, on monitorId: Monitor.ID,
        navigation: WorkspaceNavigationHandler, controller: WMController
    ) -> ExternalCommandResult {
        let workspaceManager = controller.workspaceManager
        let origin = if action == .backAndForth {
            navigation.workspaceBackAndForth(on: monitorId)
        } else {
            navigation.switchWorkspaceRelative(
                isNext: action == .next,
                wrapAround: controller.settings.workspaces.switchWrapAroundUntracked,
                monitorId: monitorId,
                interactionOrigin: .init(id: workspaceManager.activeWorkspaceOrFirst(on: monitorId)?.id)
            )
        }
        guard let origin else { return .noChange }
        return workspaceManager.activeWorkspaceOrFirst(on: monitorId)?.id == origin.id ? .noChange : .executed
    }

    private func detachesWindow(_ action: WorkspaceAction) -> Bool {
        switch action {
        case .moveToMonitor,
             .moveTo,
             .moveToOnMonitor,
             .moveUp,
             .moveDown,
             .moveToSlot:
            true
        case .switchTo,
             .switchAnywhere,
             .setLayout,
             .switchSlot,
             .next,
             .previous,
             .moveWorkspaceToMonitor,
             .swapWithMonitor,
             .backAndForth:
            false
        }
    }

    private func moveActiveWorkspace(
        toMonitor direction: Direction, on monitorId: Monitor.ID?, controller: WMController
    ) {
        guard let workspaceId = activeWorkspaceForCommand(controller: controller, on: monitorId)?.id else { return }
        _ = controller.workspaceNavigationHandler.moveWorkspaceToMonitor(workspaceId, direction: direction, force: true)
    }

    func perform(
        _ action: WindowMovementAction,
        controller: WMController,
        widening changeStart: inout NiriLayoutChangeStart?
    ) -> ExternalCommandResult {
        switch action {
        case .down:
            moveWindowWithinContainer(direction: .down)
        case .up:
            moveWindowWithinContainer(direction: .up)
        case .downOrToWorkspaceDown:
            controller.niriLayoutHandler.moveWindowOrToAdjacentWorkspace(direction: .down, widening: &changeStart)
        case .upOrToWorkspaceUp:
            controller.niriLayoutHandler.moveWindowOrToAdjacentWorkspace(direction: .up, widening: &changeStart)
        case .consumeOrExpelLeft:
            return controller.niriLayoutHandler.consumeOrExpelWindow(direction: .left) ? .executed : .noChange
        case .consumeOrExpelRight:
            return controller.niriLayoutHandler.consumeOrExpelWindow(direction: .right) ? .executed : .noChange
        case .consumeIntoColumn:
            return controller.niriLayoutHandler.consumeWindowIntoColumn() ? .executed : .noChange
        case .expelFromColumn:
            return controller.niriLayoutHandler.expelWindowFromColumn() ? .executed : .noChange
        }
        return .executed
    }

    func perform(_ action: ColumnAction, controller: WMController) -> ExternalCommandResult {
        switch action {
        case let .moveToWorkspace(index):
            controller.workspaceNavigationHandler.moveColumnToWorkspaceByIndex(index: index)
        case .moveToWorkspaceUp:
            controller.workspaceNavigationHandler.moveColumnToAdjacentWorkspace(direction: .up)
        case .moveToWorkspaceDown:
            controller.workspaceNavigationHandler.moveColumnToAdjacentWorkspace(direction: .down)
        case .moveToFirst:
            controller.niriLayoutHandler.moveColumnToFirst()
        case .moveToLast:
            controller.niriLayoutHandler.moveColumnToLast()
        case let .moveToIndex(index):
            controller.niriLayoutHandler.moveColumn(toOneBasedIndex: index)
        case .toggleTabbed:
            toggleColumnTabbedInNiri()
        }
        return .executed
    }

    func perform(_ action: IPCMonitorFocusCommand, source: Source, controller: WMController) -> ExternalCommandResult {
        let navigation = controller.workspaceNavigationHandler
        let changed = switch action {
        case .previous: navigation.focusMonitorCyclic(previous: true, from: source.originatingMonitor)
        case .next: navigation.focusMonitorCyclic(previous: false, from: source.originatingMonitor)
        case .last: navigation.focusLastMonitor()
        }
        return changed ? .executed : .noChange
    }

    func perform(_ action: IPCFullscreenCommand, controller: WMController) -> ExternalCommandResult {
        if let token = controller.focusedManagedTokenForCommand(),
           controller.workspaceManager.entry(for: token)?.target.hostedMetadata?.role.parent != nil
        {
            return .attachedWindow
        }
        switch action {
        case .managed:
            toggleFullscreen()
        case .native:
            toggleNativeFullscreenForFocused()
        }
        return .executed
    }

    func perform(_ action: SizingAction, controller: WMController) -> ExternalCommandResult {
        switch action {
        case .cycleSizeForward:
            controller.niriLayoutHandler.cycleSize(forward: true)
        case .cycleSizeBackward:
            controller.niriLayoutHandler.cycleSize(forward: false)
        case .cycleWindowPrimarySpanForward:
            controller.niriLayoutHandler.cycleWindowPrimarySpan(forward: true)
        case .cycleWindowPrimarySpanBackward:
            controller.niriLayoutHandler.cycleWindowPrimarySpan(forward: false)
        case .cycleWindowSecondarySpanForward:
            controller.niriLayoutHandler.cycleWindowSecondarySpan(forward: true)
        case .cycleWindowSecondarySpanBackward:
            controller.niriLayoutHandler.cycleWindowSecondarySpan(forward: false)
        case .toggleContainerFullPrimarySpan:
            controller.niriLayoutHandler.toggleContainerFullPrimarySpan()
        case .expandContainerToAvailablePrimarySpan:
            controller.niriLayoutHandler.expandContainerToAvailablePrimarySpan()
        case .resetWindowSecondarySpan:
            controller.niriLayoutHandler.resetWindowSecondarySpan()
        case let .resizeContainerPrimarySpan(grow):
            controller.niriLayoutHandler.setContainerPrimarySpan(
                niriResizeChange(grow: grow, controller: controller)
            )
        case let .resizeWindowPrimarySpan(grow):
            controller.niriLayoutHandler.setWindowPrimarySpan(
                niriResizeChange(grow: grow, controller: controller)
            )
        case let .resizeWindowSecondarySpan(grow):
            controller.niriLayoutHandler.setWindowSecondarySpan(
                niriResizeChange(grow: grow, controller: controller)
            )
        case let .setContainerPrimarySpan(change):
            controller.niriLayoutHandler.setContainerPrimarySpan(change)
        case let .setWindowPrimarySpan(change):
            controller.niriLayoutHandler.setWindowPrimarySpan(change)
        case let .setWindowSecondarySpan(change):
            controller.niriLayoutHandler.setWindowSecondarySpan(change)
        case .balanceSizes:
            controller.niriLayoutHandler.balanceSizes()
        case let .setVisibleContainers(count):
            return controller.setVisibleContainerCount(count) ? .executed : .noChange
        case let .setCenterFocusedColumn(mode):
            return controller.setCenterFocusedColumn(mode)
        case .undo:
            stepLayoutHistory(undo: true, controller: controller)
        case .redo:
            stepLayoutHistory(undo: false, controller: controller)
        }
        return .executed
    }

    private func stepLayoutHistory(undo: Bool, controller: WMController) {
        let niri = controller.niriLayoutHandler
        guard let workspaceId = niri.layoutHistoryWorkspaceId() else { return }
        niri.stepLayoutHistory(undo ? .undo : .redo, in: workspaceId)
    }

    private func niriResizeChange(grow: Bool, controller: WMController) -> NiriSizeChange {
        .adjustProportion(CGFloat(controller.settings.niri.resizeStepPercent) * (grow ? 1 : -1))
    }

    func perform(_ action: IPCPresentationCommand, controller: WMController) -> ExternalCommandResult {
        switch action {
        case .workspaceBar:
            controller.toggleWorkspaceBarVisibility()
        case .hiddenBar:
            return controller.toggleHiddenBarPanel()
        case .overview:
            guard controller.settings.overview.enabled else { return .ignoredDisabled }
            controller.toggleOverview()
        case .systemStats:
            return controller.toggleSystemStats()
        }
        return .executed
    }

    func toggleColumnTabbedInNiri() {
        controller?.niriLayoutHandler.toggleColumnTabbed(target: .focused)
    }
}

extension CommandHandler {
    enum LayoutChangeCoverage {
        case ownWorkspace
        case everyNiriWorkspace
    }

    static func layoutChangeCoverage(of command: HotkeyCommand) -> LayoutChangeCoverage? {
        switch command {
        case .move,
             .moveColumn,
             .windowMovement:
            .ownWorkspace
        case let .column(action):
            switch action {
            case .moveToFirst,
                 .moveToLast,
                 .moveToIndex,
                 .toggleTabbed: .ownWorkspace
            case .moveToWorkspace,
                 .moveToWorkspaceUp,
                 .moveToWorkspaceDown: .everyNiriWorkspace
            }
        case let .workspace(action):
            switch action {
            case .moveTo,
                 .moveToOnMonitor,
                 .moveUp,
                 .moveDown,
                 .moveToMonitor,
                 .moveToSlot: .everyNiriWorkspace
            default: nil
            }
        case .sizing(.undo),
             .sizing(.redo),
             .sizing(.setCenterFocusedColumn):
            nil
        case .sizing:
            .ownWorkspace
        default:
            nil
        }
    }

    static func layoutChangeStart(
        recording command: HotkeyCommand,
        controller: WMController
    ) -> NiriLayoutChangeStart? {
        switch Self.layoutChangeCoverage(of: command) {
        case .ownWorkspace: controller.niriLayoutHandler.activeLayoutChangeStart()
        case .everyNiriWorkspace:
            controller.niriLayoutHandler
                .layoutChangeStartCoveringEveryNiriWorkspace(in: controller.activeWorkspace()?.id)
        case nil: nil
        }
    }

    static func finishLayoutChange(
        _ start: borrowing NiriLayoutChangeStart?,
        controller: WMController
    ) {
        guard start != nil else { return }
        controller.niriLayoutHandler.recordLayoutChange(since: start)
    }
}

@MainActor
final class CommandHandler {
    weak var controller: WMController?
    var nativeFullscreenStateProvider: ((AXWindowRef) -> Bool)?
    var nativeFullscreenSetter: ((AXWindowRef, Bool) -> Bool)?
    var frontmostAppPidProvider: (() -> pid_t?)?
    var frontmostFocusedWindowTokenProvider: (() -> WindowToken?)?

    init(controller: WMController) {
        self.controller = controller
    }

    @discardableResult
    func handleHotkeyInvocation(_ invocation: HotkeyInvocation) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        return Self.handleHotkeyInvocation(invocation, controller: controller)
    }

    @discardableResult
    static func handleHotkeyInvocation(
        _ invocation: HotkeyInvocation,
        controller: WMController
    ) -> ExternalCommandResult {
        guard controller.commandsEnabled else { return .ignoredDisabled }
        controller.noteUserAction()
        if invocation.command == .presentation(.overview), invocation.trigger?.isRepeat == true {
            return .executed
        }
        switch controller.handleOverviewHotkey(invocation) {
        case .handled:
            return .executed
        case .blocked:
            return .ignoredOverview
        case .inactive:
            return performCommand(invocation.command, source: .shortcut, controller: controller)
        }
    }

    @discardableResult
    func performCommand(_ command: HotkeyCommand, source: Source = .shortcut) -> ExternalCommandResult {
        guard let controller else { return .notFound }
        return Self.performCommand(command, source: source, controller: controller)
    }

    private static func performCommand(
        _ command: HotkeyCommand, source: Source, controller: WMController
    ) -> ExternalCommandResult {
        guard controller.commandsEnabled else { return .ignoredDisabled }
        guard !Self.shouldIgnoreCommand(command, isOverviewOpen: controller.isOverviewOpen()) else {
            return .ignoredOverview
        }

        let compatibility = command.layoutCompatibility
        guard compatibility == .shared || Self.isLayoutCompatible(
            compatibility,
            with: controller.commandHandler.currentLayoutType()
        ) else {
            return .ignoredLayoutMismatch
        }

        return performAllowedCommand(command, source: source, controller: controller)
    }

    static func isLayoutCompatible(_: LayoutCompatibility, with _: LayoutType) -> Bool {
        true
    }

    private static func performAllowedCommand(
        _ command: HotkeyCommand,
        source: Source,
        controller: WMController
    ) -> ExternalCommandResult {
        var changeStart = layoutChangeStart(recording: command, controller: controller)
        defer { finishLayoutChange(changeStart, controller: controller) }
        return dispatch(command, source: source, controller: controller, changeStart: &changeStart)
    }

    private static func dispatch(
        _ command: HotkeyCommand, source: Source, controller: WMController,
        changeStart: inout NiriLayoutChangeStart?
    ) -> ExternalCommandResult {
        var handler: CommandHandler {
            controller.commandHandler
        }
        switch command {
        case let .focus(direction): handler.focusWindow(direction: direction)
        case let .focusNavigation(action): return handler.perform(action, controller: controller)
        case let .move(direction): return handler.performMove(direction, controller: controller, widening: &changeStart)
        case let .workspace(action): return handler.perform(action, source: source, controller: controller)
        case let .windowMovement(action): return handler.perform(action, controller: controller, widening: &changeStart)
        case let .column(action): return handler.perform(action, controller: controller)
        case let .monitorFocus(action): return handler.perform(action, source: source, controller: controller)
        case let .fullscreen(action): return handler.perform(action, controller: controller)
        case let .moveColumn(direction): handler.moveContainer(direction: direction)
        case let .sizing(action): return handler.perform(action, controller: controller)
        case .overviewShortcut: return .notFound
        case .raiseAllFloatingWindows: return controller.raiseAllFloatingWindows()
        case .toggleFloatingFocus: return controller.toggleFloatingFocus()
        case .rescueOffscreenWindows: return controller.rescueOffscreenWindows() > 0 ? .executed : .noChange
        case .windowState(.toggleFloating): return controller.toggleFocusedWindowFloating()
        case .windowState(.close): return controller.closeFocusedWindow()
        case .openSettings: controller.openSettings()
        case .renameWorkspace: return controller.renameActiveWorkspace(on: source.originatingMonitor)
        case let .presentation(action): return handler.perform(action, controller: controller)
        case let .openApp(bundleID): return handler.openApp(bundleID, controller: controller)
        }
        return .executed
    }

    static func shouldIgnoreCommand(_ command: HotkeyCommand, isOverviewOpen: Bool) -> Bool {
        guard isOverviewOpen else { return false }
        return command != .presentation(.overview)
    }
}

extension CommandHandler {
    func layoutHandler<T>(as capability: T.Type) -> T? {
        guard let controller else { return nil }
        return controller.layoutRefreshController.niriHandler as? T
    }

    private func moveWindow(direction: Direction) -> WindowMoveOutcome {
        moveWindowInNiri(direction: direction)
    }

    private func focusWindow(direction: Direction) {
        guard let controller else { return }
        if controller.niriLayoutHandler.focusNeighbor(direction: direction) != true,
           controller.settings.focus.crossesMonitorAtEdge
        {
            _ = controller.workspaceNavigationHandler.focusMonitor(direction: direction)
        }
    }

    func moveWindowWithinContainer(direction: Direction) {
        controller?.niriLayoutHandler.moveWindowWithinContainer(direction: direction)
    }

    private func moveContainer(direction: Direction) {
        controller?.niriLayoutHandler.moveColumn(direction: direction)
    }

    func focusWindowWrapping(direction: Direction) {
        if direction == .down {
            controller?.niriLayoutHandler.focusWindowDownOrTopInNiri()
        } else if direction == .up {
            controller?.niriLayoutHandler.focusWindowUpOrBottomInNiri()
        }
    }

    func toggleFullscreen() {
        controller?.niriLayoutHandler.toggleFullscreen()
    }

    private func moveWindowInNiri(direction: Direction) -> WindowMoveOutcome {
        controller?.niriLayoutHandler.moveWindow(direction: direction) ?? .blocked
    }

    func toggleNativeFullscreenForFocused() {
        guard let controller else { return }
        let setFullscreen = nativeFullscreenSetter ?? { axRef, fullscreen in
            AXWindowService.setNativeFullscreen(axRef, fullscreen: fullscreen)
        }
        let isFullscreen = nativeFullscreenStateProvider ?? { axRef in
            AXWindowService.isFullscreen(axRef)
        }

        if let token = controller.workspaceManager.selectedManagedToken,
           let entry = controller.workspaceManager.entry(for: token),
           !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        {
            guard let axRef = entry.axRef else { return }
            if isFullscreen(axRef) {
                applyNativeFullscreenExit(token, axRef: axRef, controller: controller, setter: setFullscreen)
                return
            }

            guard controller.workspaceManager.requestNativeFullscreenEnter(token, in: entry.workspaceId) else {
                return
            }
            guard setFullscreen(axRef, true) else {
                controller.workspaceManager.restoreNativeFullscreenRecord(for: token)
                return
            }
            return
        }

        guard controller.workspaceManager.isAppFullscreenActive
            || controller.workspaceManager.hasPendingNativeFullscreenTransition
        else {
            return
        }

        let frontmostPid = frontmostAppPidProvider?() ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let frontmostToken = frontmostFocusedWindowTokenProvider?()
            ?? frontmostPid.flatMap { controller.axEventHandler.focusedWindowToken(for: $0) }
        guard let token = controller.workspaceManager.nativeFullscreenCommandTarget(frontmostToken: frontmostToken),
              let entry = controller.workspaceManager.entry(for: token),
              let axRef = entry.axRef,
              !controller.workspaceManager.isWindowSuppressedByMacOS(entry.token)
        else {
            return
        }

        applyNativeFullscreenExit(
            token,
            axRef: axRef,
            controller: controller,
            setter: setFullscreen
        )
    }

    private func applyNativeFullscreenExit(
        _ token: WindowToken,
        axRef: AXWindowRef,
        controller: WMController,
        setter: (AXWindowRef, Bool) -> Bool
    ) {
        guard controller.workspaceManager.requestNativeFullscreenExit(token) else { return }
        if !setter(axRef, false) {
            _ = controller.workspaceManager.markNativeFullscreenSuspended(token)
        }
    }

    private func currentLayoutType() -> LayoutType {
        guard let controller else { return .niri }
        guard let ws = controller.activeWorkspace() else { return .niri }
        return controller.settings.workspaces.layoutType(for: ws.name)
    }

    func activeWorkspaceForCommand(controller: WMController, on monitorId: Monitor.ID?) -> WorkspaceDescriptor? {
        if let monitorId { return controller.workspaceManager.activeWorkspaceOrFirst(on: monitorId) }
        return controller.activeWorkspace()
    }

    @discardableResult
    func setWorkspaceLayout(
        _: LayoutType,
        forWorkspaceNamed _: String? = nil,
        on _: Monitor.ID? = nil
    ) -> ExternalCommandResult {
        .noChange
    }
}

extension CommandHandler {
    enum Source: Equatable {
        case shortcut
        case ipc
        case shell(Monitor.ID)

        var originatingMonitor: Monitor.ID? {
            if case let .shell(monitor) = self { return monitor }
            return nil
        }
    }

    private func performMove(
        _ direction: Direction,
        controller: WMController,
        widening changeStart: inout NiriLayoutChangeStart?
    ) -> ExternalCommandResult {
        switch moveWindow(direction: direction) {
        case .movedWithinWorkspace:
            return .executed
        case .atWorkspaceEdge where controller.settings.focus.moveCrossesMonitorAtEdge:
            changeStart = controller.niriLayoutHandler.coveringEveryNiriWorkspace(changeStart)
            return controller.workspaceNavigationHandler.moveWindowAcrossMonitorAtEdge(direction: direction)
        case .atWorkspaceEdge,
             .blocked:
            return .noChange
        }
    }

    private func openApp(_ bundleID: String, controller: WMController) -> ExternalCommandResult {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return .notFound
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
        return .executed
    }
}
