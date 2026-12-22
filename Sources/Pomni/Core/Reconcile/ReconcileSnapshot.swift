// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Darwin
import Foundation

enum WindowLifecyclePhase: String, Codable, Equatable {
    case tiled
    case floating
    case hidden
    case offscreen
    case replacing
    case nativeFullscreen
    case destroyed
}

struct ObservedWindowState: Equatable {
    var frame: CGRect?
    var workspaceId: WorkspaceDescriptor.ID?
    var monitorId: Monitor.ID?
    var isVisible: Bool
    var isNativeFullscreen: Bool
    var isMinimized = false
    var isNativeWithdrawn = false

    var isNativeSuppressed: Bool {
        isMinimized || isNativeWithdrawn
    }

    static func initial(
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?
    ) -> ObservedWindowState {
        ObservedWindowState(
            frame: nil,
            workspaceId: workspaceId,
            monitorId: monitorId,
            isVisible: true,
            isNativeFullscreen: false
        )
    }
}

struct DesiredWindowState: Equatable {
    var workspaceId: WorkspaceDescriptor.ID?
    var monitorId: Monitor.ID?
    var disposition: TrackedWindowMode?
    var floatingFrame: CGRect?
    var rescueEligible: Bool

    static func initial(
        workspaceId: WorkspaceDescriptor.ID,
        monitorId: Monitor.ID?,
        disposition: TrackedWindowMode
    ) -> DesiredWindowState {
        DesiredWindowState(
            workspaceId: workspaceId,
            monitorId: monitorId,
            disposition: disposition,
            floatingFrame: nil,
            rescueEligible: disposition == .floating
        )
    }

    var summary: String {
        var parts: [String] = []
        if let workspaceId {
            parts.append("workspace=\(workspaceId.uuidString)")
        }
        if let disposition {
            parts.append("mode=\(disposition)")
        }
        if rescueEligible {
            parts.append("rescue=true")
        }
        return parts.joined(separator: ",")
    }
}

struct DisplayFingerprint: Hashable, Equatable, Codable, Sendable {
    let displayUUID: String?
    let displayId: CGDirectDisplayID
    let name: String
    let anchorPoint: CGPoint
    let frameSize: CGSize

    init(monitor: Monitor) {
        displayUUID = monitor.displayUUID
        displayId = monitor.displayId
        name = monitor.name
        anchorPoint = monitor.workspaceAnchorPoint
        frameSize = monitor.frame.size
    }

    private enum CodingKeys: String, CodingKey {
        case displayUUID, displayId, name, anchorPoint, frameSize
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayUUID = try DisplayUUID.decode(from: container, forKey: .displayUUID)
        displayId = try container.decode(CGDirectDisplayID.self, forKey: .displayId)
        name = try container.decode(String.self, forKey: .name)
        anchorPoint = try container.decode(CGPoint.self, forKey: .anchorPoint)
        frameSize = try container.decode(CGSize.self, forKey: .frameSize)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(displayUUID, forKey: .displayUUID)
        try container.encode(displayId, forKey: .displayId)
        try container.encode(name, forKey: .name)
        try container.encode(anchorPoint, forKey: .anchorPoint)
        try container.encode(frameSize, forKey: .frameSize)
    }
}

struct TopologyProfile: Hashable, Equatable, Codable, Sendable {
    let displays: [DisplayFingerprint]

    init(monitors: [Monitor]) {
        self.init(sortedMonitors: Monitor.sortedByPosition(monitors))
    }

    init(sortedMonitors: [Monitor]) {
        displays = sortedMonitors.map(DisplayFingerprint.init)
    }

    func containsDisplay(_ displayId: CGDirectDisplayID) -> Bool {
        for index in displays.indices where displays[index].displayId == displayId {
            return true
        }
        return false
    }
}

struct RestoreIntent: Equatable {
    let topologyProfile: TopologyProfile
    var workspaceId: WorkspaceDescriptor.ID
    var preferredMonitor: DisplayFingerprint?
    var floatingFrame: CGRect?
    var normalizedFloatingOrigin: CGPoint?
    var restoreToFloating: Bool
    var rescueEligible: Bool
    var niriPlacement: PersistedNiriPlacement?
    var detachedNiriContainerSizingState: NiriContainerSizingState?
    var detachedNiriSizingIsSavedWidth = false
}

enum ReplacementCorrelation {
    enum Reason: String, Equatable {
        case managedReplacement
        case nativeFullscreen
        case manualRekey
    }
}

struct ReconcileWindowSnapshot: Equatable {
    let token: WindowToken
    let workspaceId: WorkspaceDescriptor.ID
    let mode: TrackedWindowMode
    let lifecyclePhase: WindowLifecyclePhase
    let observedState: ObservedWindowState
    let desiredState: DesiredWindowState
    let restoreWorkspaceId: WorkspaceDescriptor.ID?
    let lifetimeAuthority: ManagedWindowLifetimeAuthority

    init(
        token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        lifecyclePhase: WindowLifecyclePhase,
        observedState: ObservedWindowState,
        desiredState: DesiredWindowState,
        restoreWorkspaceId: WorkspaceDescriptor.ID?,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory
    ) {
        self.token = token
        self.workspaceId = workspaceId
        self.mode = mode
        self.lifecyclePhase = lifecyclePhase
        self.observedState = observedState
        self.desiredState = desiredState
        self.restoreWorkspaceId = restoreWorkspaceId
        self.lifetimeAuthority = lifetimeAuthority
    }
}

struct ReconcileSnapshot: Equatable {
    let topologyProfile: TopologyProfile
    let focusSession: FocusSessionSnapshot
    let windows: [ReconcileWindowSnapshot]
    var viewports: [WorkspaceDescriptor.ID: ViewportState] = [:]
    var layouts: [WorkspaceDescriptor.ID: LayoutTopology] = [:]

    var selectedManagedToken: WindowToken? {
        focusSession.selectedManagedToken
    }

    var nativeManagedFocusToken: WindowToken? {
        focusSession.nativeFocusOwner.managedToken
    }

    var interactionMonitorId: Monitor.ID? {
        focusSession.interactionMonitorId
    }

    var previousInteractionMonitorId: Monitor.ID? {
        focusSession.previousInteractionMonitorId
    }
}

enum FocusPolicyLeaseOwner: String, Equatable {
    case foreignTransientUI = "foreign_transient_ui"
    case nativeMenu = "native_menu"
    case statusPanel = "status_panel"
    case workspaceBarRename = "workspace_bar_rename"
    case windowCloseFocusRecovery = "window_close_focus_recovery"
    case nativeAppSwitch = "native_app_switch"
}

struct FocusPolicyLease: Equatable {
    let owner: FocusPolicyLeaseOwner
    let reason: String
    let expiresAt: Date?
}

enum FocusPolicyRequest: Equatable {
    case managedAppActivation(source: ActivationEventSource)
    case managedFocusRecovery
    case windowFronting
}

struct FocusPolicyDecision: Equatable {
    let allowsFocusChange: Bool
    let reason: String?

    static let allow = FocusPolicyDecision(allowsFocusChange: true, reason: nil)

    static func deny(reason: String) -> FocusPolicyDecision {
        FocusPolicyDecision(allowsFocusChange: false, reason: reason)
    }
}

@MainActor
final class FocusPolicyEngine {
    private static let effectiveLeasePriority: [FocusPolicyLeaseOwner] = [
        .foreignTransientUI,
        .nativeMenu,
        .statusPanel,
        .workspaceBarRename,
        .windowCloseFocusRecovery,
        .nativeAppSwitch
    ]

    private let nowProvider: () -> Date
    private var leasesByOwner: [FocusPolicyLeaseOwner: FocusPolicyLease] = [:]
    private var leaseIntentIds: [FocusPolicyLeaseOwner: IntentID] = [:]
    private var activeLeaseStorage: FocusPolicyLease?
    var activeLease: FocusPolicyLease? {
        activeLeaseStorage
    }

    var onLeaseChanged: ((FocusPolicyLease?) -> Void)?
    weak var intentLedger: IntentLedger?
    weak var deadlineWheel: DeadlineWheel?

    init(nowProvider: @escaping () -> Date = Date.init) {
        self.nowProvider = nowProvider
    }

    func hasLease(owner: FocusPolicyLeaseOwner) -> Bool {
        leasesByOwner[owner] != nil
    }

    func beginLease(
        owner: FocusPolicyLeaseOwner,
        reason: String,
        duration: TimeInterval? = 0.35,
        notify: Bool = true
    ) {
        let expiresAt = duration.map { nowProvider().addingTimeInterval($0) }
        let lease = FocusPolicyLease(
            owner: owner,
            reason: reason,
            expiresAt: expiresAt
        )
        leasesByOwner[owner] = lease
        retireLeaseIntent(owner: owner) { intentLedger?.supersede(id: $0) }
        if let duration, let intentLedger, let deadlineWheel {
            let intent = intentLedger.registerFocusPolicyLease(owner: owner)
            leaseIntentIds[owner] = intent.id
            deadlineWheel.schedule(intentId: intent.id, after: .seconds(duration))
        }
        reconcileActiveLease(notify: notify)
    }

    func endLease(owner: FocusPolicyLeaseOwner, notify: Bool = true) {
        retireLeaseIntent(owner: owner) { intentLedger?.cancel(id: $0) }
        guard leasesByOwner.removeValue(forKey: owner) != nil else { return }
        reconcileActiveLease(notify: notify)
    }

    func handleLeaseDeadlineExpired(owner: FocusPolicyLeaseOwner, intentId: IntentID) {
        guard leaseIntentIds[owner] == intentId else { return }
        leaseIntentIds.removeValue(forKey: owner)
        guard leasesByOwner.removeValue(forKey: owner) != nil else { return }
        reconcileActiveLease(notify: shouldNotifyExpiredLeaseChange(owner: owner))
    }

    func evaluate(_ request: FocusPolicyRequest) -> FocusPolicyDecision {
        switch request {
        case let .managedAppActivation(source):
            if let menuLease = leasesByOwner[.nativeMenu], !source.isAuthoritative {
                return .deny(reason: menuLease.reason)
            }
            return .allow
        case .managedFocusRecovery:
            guard let lease = leasesByOwner[.statusPanel] else { return .allow }
            return .deny(reason: lease.reason)
        case .windowFronting:
            guard let lease = leasesByOwner[.foreignTransientUI] else { return .allow }
            return .deny(reason: lease.reason)
        }
    }

    private func retireLeaseIntent(
        owner: FocusPolicyLeaseOwner,
        _ retire: (IntentID) -> Intent?
    ) {
        guard let intentId = leaseIntentIds.removeValue(forKey: owner) else { return }
        _ = retire(intentId)
        deadlineWheel?.cancel(intentId: intentId)
    }

    private func shouldNotifyExpiredLeaseChange(owner: FocusPolicyLeaseOwner) -> Bool {
        owner != .windowCloseFocusRecovery
    }

    private func reconcileActiveLease(notify: Bool) {
        let nextLease = effectiveLease()
        guard nextLease != activeLeaseStorage else { return }
        activeLeaseStorage = nextLease
        if notify {
            onLeaseChanged?(nextLease)
        }
    }

    private func effectiveLease() -> FocusPolicyLease? {
        for owner in Self.effectiveLeasePriority {
            if let lease = leasesByOwner[owner] {
                return lease
            }
        }
        return nil
    }
}

struct PendingManagedFocusSnapshot: Equatable {
    var token: WindowToken?
    var workspaceId: WorkspaceDescriptor.ID?
    var monitorId: Monitor.ID?
    var requestId: UInt64?

    static let empty = PendingManagedFocusSnapshot(
        token: nil,
        workspaceId: nil,
        monitorId: nil,
        requestId: nil
    )
}

struct MonitorSession: Equatable {
    var visibleWorkspaceId: WorkspaceDescriptor.ID?
    var previousVisibleWorkspaceId: WorkspaceDescriptor.ID?
}

struct ExternalFocusIdentity: Equatable, Sendable {
    let pid: pid_t?
    let windowId: Int?
    let verifiedManagedParentToken: WindowToken?
    let modalParentToken: WindowToken?

    init(
        pid: pid_t?,
        windowId: Int?,
        verifiedManagedParentToken: WindowToken? = nil,
        modalParentToken: WindowToken? = nil
    ) {
        self.pid = pid
        self.windowId = windowId
        let exact = pid != nil && windowId != nil
        self.verifiedManagedParentToken = exact ? verifiedManagedParentToken : nil
        self.modalParentToken = exact && verifiedManagedParentToken == nil ? modalParentToken : nil
    }

    var parentToken: WindowToken? {
        verifiedManagedParentToken ?? modalParentToken
    }

    var exactToken: WindowToken? {
        guard let pid, let windowId else { return nil }
        return WindowToken(pid: pid, windowId: windowId)
    }

    func downgradingToPIDOnly() -> ExternalFocusIdentity {
        ExternalFocusIdentity(pid: pid, windowId: nil)
    }

    func clearingVerifiedManagedParent() -> ExternalFocusIdentity {
        guard parentToken != nil else { return self }
        return ExternalFocusIdentity(pid: pid, windowId: windowId)
    }

    func rekeying(from oldToken: WindowToken, to newToken: WindowToken) -> ExternalFocusIdentity {
        let rekeysExternalToken = exactToken == oldToken
        let keepsParent = !rekeysExternalToken && parentToken != oldToken
        return ExternalFocusIdentity(
            pid: rekeysExternalToken ? newToken.pid : pid,
            windowId: rekeysExternalToken ? newToken.windowId : windowId,
            verifiedManagedParentToken: keepsParent ? verifiedManagedParentToken : nil,
            modalParentToken: keepsParent ? modalParentToken : nil
        )
    }

    func removingManagedToken(_ token: WindowToken) -> ExternalFocusIdentity {
        if exactToken == token || parentToken == token {
            return clearingVerifiedManagedParent()
        }
        return self
    }
}

enum NativeFocusOwner: Equatable, Sendable {
    case managed(WindowToken)
    case external(ExternalFocusIdentity)
    case ownedSurface
    case none

    static func external(
        pid: pid_t?,
        windowId: Int?,
        verifiedManagedParentToken: WindowToken? = nil,
        modalParentToken: WindowToken? = nil
    ) -> NativeFocusOwner {
        .external(
            ExternalFocusIdentity(
                pid: pid,
                windowId: windowId,
                verifiedManagedParentToken: verifiedManagedParentToken,
                modalParentToken: modalParentToken
            )
        )
    }

    var managedToken: WindowToken? {
        guard case let .managed(token) = self else { return nil }
        return token
    }

    var externalToken: WindowToken? {
        externalIdentity?.exactToken
    }

    var externalIdentity: ExternalFocusIdentity? {
        guard case let .external(identity) = self else { return nil }
        return identity
    }

    var isExternal: Bool {
        if case .external = self {
            return true
        }
        return false
    }
}

struct FocusSessionSnapshot: Equatable {
    var selectedManagedToken: WindowToken?
    var nativeFocusOwner: NativeFocusOwner = .none
    var pendingManagedFocus: PendingManagedFocusSnapshot = .empty
    var lastTiledFocusedByWorkspace: [WorkspaceDescriptor.ID: WindowToken] = [:]
    var lastFloatingFocusedByWorkspace: [WorkspaceDescriptor.ID: WindowToken] = [:]
    var lastFocusedByWorkspace: [WorkspaceDescriptor.ID: WindowToken] = [:]
    var lastTiledFocusedToken: WindowToken?
    var tiledFocusHistory: [WindowToken] = []
    var windowFocusHistory: [WindowToken] = []
    var focusLease: FocusPolicyLease?
    var suppressedFocusToken: WindowToken?
    var systemModalFocusToken: WindowToken?
    var interactionMonitorId: Monitor.ID?
    var previousInteractionMonitorId: Monitor.ID?
}

extension FocusSessionSnapshot {
    mutating func recordWindowFocus(_ token: WindowToken) {
        guard windowFocusHistory.first != token else { return }
        windowFocusHistory.removeAll { $0 == token }
        windowFocusHistory.insert(token, at: 0)
    }

    @discardableResult
    mutating func recordTiledFocus(_ token: WindowToken) -> Bool {
        var unchanged = tiledFocusHistory.count <= 32 && tiledFocusHistory.first == token
        if unchanged {
            var index = 1
            while index < tiledFocusHistory.count {
                if tiledFocusHistory[index] == token {
                    unchanged = false
                    break
                }
                index += 1
            }
        }
        lastTiledFocusedToken = token
        guard !unchanged else { return false }
        tiledFocusHistory.removeAll { $0 == token }
        tiledFocusHistory.insert(token, at: 0)
        if tiledFocusHistory.count > 32 {
            tiledFocusHistory.removeLast(tiledFocusHistory.count - 32)
        }
        return true
    }

    @discardableResult
    mutating func rememberFocus(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode
    ) -> Bool {
        var changed = false
        if lastFocusedByWorkspace[workspaceId] != token {
            lastFocusedByWorkspace[workspaceId] = token
            changed = true
        }
        return rememberFocusFallback(token, in: workspaceId, mode: mode) || changed
    }

    @discardableResult
    mutating func rememberFocusFallback(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode
    ) -> Bool {
        guard focusFallbackToken(in: workspaceId, mode: mode) != token else { return false }
        switch mode {
        case .tiling:
            lastTiledFocusedByWorkspace[workspaceId] = token
        case .floating:
            lastFloatingFocusedByWorkspace[workspaceId] = token
        }
        return true
    }

    func focusFallbackToken(
        in workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode
    ) -> WindowToken? {
        switch mode {
        case .tiling:
            lastTiledFocusedByWorkspace[workspaceId]
        case .floating:
            lastFloatingFocusedByWorkspace[workspaceId]
        }
    }

    @discardableResult
    mutating func clearRememberedFocus(
        _ token: WindowToken,
        workspaceId: WorkspaceDescriptor.ID?
    ) -> Bool {
        var changed = false

        if lastTiledFocusedToken == token {
            lastTiledFocusedToken = nil
            changed = true
        }
        let previousHistoryCount = tiledFocusHistory.count
        tiledFocusHistory.removeAll { $0 == token }
        if tiledFocusHistory.count != previousHistoryCount {
            changed = true
        }
        let previousWindowHistoryCount = windowFocusHistory.count
        windowFocusHistory.removeAll { $0 == token }
        if windowFocusHistory.count != previousWindowHistoryCount {
            changed = true
        }

        if let workspaceId {
            if lastTiledFocusedByWorkspace[workspaceId] == token {
                lastTiledFocusedByWorkspace[workspaceId] = nil
                changed = true
            }
            if lastFloatingFocusedByWorkspace[workspaceId] == token {
                lastFloatingFocusedByWorkspace[workspaceId] = nil
                changed = true
            }
            if lastFocusedByWorkspace[workspaceId] == token {
                lastFocusedByWorkspace[workspaceId] = nil
                changed = true
            }
            return changed
        }

        changed = Self.removeRememberedFocus(token, from: &lastTiledFocusedByWorkspace) || changed
        changed = Self.removeRememberedFocus(token, from: &lastFloatingFocusedByWorkspace) || changed
        changed = Self.removeRememberedFocus(token, from: &lastFocusedByWorkspace) || changed

        return changed
    }

    @discardableResult
    mutating func replaceRememberedFocus(from oldToken: WindowToken, to newToken: WindowToken) -> Bool {
        guard oldToken != newToken else { return false }
        var changed = false

        if lastTiledFocusedToken == oldToken {
            lastTiledFocusedToken = newToken
            changed = true
        }
        for index in tiledFocusHistory.indices where tiledFocusHistory[index] == oldToken {
            tiledFocusHistory[index] = newToken
            changed = true
        }
        if windowFocusHistory.contains(oldToken) {
            var seen: Set<WindowToken> = []
            windowFocusHistory = windowFocusHistory.map { $0 == oldToken ? newToken : $0 }
                .filter { seen.insert($0).inserted }
            changed = true
        }

        changed = Self.replaceRememberedFocus(
            from: oldToken,
            to: newToken,
            in: &lastTiledFocusedByWorkspace
        ) || changed
        changed = Self.replaceRememberedFocus(
            from: oldToken,
            to: newToken,
            in: &lastFloatingFocusedByWorkspace
        ) || changed
        changed = Self.replaceRememberedFocus(
            from: oldToken,
            to: newToken,
            in: &lastFocusedByWorkspace
        ) || changed

        return changed
    }

    @discardableResult
    mutating func reconcileRememberedFocus(
        afterModeChangeOf token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        to newMode: TrackedWindowMode
    ) -> Bool {
        var changed = false
        switch newMode {
        case .tiling:
            if lastFloatingFocusedByWorkspace[workspaceId] == token {
                lastFloatingFocusedByWorkspace[workspaceId] = nil
                changed = true
            }
        case .floating:
            if lastTiledFocusedByWorkspace[workspaceId] == token {
                lastTiledFocusedByWorkspace[workspaceId] = nil
                changed = true
            }
            if lastTiledFocusedToken == token {
                lastTiledFocusedToken = nil
                changed = true
            }
            let previousHistoryCount = tiledFocusHistory.count
            tiledFocusHistory.removeAll { $0 == token }
            if tiledFocusHistory.count != previousHistoryCount {
                changed = true
            }
        }

        if selectedManagedToken == token || pendingManagedFocus.token == token {
            changed = rememberFocus(token, in: workspaceId, mode: newMode) || changed
        }

        return changed
    }

    @discardableResult
    mutating func clearPendingManagedFocus() -> Bool {
        guard pendingManagedFocus != .empty else { return false }
        pendingManagedFocus = .empty
        return true
    }

    @discardableResult
    mutating func clearPendingManagedFocus(
        matching token: WindowToken?,
        workspaceId: WorkspaceDescriptor.ID?,
        requestId: UInt64?
    ) -> Bool {
        let request = pendingManagedFocus
        let matchesToken = token.map { request.token == $0 } ?? true
        let matchesWorkspace = workspaceId.map { request.workspaceId == $0 } ?? true
        let matchesRequest = requestId.map { request.requestId == $0 } ?? (request.requestId == nil)
        guard matchesToken, matchesWorkspace, matchesRequest else { return false }
        return clearPendingManagedFocus()
    }

    private static func removeRememberedFocus(
        _ token: WindowToken,
        from rememberedFocus: inout [WorkspaceDescriptor.ID: WindowToken]
    ) -> Bool {
        var changed = false
        while let workspaceId = rememberedFocus.first(where: { $0.value == token })?.key {
            rememberedFocus.removeValue(forKey: workspaceId)
            changed = true
        }
        return changed
    }

    private static func replaceRememberedFocus(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        in rememberedFocus: inout [WorkspaceDescriptor.ID: WindowToken]
    ) -> Bool {
        var changed = false
        var index = rememberedFocus.startIndex
        while index != rememberedFocus.endIndex {
            if rememberedFocus.values[index] == oldToken {
                rememberedFocus.values[index] = newToken
                changed = true
            }
            rememberedFocus.formIndex(after: &index)
        }
        return changed
    }
}

enum InvariantChecks {
    static func validate(snapshot: ReconcileSnapshot) -> [ReconcileInvariantViolation] {
        var violations: [ReconcileInvariantViolation] = []
        var windowByToken: [WindowToken: ReconcileWindowSnapshot] = [:]
        windowByToken.reserveCapacity(snapshot.windows.count)
        var duplicateTokens: Set<WindowToken> = []
        for window in snapshot.windows where windowByToken.updateValue(window, forKey: window.token) != nil {
            duplicateTokens.insert(window.token)
        }

        for token in duplicateTokens {
            violations.append(
                .init(
                    code: "duplicate_window_token",
                    message: "Window token \(token) appears more than once in the runtime snapshot."
                )
            )
        }

        snapshot.focusSession.appendInvariantViolations(windowByToken: windowByToken, to: &violations)

        for window in snapshot.windows {
            window.appendInvariantViolations(
                topology: snapshot.topologyProfile,
                focusSession: snapshot.focusSession,
                to: &violations
            )
        }
        validateLayouts(snapshot: snapshot, windowByToken: windowByToken, violations: &violations)
        return violations
    }

    private static func validateLayouts(
        snapshot: ReconcileSnapshot,
        windowByToken: [WindowToken: ReconcileWindowSnapshot],
        violations: inout [ReconcileInvariantViolation]
    ) {
        for (workspaceId, layout) in snapshot.layouts {
            var unresolvedSelection = snapshot.viewports[workspaceId]?.selectedNodeId
            let columns = layout.columns
            for i in columns.indices {
                for j in columns[i].indices {
                    let tile = columns[i][j]
                    if tile.nodeId == unresolvedSelection { unresolvedSelection = nil }
                    guard let window = windowByToken[tile.token] else {
                        violations.append(
                            .init(
                                code: "layout_token_missing",
                                message: "Layout token \(tile.token) in workspace \(workspaceId.uuidString) is missing from the window registry."
                            )
                        )
                        continue
                    }
                    if window.workspaceId != workspaceId {
                        violations.append(
                            .init(
                                code: "layout_token_wrong_workspace",
                                message: "Layout token \(tile.token) is laid out in workspace \(workspaceId.uuidString) but the window registry has it in \(window.workspaceId.uuidString)."
                            )
                        )
                    }
                }
            }

            if let selectedNodeId = unresolvedSelection, !columns.isEmpty {
                violations.append(
                    .init(
                        code: "selection_unresolved",
                        message: "Selected node \(selectedNodeId) in workspace \(workspaceId.uuidString) does not resolve to any laid-out window."
                    )
                )
            }
        }
    }
}

extension FocusSessionSnapshot {
    fileprivate func appendInvariantViolations(
        windowByToken: [WindowToken: ReconcileWindowSnapshot],
        to violations: inout [ReconcileInvariantViolation]
    ) {
        validateManagedSelection(windowByToken: windowByToken, violations: &violations)
        validateExternalParent(windowByToken: windowByToken, violations: &violations)
        validatePendingFocusReferences(windowByToken: windowByToken, violations: &violations)
        validatePendingRequest(violations: &violations)
    }

    private func validateManagedSelection(
        windowByToken: [WindowToken: ReconcileWindowSnapshot],
        violations: inout [ReconcileInvariantViolation]
    ) {
        if let focusedToken = selectedManagedToken,
           windowByToken[focusedToken] == nil
        {
            violations.append(
                .init(
                    code: "selected_managed_token_missing",
                    message: "Selected managed token \(focusedToken) is missing from the runtime snapshot."
                )
            )
        }

        if let focusedToken = selectedManagedToken,
           let focusedWindow = windowByToken[focusedToken],
           focusedWindow.lifecyclePhase == .destroyed
        {
            violations.append(
                .init(
                    code: "selected_managed_token_destroyed",
                    message: "Selected managed token \(focusedToken) points to a destroyed window."
                )
            )
        }

        if case let .managed(nativeToken) = nativeFocusOwner {
            if windowByToken[nativeToken] == nil {
                violations.append(
                    .init(
                        code: "native_focus_token_missing",
                        message: "Native managed focus token \(nativeToken) is missing from the runtime snapshot."
                    )
                )
            }
            if selectedManagedToken != nativeToken {
                violations.append(
                    .init(
                        code: "native_focus_selection_mismatch",
                        message: "Native managed focus token \(nativeToken) does not match managed selection."
                    )
                )
            }
        }
    }

    private func validateExternalParent(
        windowByToken: [WindowToken: ReconcileWindowSnapshot],
        violations: inout [ReconcileInvariantViolation]
    ) {
        if case let .external(identity) = nativeFocusOwner,
           let parentToken = identity.parentToken
        {
            if identity.exactToken == parentToken {
                violations.append(
                    .init(
                        code: "external_focus_parent_matches_child",
                        message: "Verified external-focus parent \(parentToken) matches the external child."
                    )
                )
            }
            if selectedManagedToken != parentToken {
                violations.append(
                    .init(
                        code: "external_focus_parent_selection_mismatch",
                        message: "Verified external-focus parent \(parentToken) does not match managed selection."
                    )
                )
            }
            if let parentWindow = windowByToken[parentToken] {
                if parentWindow.lifecyclePhase == .destroyed {
                    violations.append(
                        .init(
                            code: "external_focus_parent_destroyed",
                            message: "Verified external-focus parent \(parentToken) points to a destroyed window."
                        )
                    )
                }
            } else {
                violations.append(
                    .init(
                        code: "external_focus_parent_missing",
                        message: "Verified external-focus parent \(parentToken) is missing from the runtime snapshot."
                    )
                )
            }
        }
    }

    private func validatePendingFocusReferences(
        windowByToken: [WindowToken: ReconcileWindowSnapshot],
        violations: inout [ReconcileInvariantViolation]
    ) {
        if let pendingToken = pendingManagedFocus.token,
           windowByToken[pendingToken] == nil
        {
            violations.append(
                .init(
                    code: "pending_focus_token_missing",
                    message: "Pending focus token \(pendingToken) is missing from the runtime snapshot."
                )
            )
        }

        if let pendingToken = pendingManagedFocus.token,
           let pendingWorkspaceId = pendingManagedFocus.workspaceId,
           let pendingWindow = windowByToken[pendingToken],
           pendingWindow.workspaceId != pendingWorkspaceId
        {
            violations.append(
                .init(
                    code: "pending_focus_workspace_mismatch",
                    message: "Pending focus token \(pendingToken) is in workspace \(pendingWindow.workspaceId.uuidString), not pending workspace \(pendingWorkspaceId.uuidString)."
                )
            )
        }
    }

    private func validatePendingRequest(violations: inout [ReconcileInvariantViolation]) {
        if pendingManagedFocus.requestId != nil,
           pendingManagedFocus.token == nil
        {
            violations.append(
                .init(
                    code: "pending_focus_request_without_token",
                    message: "Pending managed focus request has a request id but no token."
                )
            )
        }

        if pendingManagedFocus.requestId != nil,
           pendingManagedFocus.workspaceId == nil
        {
            violations.append(
                .init(
                    code: "pending_focus_request_without_workspace",
                    message: "Pending managed focus request has a request id but no workspace."
                )
            )
        }

        if pendingManagedFocus.requestId == nil,
           pendingManagedFocus != .empty
        {
            violations.append(
                .init(
                    code: "pending_focus_without_request",
                    message: "Pending managed focus exists without a request id."
                )
            )
        }
    }
}

extension ReconcileWindowSnapshot {
    fileprivate func appendInvariantViolations(
        topology: TopologyProfile, focusSession: FocusSessionSnapshot,
        to violations: inout [ReconcileInvariantViolation]
    ) {
        validateWorkspace(violations: &violations)
        validateMonitors(topology: topology, violations: &violations)
        validateLifecycle(focusSession: focusSession, violations: &violations)
    }

    private func validateWorkspace(violations: inout [ReconcileInvariantViolation]) {
        if let observedWorkspaceId = self.observedState.workspaceId,
           observedWorkspaceId != self.workspaceId
        {
            violations.append(
                .init(
                    code: "observed_workspace_mismatch",
                    message: "Observed workspace \(observedWorkspaceId.uuidString) does not match entry workspace \(self.workspaceId.uuidString) for \(self.token)."
                )
            )
        }

        if let desiredWorkspaceId = self.desiredState.workspaceId,
           desiredWorkspaceId != self.workspaceId
        {
            violations.append(
                .init(
                    code: "desired_workspace_mismatch",
                    message: "Desired workspace \(desiredWorkspaceId.uuidString) does not match entry workspace \(self.workspaceId.uuidString) for \(self.token)."
                )
            )
        }

        if let restoreWorkspaceId,
           restoreWorkspaceId != self.workspaceId
        {
            violations.append(
                .init(
                    code: "restore_workspace_mismatch",
                    message: "Restore intent workspace \(restoreWorkspaceId.uuidString) does not match entry workspace \(self.workspaceId.uuidString) for \(self.token)."
                )
            )
        }
    }

    private func validateMonitors(topology: TopologyProfile, violations: inout [ReconcileInvariantViolation]) {
        if let observedMonitorId = self.observedState.monitorId,
           !topology.containsDisplay(observedMonitorId.displayId)
        {
            violations.append(
                .init(
                    code: "observed_monitor_missing",
                    message: "Observed monitor \(observedMonitorId) is missing from the topology for \(self.token)."
                )
            )
        }

        if let desiredMonitorId = self.desiredState.monitorId,
           !topology.containsDisplay(desiredMonitorId.displayId)
        {
            violations.append(
                .init(
                    code: "desired_monitor_missing",
                    message: "Desired monitor \(desiredMonitorId) is missing from the topology for \(self.token)."
                )
            )
        }
    }

    private func validateLifecycle(
        focusSession: FocusSessionSnapshot,
        violations: inout [ReconcileInvariantViolation]
    ) {
        if let desiredDisposition = self.desiredState.disposition,
           desiredDisposition != self.mode,
           self.lifecyclePhase != .replacing,
           self.lifecyclePhase != .destroyed
        {
            violations.append(
                .init(
                    code: "desired_mode_mismatch",
                    message: "Desired mode \(desiredDisposition) does not match entry mode \(self.mode) for \(self.token)."
                )
            )
        }

        switch self.lifecyclePhase {
        case .floating where self.mode != .floating:
            violations.append(
                .init(
                    code: "floating_phase_mode_mismatch",
                    message: "Floating lifecycle phase must carry floating mode for \(self.token)."
                )
            )
        case .tiled where self.mode != .tiling:
            violations.append(
                .init(
                    code: "tiled_phase_mode_mismatch",
                    message: "Tiled lifecycle phase must carry tiling mode for \(self.token)."
                )
            )
        case .destroyed where focusSession.selectedManagedToken == self.token:
            violations.append(
                .init(
                    code: "destroyed_window_selected",
                    message: "Destroyed window \(self.token) is still selected."
                )
            )
        default:
            break
        }
    }
}
