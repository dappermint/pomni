// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import PomniIPC

struct AdmissionRetryProposal {
    let expectedToken: WindowToken?
    let axRef: AXWindowRef?
    let reason: WindowAdmissionPendingReason
    let trigger: AdmissionRetryTrigger
    let preparedSubscriptionRetainContribution: Int
}

struct DeferredCreateAssessment {
    let token: WindowToken
    let bundleId: String?
    let mode: TrackedWindowMode?
    let factsAreDeferred: Bool
    let facts: WindowRuleFacts
    let entry: WindowState?

    init(
        token: WindowToken,
        bundleId: String?,
        mode: TrackedWindowMode?,
        factsAreDeferred: Bool = false,
        facts: WindowRuleFacts,
        entry: WindowState?
    ) {
        self.token = token
        self.bundleId = bundleId
        self.mode = mode
        self.factsAreDeferred = factsAreDeferred
        self.facts = facts
        self.entry = entry
    }
}

struct WindowReadmissionTarget {
    let workspaceId: WorkspaceDescriptor.ID
    let mode: TrackedWindowMode
    let ruleEffects: ManagedWindowRuleEffects
}

enum Direction: String, Codable {
    case left, right, up, down

    var displayName: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .up: "Up"
        case .down: "Down"
        }
    }

    func primaryStep(for orientation: Monitor.Orientation) -> Int? {
        switch orientation {
        case .horizontal:
            switch self {
            case .right: 1
            case .left: -1
            case .up,
                 .down: nil
            }
        case .vertical:
            switch self {
            case .up: 1
            case .down: -1
            case .left,
                 .right: nil
            }
        }
    }

    func secondaryStep(for orientation: Monitor.Orientation) -> Int? {
        switch orientation {
        case .horizontal:
            switch self {
            case .up: 1
            case .down: -1
            case .left,
                 .right: nil
            }
        case .vertical:
            switch self {
            case .right: 1
            case .left: -1
            case .up,
                 .down: nil
            }
        }
    }
}

enum WindowMoveOutcome {
    case movedWithinWorkspace
    case atWorkspaceEdge
    case blocked
}

extension ScrollModifierKey {
    var cgEventFlag: CGEventFlags {
        switch self {
        case .optionShift: [.maskAlternate, .maskShift]
        case .controlShift: [.maskControl, .maskShift]
        case .commandShift: [.maskCommand, .maskShift]
        case .controlOptionShift: [.maskControl, .maskAlternate, .maskShift]
        case .optionCommandShift: [.maskAlternate, .maskCommand, .maskShift]
        case .controlCommandShift: [.maskControl, .maskCommand, .maskShift]
        case .controlOptionCommandShift: [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        }
    }
}

extension AXEventHandler {
    struct ManagedReplacementKey: Hashable {
        let pid: pid_t
        let workspaceId: WorkspaceDescriptor.ID
    }

    enum ManagedReplacementCorrelationPolicy {
        case structural

        var graceDelay: Duration {
            switch self {
            case .structural: .milliseconds(150)
            }
        }
    }

    struct PendingManagedCreate {
        let sequence: UInt64
        let candidate: PreparedCreate
        let focusedActivation: PendingFocusedManagedActivation?
    }

    struct PendingManagedDestroy {
        let sequence: UInt64
        var candidate: PreparedDestroy
    }

    enum PendingManagedReplacementEvent {
        case create(PendingManagedCreate)
        case destroy(PendingManagedDestroy)

        var sequence: UInt64 {
            switch self {
            case let .create(create): create.sequence
            case let .destroy(destroy): destroy.sequence
            }
        }
    }

    struct PendingManagedReplacementBurst {
        let policy: ManagedReplacementCorrelationPolicy
        let firstEventUptime: TimeInterval
        private(set) var creates: [PendingManagedCreate] = []
        private(set) var destroys: [PendingManagedDestroy] = []

        @discardableResult
        mutating func append(create: PendingManagedCreate) -> Bool {
            guard !creates.contains(where: { $0.candidate.token == create.candidate.token }) else { return false }
            creates.append(create)
            return true
        }

        mutating func append(destroy: PendingManagedDestroy) {
            guard let index = destroys.firstIndex(where: { $0.candidate.token == destroy.candidate.token }) else {
                destroys.append(destroy)
                return
            }
            if let destroyed = destroy.candidate.destroyedAXWindow {
                destroys[index].candidate.destroyedAXWindow = destroyed
            }
            if destroy.candidate.evidence == .windowClosed {
                destroys[index].candidate.evidence = .windowClosed
            }
        }

        var orderedEvents: [PendingManagedReplacementEvent] {
            let events = creates.map(PendingManagedReplacementEvent.create) + destroys
                .map(PendingManagedReplacementEvent.destroy)
            return events.sorted { $0.sequence < $1.sequence }
        }

        func orderedEvents(excludingSequences sequences: Set<UInt64>) -> [PendingManagedReplacementEvent] {
            orderedEvents.filter { !sequences.contains($0.sequence) }
        }
    }

    struct MatchedManagedReplacementPair {
        let destroy: PendingManagedDestroy
        let create: PendingManagedCreate

        var excludedSequences: Set<UInt64> {
            [destroy.sequence, create.sequence]
        }
    }
}

struct ManagedReplacementCandidateFacts {
    let bundleId: String?
    let mode: TrackedWindowMode
    let facts: WindowRuleFacts
}

struct CapturedWindowServerInventory {
    let infoByWindowId: [Int: WindowServerInfo]
    let authoritativeWindowIds: Set<Int>?
    let authoritativePIDs: Set<pid_t>?

    init(
        infoByWindowId: [Int: WindowServerInfo],
        authoritativeWindowIds: Set<Int>? = nil,
        authoritativePIDs: Set<pid_t>? = nil
    ) {
        self.infoByWindowId = infoByWindowId
        self.authoritativeWindowIds = authoritativeWindowIds
        self.authoritativePIDs = authoritativePIDs
    }
}

extension AXEventHandler {
    enum StructuralReplacementMatchSource {
        case pendingDestroy
        case liveInvisible
    }

    struct StructuralReplacementMatch {
        let token: WindowToken
        let workspaceId: WorkspaceDescriptor.ID
        let source: StructuralReplacementMatchSource
    }
}

struct ManagedWindowIdentityRebind {
    let oldWindow: AXManagedWindowIdentity
    let newWindow: AXManagedWindowIdentity
    let managedReplacementMetadata: ManagedReplacementMetadata?
    let admissionHints: ManagedWindowAdmissionHints?
    let sizeConstraints: WindowSizeConstraints?
    var minimizedAttribute: Bool?
}

@MainActor
struct MonitorConfigurationHandler {
    private weak var controller: WMController?
    private let inventory: NativeSpaceInventoryController
    private var displayObserver: DisplayConfigurationObserver?
    var currentMonitorsProvider: @MainActor () -> [Monitor] = { Monitor.current() }

    init(controller: WMController, inventory: NativeSpaceInventoryController) {
        self.controller = controller
        self.inventory = inventory
    }

    mutating func stopObserving() {
        displayObserver = nil
    }

    mutating func startObserving() {
        guard let controller else { return }
        let observer = DisplayConfigurationObserver(
            initialMonitors: controller.workspaceManager.monitors,
            monitorSampler: currentMonitorsProvider
        )
        observer.setEventHandler { event in
            EventIntake.post(.display(event))
        }
        displayObserver = observer
        observer.sampleNow()
    }

    func handle(_ event: DisplayConfigurationObserver.DisplayEvent) {
        let currentMonitors = currentMonitorsProvider()
        if case let .disconnected(monitorId) = event,
           Monitor.isUsableConfiguration(currentMonitors),
           !currentMonitors.contains(where: { $0.id == monitorId })
        {
            handleMonitorDisconnect(monitorId: monitorId)
        }
        applyMonitorConfigurationChanged(currentMonitors: currentMonitors)
    }

    private func handleMonitorDisconnect(monitorId: Monitor.ID) {
        guard let controller else { return }
        controller.layoutRefreshController.cleanupForMonitorDisconnect(
            displayId: monitorId.displayId,
            migrateAnimations: false
        )

        controller.workspaceManager.withEngineMutationScope {
            controller.niriEngine?.cleanupRemovedMonitor(monitorId)
        }
    }

    @discardableResult
    func refreshForServiceStart(currentMonitors: [Monitor]) -> Bool {
        guard let controller else { return false }
        guard Monitor.isUsableConfiguration(currentMonitors) else { return false }
        guard controller.workspaceManager.monitors != currentMonitors else { return false }
        controller.workspaceManager.applyMonitorConfigurationChange(currentMonitors)
        return true
    }

    func applyMonitorConfigurationChanged(
        currentMonitors: [Monitor],
        performPostUpdateActions: Bool = true
    ) {
        guard let controller else { return }
        guard Monitor.isUsableConfiguration(currentMonitors) else {
            if performPostUpdateActions {
                inventory.schedule(reason: .monitorConfigurationChanged)
            }
            return
        }

        let topologyChanged = controller.workspaceManager.monitors != currentMonitors
        if topologyChanged {
            controller.axEventHandler.frameObservations.parkedWindowGeometryRevision &+= 1
        }
        controller.workspaceManager.applyMonitorConfigurationChange(currentMonitors)
        controller.resetMouseWarpTransientState()
        controller.syncMouseWarpPolicy(for: controller.workspaceManager.monitors)
        if topologyChanged {
            controller.publishDisplayChanged()
        }
        guard performPostUpdateActions else { return }

        controller.syncMonitorsToNiriEngine()
        controller.surfaceReconciler.noteWorldChanged()

        let focusedWsId = controller.workspaceManager.selectedManagedToken
            .flatMap { controller.workspaceManager.workspace(for: $0) }
        controller.workspaceManager.garbageCollectUnusedWorkspaces(focusedWorkspaceId: focusedWsId)

        inventory.schedule(reason: .monitorConfigurationChanged)
    }
}

struct RunningAppInfo: Identifiable {
    let id: String
    let pid: pid_t?
    let bundleId: String?
    let appName: String
    let icon: NSImage?
    let windowSize: CGSize

    var trackedWindowSize: CGSize? {
        guard windowSize.width > 0, windowSize.height > 0 else { return nil }
        return windowSize
    }
}

struct TrackedAppGroups {
    struct App {
        let token: WindowToken
        let bundleId: String?
        let displayName: String
        let hasName: Bool
    }

    private enum Identity: Hashable {
        case bundle(String)
        case process(pid_t)
    }

    private var seen: Set<Identity> = []
    private var visitedProcesses: Set<pid_t> = []
    private var tokens: [WindowToken] = []
    private(set) var apps: [App] = []
    private(set) var order: [Int] = []
    private var mergedOrder: [Int] = []

    @MainActor
    mutating func collect(
        windows: WindowModel.ReadView, cache: AppInfoCache, liveIcon: ((WindowToken, NSImage?) -> Void)? = nil
    ) {
        seen.removeAll(keepingCapacity: true)
        visitedProcesses.removeAll(keepingCapacity: true)
        apps.removeAll(keepingCapacity: true)
        windows.collectStandardWindowTokens(into: &tokens)
        for token in tokens {
            if let liveIcon {
                let info = cache.info(for: token.pid)
                if append(token, bundleId: info?.bundleId, name: info?.name) { liveIcon(token, info?.icon) }
            } else {
                guard visitedProcesses.insert(token.pid).inserted else { continue }
                cache.withCachedIdentity(for: token.pid) { bundleId, name in
                    _ = append(token, bundleId: bundleId, name: name)
                }
            }
        }
        order.removeAll(keepingCapacity: true)
        order.append(contentsOf: apps.indices)
        var runLength = 1
        while runLength < order.count {
            mergeOrder(runLength: runLength)
            swap(&order, &mergedOrder)
            runLength *= 2
        }
    }

    static func key(bundleId: String?, pid: pid_t) -> String {
        bundleId ?? "pid:\(pid)"
    }

    private mutating func append(
        _ token: WindowToken, bundleId: borrowing String?, name: borrowing String?
    ) -> Bool {
        let identity = (copy bundleId).map(Identity.bundle) ?? .process(token.pid)
        guard seen.insert(identity).inserted else { return false }
        apps.append(App(
            token: token, bundleId: copy bundleId, displayName: (copy name) ?? "Unknown", hasName: name != nil
        ))
        return true
    }

    private mutating func mergeOrder(runLength: Int) {
        mergedOrder.removeAll(keepingCapacity: true)
        mergedOrder.reserveCapacity(order.count)
        let apps = apps.span
        let indices = order.span
        for start in stride(from: 0, to: indices.count, by: runLength * 2) {
            let middle = min(start + runLength, indices.count)
            let end = min(middle + runLength, indices.count)
            var left = start
            var right = middle
            while left < middle, right < end {
                if apps[indices[right]].displayName < apps[indices[left]].displayName {
                    mergedOrder.append(indices[right])
                    right += 1
                } else {
                    mergedOrder.append(indices[left])
                    left += 1
                }
            }
            for index in left ..< middle { mergedOrder.append(indices[index]) }
            for index in right ..< end { mergedOrder.append(indices[index]) }
        }
    }
}

enum RunningAppInventory {
    @MainActor
    static func rulePickerCandidates(
        trackedApplications: [RunningAppInfo],
        runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications
    ) -> [RunningAppInfo] {
        let systemApplications = runningApplications.compactMap { app -> RunningAppInfo? in
            guard app.activationPolicy == .regular else { return nil }
            let bundleId = app.bundleIdentifier
            return RunningAppInfo(
                id: bundleId ?? "pid:\(app.processIdentifier)",
                pid: app.processIdentifier,
                bundleId: bundleId,
                appName: app.localizedName
                    ?? app.executableURL?.deletingPathExtension().lastPathComponent
                    ?? bundleId
                    ?? "Process \(app.processIdentifier)",
                icon: app.icon,
                windowSize: .zero
            )
        }
        return merge(systemApplications: systemApplications, trackedApplications: trackedApplications)
    }

    static func merge(
        systemApplications: [RunningAppInfo],
        trackedApplications: [RunningAppInfo]
    ) -> [RunningAppInfo] {
        var applicationsById: [String: RunningAppInfo] = [:]
        for application in systemApplications where applicationsById[application.id] == nil {
            applicationsById[application.id] = application
        }
        let applicationIdByPidId = Dictionary(
            uniqueKeysWithValues: systemApplications.compactMap { app in
                app.pid.map { ("pid:\($0)", app.id) }
            }
        )

        for tracked in trackedApplications {
            let id = applicationsById[tracked.id] != nil
                ? tracked.id
                : applicationIdByPidId[tracked.id] ?? tracked.id
            guard let system = applicationsById[id] else {
                applicationsById[id] = tracked
                continue
            }
            applicationsById[id] = RunningAppInfo(
                id: id,
                pid: tracked.pid ?? system.pid,
                bundleId: tracked.bundleId ?? system.bundleId,
                appName: tracked.appName == "Unknown" ? system.appName : tracked.appName,
                icon: tracked.icon ?? system.icon,
                windowSize: tracked.windowSize
            )
        }

        return applicationsById.values.sorted {
            let nameOrder = $0.appName.localizedStandardCompare($1.appName)
            return nameOrder == .orderedSame ? $0.id < $1.id : nameOrder == .orderedAscending
        }
    }
}

struct InitialTabAnchor: Equatable {
    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    var activatingPID: pid_t?
}

struct WindowCreatePlacementContext: Equatable {
    let nativeSpaceMonitorId: Monitor.ID?
    let pendingFocusedWorkspaceId: WorkspaceDescriptor.ID?
    let pendingFocusedMonitorId: Monitor.ID?
    let focusedWorkspaceId: WorkspaceDescriptor.ID?
    let focusedMonitorId: Monitor.ID?
    let interactionWorkspaceId: WorkspaceDescriptor.ID?
    let interactionMonitorId: Monitor.ID?
    let createdAt: Date
    var initialPlacementAnchor: InitialTabAnchor?
}

@MainActor
struct WindowEngineTransfer {
    let token: WindowToken
    let sourceWorkspaceId: WorkspaceDescriptor.ID?
    let targetWorkspaceId: WorkspaceDescriptor.ID
    let placement: NiriColumnPlacement?

    init(
        token: WindowToken,
        sourceWorkspaceId sourceWsId: WorkspaceDescriptor.ID?,
        targetWorkspaceId targetWsId: WorkspaceDescriptor.ID,
        placement: NiriColumnPlacement? = nil,
        controller _: WMController
    ) {
        self.token = token
        sourceWorkspaceId = sourceWsId
        targetWorkspaceId = targetWsId
        self.placement = placement
    }
}

struct WindowEngineTransferProgress {
    var newSourceFocusToken: WindowToken?
    var movedWithNiri = false
}

enum WorkspaceTargetAction: Equatable, Sendable {
    case focus
    case moveToMonitor(Direction, force: Bool)
    case rename(String)

    var hasValidArguments: Bool {
        guard case let .rename(displayName) = self else { return true }
        return !displayName.contains(where: \.isNewline)
    }
}

extension WMController {
    func performWorkspaceTargetAction(
        _ action: WorkspaceTargetAction,
        onWorkspaceNamed rawWorkspaceID: String
    ) -> ExternalCommandResult {
        switch action {
        case .focus:
            if let currentWorkspace = activeWorkspace(),
               currentWorkspace.name == rawWorkspaceID,
               workspaceNavigationHandler.canSkipSwitch(toVisibleWorkspace: currentWorkspace.id)
            {
                return .noChange
            }
            return windowActionHandler.focusWorkspaceFromBar(named: rawWorkspaceID) ? .executed : .notFound
        case let .moveToMonitor(direction, force):
            guard let workspaceId = workspaceManager.workspaceId(for: rawWorkspaceID, createIfMissing: false),
                  let outcome = workspaceNavigationHandler.moveWorkspaceToMonitor(
                      workspaceId,
                      direction: direction,
                      force: force
                  )
            else {
                return .notFound
            }
            return switch outcome.status {
            case .executed: .executed
            case .conflict: .workspaceAssignmentConflict
            case .stateConflict: .workspaceStateConflict
            case .notFound: .notFound
            }
        case let .rename(displayName):
            return setWorkspaceDisplayName(displayName, forWorkspaceNamed: rawWorkspaceID)
        }
    }
}
