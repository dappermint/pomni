// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation

final class WindowModel {
    typealias EntryIndex = Dictionary<WindowToken, WindowState>.Values.Index

    private struct WorkspaceModeKey: Hashable {
        let workspaceId: WorkspaceDescriptor.ID
        let mode: TrackedWindowMode
    }

    private struct ConstraintsCacheRecord {
        let constraints: WindowSizeConstraints
        let cachedAt: Date
    }

    var onModeChange: ((WindowToken, TrackedWindowMode) -> Void)?
    private(set) var entryRevision: UInt64 = 0
    private(set) var entries: [WindowToken: WindowState] = [:]
    private var windowIdToToken: [Int: WindowToken] = [:]
    private var handleByToken: [WindowToken: WindowHandle] = [:]
    private var admissions: UInt64 = 0
    private var constraintsCacheByToken: [WindowToken: ConstraintsCacheRecord] = [:]
    private var observedSizeEvidenceByToken: [WindowToken: ObservedSizeEvidence] = [:]
    private var workspaceIndex = WindowTokenIndex<WorkspaceDescriptor.ID>()
    private var workspaceModeIndex = WindowTokenIndex<WorkspaceModeKey>()
    private var pidIndex = WindowTokenIndex<pid_t>()

    private func appendIndexes(for token: WindowToken, workspaceId: WorkspaceDescriptor.ID, mode: TrackedWindowMode) {
        windowIdToToken[token.windowId] = token
        workspaceIndex.append(token, to: workspaceId)
        workspaceModeIndex.append(
            token,
            to: WorkspaceModeKey(workspaceId: workspaceId, mode: mode)
        )
        pidIndex.append(token, to: token.pid)
    }

    private func removeIndexes(for entry: WindowState, token: WindowToken? = nil, windowId: Int? = nil) {
        let token = token ?? entry.token
        let windowId = windowId ?? entry.windowId

        windowIdToToken.removeValue(forKey: windowId)
        workspaceIndex.remove(
            token,
            from: entry.workspaceId
        )
        workspaceModeIndex.remove(
            token,
            from: WorkspaceModeKey(workspaceId: entry.workspaceId, mode: entry.mode)
        )
        pidIndex.remove(token, from: token.pid)
    }

    private func rekeyIndexes(for entry: WindowState, from oldToken: WindowToken, to newToken: WindowToken) {
        windowIdToToken.removeValue(forKey: oldToken.windowId)
        windowIdToToken[newToken.windowId] = newToken

        workspaceIndex.replace(
            from: oldToken,
            to: newToken,
            in: entry.workspaceId
        )
        workspaceModeIndex.replace(
            from: oldToken,
            to: newToken,
            in: WorkspaceModeKey(workspaceId: entry.workspaceId, mode: entry.mode)
        )

        if oldToken.pid == newToken.pid {
            pidIndex.replace(
                from: oldToken,
                to: newToken,
                in: oldToken.pid
            )
        } else {
            pidIndex.remove(oldToken, from: oldToken.pid)
            pidIndex.append(newToken, to: newToken.pid)
        }
    }

    @discardableResult
    func upsert(
        target: WindowTarget,
        pid: pid_t,
        windowId: Int,
        workspace: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode = .tiling,
        ruleEffects: ManagedWindowRuleEffects = .none,
        admissionHints: ManagedWindowAdmissionHints = .none,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil
    ) -> WindowToken {
        let token = WindowToken(pid: pid, windowId: windowId)
        if let existingToken = windowIdToToken[windowId], existingToken != token {
            Log.reconcile.fault(
                "WindowModel rejected duplicate windowId=\(windowId) existing=\(existingToken.pid):\(existingToken.windowId) proposed=\(token.pid):\(token.windowId)"
            )
            return existingToken
        }
        if let existing = entries[token] {
            guard (existing.axRef == nil) == (target.axRef == nil) else { return token }
            updateEntry(token) { $0.target = target }
            updateWorkspace(for: token, workspace: workspace)
            setMode(mode, for: token)
            if let managedReplacementMetadata {
                updateEntry(token) { $0.managedReplacementMetadata = managedReplacementMetadata }
            }
            if readEntry(token, { $0.ruleEffects != ruleEffects }) ?? true {
                updateEntry(token) { $0.ruleEffects = ruleEffects }
                constraintsCacheByToken.removeValue(forKey: token)
            }
            updateEntry(token) { $0.admissionHints = admissionHints }
            updateEntry(token) { $0.lifetimeAuthority = lifetimeAuthority }
            return token
        }

        admissions &+= 1
        let entry = WindowState(
            token: token,
            target: target,
            workspaceId: workspace,
            mode: mode,
            managedReplacementMetadata: managedReplacementMetadata,
            ruleEffects: ruleEffects,
            admissionHints: admissionHints,
            lifetimeAuthority: lifetimeAuthority,
            admission: admissions
        )
        entries[token] = consume entry
        entryRevision &+= 1
        handleByToken.updateValue(WindowHandle(id: token), forKey: token)
        appendIndexes(for: token, workspaceId: workspace, mode: mode)
        return token
    }

    func setLifetimeAuthority(
        _ authority: ManagedWindowLifetimeAuthority,
        for token: WindowToken
    ) {
        guard authority == .directLifecycle || entries[token]?.axRef != nil else { return }
        updateEntry(token) { $0.lifetimeAuthority = authority }
    }

    @discardableResult
    func rekeyWindow(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        newAXRef: AXWindowRef,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil
    ) -> WindowState? {
        guard let originalReference = entries[oldToken]?.axRef else { return nil }
        if oldToken == newToken {
            if !CFEqual(originalReference.element, newAXRef.element) {
                observedSizeEvidenceByToken.removeValue(forKey: oldToken)
            }
            updateEntry(oldToken) { $0.target = .external(newAXRef) }
            constraintsCacheByToken.removeValue(forKey: oldToken)
            if let managedReplacementMetadata {
                updateEntry(oldToken) { $0.managedReplacementMetadata = managedReplacementMetadata }
            }
            return entries[oldToken]
        }

        if let existingToken = windowIdToToken[newToken.windowId], existingToken != oldToken {
            Log.reconcile.fault(
                "WindowModel rejected rekey windowId=\(newToken.windowId) existing=\(existingToken.pid):\(existingToken.windowId) proposed=\(newToken.pid):\(newToken.windowId)"
            )
            return nil
        }

        guard entries.index(forKey: newToken) == nil,
              var entry = entries.removeValue(forKey: oldToken)
        else {
            return nil
        }

        let preservesAXIncarnation = CFEqual(originalReference.element, newAXRef.element)
        entry.token = newToken
        entry.target = .external(newAXRef)
        constraintsCacheByToken.removeValue(forKey: oldToken)
        if let evidence = observedSizeEvidenceByToken.removeValue(forKey: oldToken), preservesAXIncarnation {
            observedSizeEvidenceByToken[newToken] = evidence
        }
        if let handle = handleByToken.removeValue(forKey: oldToken) {
            handle.id = newToken
            handleByToken[newToken] = handle
        }
        if let managedReplacementMetadata {
            entry.managedReplacementMetadata = managedReplacementMetadata
        }
        entries[newToken] = entry
        entryRevision &+= 1
        rekeyIndexes(for: entry, from: oldToken, to: newToken)

        return entry
    }

    func handle(for token: WindowToken) -> WindowHandle? {
        handleByToken[token]
    }

    func updateWorkspace(for token: WindowToken, workspace: WorkspaceDescriptor.ID) {
        guard let (oldWorkspace, mode) = readEntry(token, { ($0.workspaceId, $0.mode) }) else { return }
        if oldWorkspace != workspace {
            workspaceIndex.remove(
                token,
                from: oldWorkspace
            )
            workspaceModeIndex.remove(
                token,
                from: WorkspaceModeKey(workspaceId: oldWorkspace, mode: mode)
            )
            workspaceIndex.append(token, to: workspace)
            workspaceModeIndex.append(
                token,
                to: WorkspaceModeKey(workspaceId: workspace, mode: mode)
            )
        }
        updateEntry(token) { $0.workspaceId = workspace }
    }

    func windows(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
        tokens(in: workspace).compactMap { entries[$0] }
    }

    func tokens(in workspace: WorkspaceDescriptor.ID) -> [WindowToken] {
        workspaceIndex.tokensByKey[workspace] ?? []
    }

    func forEachToken(in workspace: WorkspaceDescriptor.ID, _ body: (WindowToken) -> Void) {
        guard let tokens = workspaceIndex.tokensByKey[workspace] else { return }
        for token in tokens where entries.index(forKey: token) != nil {
            body(token)
        }
    }

    func forEachToken(_ body: (WindowToken) -> Void) {
        for token in entries.keys {
            body(token)
        }
    }

    func collectStandardWindowTokens(into tokens: inout [WindowToken]) {
        Self.scanStandardWindowTokens(&entries, into: &tokens)
    }

    func forEachEntry<Visitor>(_ visitor: inout Visitor, _ visit: (inout Visitor, borrowing WindowState) -> Void) {
        Self.visitEntries(&entries, &visitor, visit)
    }

    func windowCount(in workspace: WorkspaceDescriptor.ID) -> Int {
        workspaceIndex.tokensByKey[workspace]?.count ?? 0
    }

    func windows(in workspace: WorkspaceDescriptor.ID, mode: TrackedWindowMode) -> [WindowState] {
        tokens(in: workspace, mode: mode).compactMap { entries[$0] }
    }

    func tokens(in workspace: WorkspaceDescriptor.ID, mode: TrackedWindowMode) -> [WindowToken] {
        workspaceModeIndex.tokensByKey[WorkspaceModeKey(workspaceId: workspace, mode: mode)] ?? []
    }

    func forEachWindowForLayoutSnapshot(
        in workspace: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        _ body: (borrowing WindowState) -> Void
    ) {
        for token in tokens(in: workspace, mode: mode) {
            _ = readEntry(token) { body($0) }
        }
    }

    func workspace(for token: WindowToken) -> WorkspaceDescriptor.ID? {
        readEntry(token) { $0.workspaceId }
    }

    func entries(forPid pid: pid_t) -> [WindowState] {
        guard let tokens = pidIndex.tokensByKey[pid] else { return [] }
        return tokens.compactMap { entries[$0] }
    }

    func hasEntries(forPid pid: pid_t) -> Bool {
        pidIndex.tokensByKey[pid]?.isEmpty == false
    }

    func entry(forWindowId windowId: Int) -> WindowState? {
        windowIdToToken[windowId].flatMap { entries[$0] }
    }

    func allEntries() -> [WindowState] {
        Array(entries.values)
    }

    func allEntries(mode: TrackedWindowMode) -> [WindowState] {
        workspaceModeIndex.tokensByKey
            .filter { $0.key.mode == mode }
            .values
            .flatMap { $0.compactMap { entries[$0] } }
    }
}

extension WindowModel {
    private func readEntry<Result>(_ token: WindowToken, _ read: (inout WindowState) -> Result) -> Result? {
        guard let index = entries.index(forKey: token) else { return nil }
        return read(&entries.values[index])
    }

    func withEntry<Result>(_ token: WindowToken, _ read: (borrowing WindowState) -> Result) -> Result? {
        readEntry(token) { (entry: inout WindowState) in read(entry) }
    }

    func withEntry<Result>(forWindowId windowId: Int, _ read: (borrowing WindowState) -> Result) -> Result? {
        windowIdToToken[windowId].flatMap { withEntry($0, read) }
    }

    func withEntry<Result>(at index: EntryIndex, _ read: (borrowing WindowState) -> Result) -> Result {
        func borrow(_ entry: inout WindowState) -> Result {
            read(entry)
        }
        return borrow(&entries.values[index])
    }

    private func updateEntry(_ token: WindowToken, _ update: (inout WindowState) -> Void) {
        guard let index = entries.index(forKey: token) else { return }
        update(&entries.values[index])
        entryRevision &+= 1
    }

    func mode(for token: WindowToken) -> TrackedWindowMode? {
        readEntry(token) { $0.mode }
    }

    func setMode(_ mode: TrackedWindowMode, for token: WindowToken) {
        guard let (workspaceId, currentMode) = readEntry(token, { ($0.workspaceId, $0.mode) }),
              currentMode != mode
        else { return }
        workspaceModeIndex.remove(
            token,
            from: WorkspaceModeKey(workspaceId: workspaceId, mode: currentMode)
        )
        updateEntry(token) { $0.mode = mode }
        workspaceModeIndex.append(
            token,
            to: WorkspaceModeKey(workspaceId: workspaceId, mode: mode)
        )
        onModeChange?(token, currentMode)
    }

    func floatingState(for token: WindowToken) -> FloatingState? {
        readEntry(token) { $0.floatingState } ?? nil
    }

    func setFloatingState(_ state: FloatingState?, for token: WindowToken) {
        updateEntry(token) { $0.floatingState = state }
    }

    func manualLayoutOverride(for token: WindowToken) -> ManualWindowOverride? {
        readEntry(token) { $0.manualLayoutOverride } ?? nil
    }

    func setManualLayoutOverride(_ override: ManualWindowOverride?, for token: WindowToken) {
        updateEntry(token) { $0.manualLayoutOverride = override }
    }

    func admissionHints(for token: WindowToken) -> ManagedWindowAdmissionHints? {
        readEntry(token) { $0.admissionHints }
    }

    func setAdmissionHints(_ hints: ManagedWindowAdmissionHints, for token: WindowToken) {
        updateEntry(token) { $0.admissionHints = hints }
    }

    func lifecyclePhase(for token: WindowToken) -> WindowLifecyclePhase? {
        readEntry(token) { $0.lifecyclePhase }
    }

    func setLifecyclePhase(_ phase: WindowLifecyclePhase, for token: WindowToken) {
        updateEntry(token) { $0.lifecyclePhase = phase }
    }

    func observedState(for token: WindowToken) -> ObservedWindowState? {
        readEntry(token) { $0.observedState }
    }

    func setObservedState(_ state: ObservedWindowState, for token: WindowToken) {
        updateEntry(token) { $0.observedState = state }
    }

    func desiredState(for token: WindowToken) -> DesiredWindowState? {
        readEntry(token) { $0.desiredState }
    }

    func setDesiredState(_ state: DesiredWindowState, for token: WindowToken) {
        updateEntry(token) { $0.desiredState = state }
    }

    func restoreIntent(for token: WindowToken) -> RestoreIntent? {
        readEntry(token) { $0.restoreIntent } ?? nil
    }

    func setRestoreIntent(_ intent: RestoreIntent?, for token: WindowToken) {
        updateEntry(token) { $0.restoreIntent = intent }
    }

    func managedReplacementMetadata(for token: WindowToken) -> ManagedReplacementMetadata? {
        readEntry(token) { $0.managedReplacementMetadata } ?? nil
    }

    func setManagedReplacementMetadata(_ metadata: ManagedReplacementMetadata?, for token: WindowToken) {
        updateEntry(token) { $0.managedReplacementMetadata = metadata }
    }

    func setHiddenState(_ state: HiddenState?, for token: WindowToken) {
        updateEntry(token) { $0.hiddenState = state }
    }

    func hiddenState(for token: WindowToken) -> HiddenState? {
        readEntry(token) { $0.hiddenState } ?? nil
    }

    func isHiddenInCorner(_ token: WindowToken) -> Bool {
        readEntry(token) { $0.hiddenState != nil } ?? false
    }

    func layoutReason(for token: WindowToken) -> LayoutReason {
        readEntry(token) { $0.layoutReason } ?? .standard
    }

    func setLayoutReason(_ reason: LayoutReason, for token: WindowToken) {
        updateEntry(token) { $0.layoutReason = reason }
    }

    @discardableResult
    func restoreFromNativeState(for token: WindowToken) -> Bool {
        guard readEntry(token, { $0.layoutReason != .standard }) == true else { return false }
        updateEntry(token) { $0.layoutReason = .standard }
        return true
    }

    @discardableResult
    func removeWindow(key: WindowToken) -> WindowState? {
        handleByToken.removeValue(forKey: key)
        constraintsCacheByToken.removeValue(forKey: key)
        observedSizeEvidenceByToken.removeValue(forKey: key)
        guard let entry = entries[key] else { return nil }
        removeIndexes(for: entry, token: key, windowId: key.windowId)
        entries.removeValue(forKey: key)
        entryRevision &+= 1
        return entry
    }

    func cachedConstraints(for token: WindowToken, maxAge: TimeInterval = 5.0) -> WindowSizeConstraints? {
        guard let record = constraintsCacheByToken[token],
              Date().timeIntervalSince(record.cachedAt) < maxAge
        else {
            return nil
        }
        return record.constraints
    }

    func setCachedConstraints(_ constraints: WindowSizeConstraints, for token: WindowToken) {
        guard entries.index(forKey: token) != nil else { return }
        constraintsCacheByToken[token] = ConstraintsCacheRecord(
            constraints: constraints.normalized(),
            cachedAt: Date()
        )
    }

    func observedSizeEvidence(for token: WindowToken) -> ObservedSizeEvidence? {
        observedSizeEvidenceByToken[token]
    }

    func setObservedSizeEvidence(_ evidence: ObservedSizeEvidence, for token: WindowToken) -> Bool {
        guard entries.index(forKey: token) != nil else { return false }
        if evidence.isEmpty {
            return observedSizeEvidenceByToken.removeValue(forKey: token) != nil
        }
        guard observedSizeEvidenceByToken[token]?.isWithinFrameTolerance(of: evidence) != true else { return false }
        observedSizeEvidenceByToken[token] = evidence
        return true
    }
}

extension WindowModel {
    func entry(for token: WindowToken) -> WindowState? {
        entries[token]
    }

    func entry(for handle: WindowHandle) -> WindowState? {
        entry(for: handle.id)
    }

    func entry(forPid pid: pid_t, windowId: Int) -> WindowState? {
        entry(for: WindowToken(pid: pid, windowId: windowId))
    }
}

extension WindowModel {
    private struct ReconcileWindowOrder {
        let index: EntryIndex
        let workspaceId: WorkspaceDescriptor.ID
        let token: WindowToken
    }

    func containsEntry(where predicate: (borrowing WindowState) -> Bool) -> Bool {
        var index = entries.startIndex
        while index != entries.endIndex {
            if withEntry(at: index, predicate) { return true }
            entries.formIndex(after: &index)
        }
        return false
    }

    func reconcileWindowSnapshots() -> [ReconcileWindowSnapshot] {
        var order: [ReconcileWindowOrder] = []
        do {
            let values = entries.values
            order.reserveCapacity(values.count)
            for index in values.indices {
                order.append(ReconcileWindowOrder(
                    index: index, workspaceId: values[index].workspaceId, token: values[index].token
                ))
            }
        }
        order.sort(by: Self.reconcileWindowPrecedes)

        var snapshots: [ReconcileWindowSnapshot] = []
        snapshots.reserveCapacity(order.count)
        for item in order {
            snapshots.append(withEntry(at: item.index) { Self.reconcileWindowSnapshot(of: $0, order: item) })
        }
        return snapshots
    }

    private static func reconcileWindowSnapshot(
        of entry: borrowing WindowState,
        order: ReconcileWindowOrder
    ) -> ReconcileWindowSnapshot {
        ReconcileWindowSnapshot(
            token: order.token,
            workspaceId: order.workspaceId,
            mode: entry.mode,
            lifecyclePhase: entry.lifecyclePhase,
            observedState: entry.observedState,
            desiredState: entry.desiredState,
            restoreWorkspaceId: entry.restoreIntent?.workspaceId,
            lifetimeAuthority: entry.lifetimeAuthority
        )
    }

    private nonisolated static func reconcileWindowPrecedes(
        _ lhs: ReconcileWindowOrder,
        _ rhs: ReconcileWindowOrder
    ) -> Bool {
        lhs.workspaceId == rhs.workspaceId
            ? (lhs.token.pid == rhs.token.pid
                ? lhs.token.windowId < rhs.token.windowId
                : lhs.token.pid < rhs.token.pid)
            : lhs.workspaceId < rhs.workspaceId
    }
}

extension WindowModel {
    @discardableResult
    func upsert(
        window: AXWindowRef,
        pid: pid_t,
        windowId: Int,
        workspace: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode = .tiling,
        ruleEffects: ManagedWindowRuleEffects = .none,
        admissionHints: ManagedWindowAdmissionHints = .none,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory,
        managedReplacementMetadata: ManagedReplacementMetadata? = nil
    ) -> WindowToken {
        upsert(
            target: .external(window),
            pid: pid,
            windowId: windowId,
            workspace: workspace,
            mode: mode,
            ruleEffects: ruleEffects,
            admissionHints: admissionHints,
            lifetimeAuthority: lifetimeAuthority,
            managedReplacementMetadata: managedReplacementMetadata
        )
    }

    func applyFieldMutation(_ event: WMEvent, monitors: [Monitor]) {
        switch event {
        case let .topLevelInventoryObserved(tokens, _):
            for token in tokens where entry(for: token)?.lifetimeAuthority == .directLifecycle {
                setLifetimeAuthority(.axTopLevelInventory, for: token)
            }

        case let .hostedWindowGeometryObserved(token, _, monitorId, frame, _):
            guard let entry = entry(for: token), entry.target.hostedMetadata != nil,
                  entry.mode == .floating else { return }
            let visibleFrame = monitors.first { $0.id == monitorId }?.visibleFrame ?? frame
            setFloatingState(.init(
                lastFrame: frame,
                normalizedOrigin: FloatingFrameGeometry.normalizedOrigin(for: frame, in: visibleFrame),
                referenceMonitorId: monitorId,
                restoreToFloating: entry.floatingState?.restoreToFloating ?? true
            ), for: token)

        case let .floatingGeometryUpdated(token, _, referenceMonitorId, frame, normalizedOrigin, restoreToFloating, _):
            setFloatingState(
                .init(
                    lastFrame: frame,
                    normalizedOrigin: normalizedOrigin,
                    referenceMonitorId: referenceMonitorId,
                    restoreToFloating: restoreToFloating
                ),
                for: token
            )

        case let .floatingStateChanged(token, _, state, _):
            setFloatingState(state, for: token)

        case let .manualLayoutOverrideChanged(token, _, layoutOverride, _):
            setManualLayoutOverride(layoutOverride, for: token)

        case let .niriPlacementsResolved(placements, _):
            applyNiriPlacements(placements, monitors: monitors)

        case let .hiddenStateChanged(token, _, _, hiddenState, _):
            setHiddenState(hiddenState, for: token)

        case let .nativeFullscreenTransition(token, _, _, change, _):
            switch change {
            case let .suspended(reason):
                setLayoutReason(reason, for: token)
            case .restored:
                restoreFromNativeState(for: token)
            }

        case let .managedReplacementMetadataChanged(token, _, _, metadata, _, _, _):
            setManagedReplacementMetadata(metadata, for: token)

        default:
            preconditionFailure("Expected a WindowModel field mutation")
        }
    }

    @discardableResult
    func storeNiriPlacement(
        _ placement: PersistedNiriPlacement,
        detached: Bool,
        for token: WindowToken,
        monitors: [Monitor]
    ) -> Bool {
        guard let entry = entry(for: token) else { return false }
        var restoreIntent = StateReducer.restoreIntent(for: entry, monitors: monitors)
        restoreIntent.niriPlacement = placement
        restoreIntent.detachedNiriContainerSizingState = detached ? placement.column.containerSizingState : nil
        restoreIntent.detachedNiriSizingIsSavedWidth = false
        guard entry.restoreIntent != restoreIntent else { return false }
        setRestoreIntent(restoreIntent, for: token)
        return true
    }

    func isNativeFullscreenSuspended(_ token: WindowToken) -> Bool {
        layoutReason(for: token) == .nativeFullscreen
    }

    func applyNiriPlacements(_ placements: [WindowToken: PersistedNiriPlacement], monitors: [Monitor]) {
        for (token, placement) in placements {
            guard let entry = self.entry(for: token), entry.mode == .tiling else { continue }
            var restoreIntent = StateReducer.restoreIntent(for: entry, monitors: monitors)
            restoreIntent.niriPlacement = placement
            restoreIntent.detachedNiriContainerSizingState = nil
            restoreIntent.detachedNiriSizingIsSavedWidth = false
            guard entry.restoreIntent != restoreIntent else { continue }
            self.setRestoreIntent(restoreIntent, for: token)
        }
    }
}

struct WindowTokenIndex<Key: Hashable> {
    private(set) var tokensByKey: [Key: [WindowToken]] = [:]
    private var tokenIndexByKey: [Key: [WindowToken: Int]] = [:]

    mutating func append(
        _ token: WindowToken,
        to key: Key
    ) {
        guard tokenIndexByKey[key]?[token] == nil else { return }
        let index = tokensByKey[key]?.count ?? 0
        tokensByKey[key, default: []].append(token)
        tokenIndexByKey[key, default: [:]][token] = index
    }

    private static func removeTokenFromBucket(
        _ token: WindowToken,
        tokens: inout [WindowToken],
        indexByToken: inout [WindowToken: Int]
    ) -> Bool {
        guard let index = indexByToken.removeValue(forKey: token) else { return tokens.isEmpty }
        tokens.remove(at: index)
        for position in index ..< tokens.count {
            indexByToken[tokens[position]] = position
        }
        return tokens.isEmpty
    }

    mutating func remove(
        _ token: WindowToken,
        from key: Key
    ) {
        guard tokensByKey[key] != nil,
              tokenIndexByKey[key]?[token] != nil
        else {
            return
        }

        let bucketIsEmpty = Self.removeTokenFromBucket(
            token,
            tokens: &tokensByKey[key]!,
            indexByToken: &tokenIndexByKey[key]!
        )
        if bucketIsEmpty {
            tokensByKey.removeValue(forKey: key)
            tokenIndexByKey.removeValue(forKey: key)
        }
    }

    private static func replaceTokenInBucket(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        tokens: inout [WindowToken],
        indexByToken: inout [WindowToken: Int]
    ) {
        guard let index = indexByToken.removeValue(forKey: oldToken) else { return }
        tokens[index] = newToken
        indexByToken[newToken] = index
    }

    mutating func replace(
        from oldToken: WindowToken,
        to newToken: WindowToken,
        in key: Key
    ) {
        guard tokensByKey[key] != nil,
              tokenIndexByKey[key]?[oldToken] != nil
        else {
            return
        }
        Self.replaceTokenInBucket(
            from: oldToken,
            to: newToken,
            tokens: &tokensByKey[key]!,
            indexByToken: &tokenIndexByKey[key]!
        )
    }
}

enum TrackedWindowMode: Equatable, Hashable, Sendable {
    case tiling
    case floating
}

struct ManagedReplacementMetadata: Equatable, Sendable {
    var bundleId: String?
    var workspaceId: WorkspaceDescriptor.ID
    var mode: TrackedWindowMode
    var role: String?
    var subrole: String?
    var title: String?
    var windowLevel: Int32?
    var parentWindowId: UInt32?
    var frame: CGRect?
    var transientWindowServerEvidence = false
    var degradedWindowServerChildEvidence = false
    var isModal: Bool?
    var readOnlyAdmissionFrame: CGRect?

    func mergingNonNilValues(from overlay: ManagedReplacementMetadata) -> ManagedReplacementMetadata {
        ManagedReplacementMetadata(
            bundleId: overlay.bundleId ?? bundleId,
            workspaceId: overlay.workspaceId,
            mode: overlay.mode,
            role: overlay.role ?? role,
            subrole: overlay.subrole ?? subrole,
            title: overlay.title ?? title,
            windowLevel: overlay.windowLevel ?? windowLevel,
            parentWindowId: overlay.parentWindowId ?? parentWindowId,
            frame: overlay.frame ?? frame,
            transientWindowServerEvidence: transientWindowServerEvidence || overlay.transientWindowServerEvidence,
            degradedWindowServerChildEvidence: degradedWindowServerChildEvidence
                || overlay.degradedWindowServerChildEvidence,
            isModal: overlay.isModal ?? isModal
        )
    }
}

extension ManagedReplacementMetadata {
    private static let utilitySubrole = kAXFloatingWindowSubrole as String
    private static let systemUtilitySubrole = kAXSystemFloatingWindowSubrole as String

    var isUtilityWindow: Bool {
        subrole == Self.utilitySubrole || subrole == Self.systemUtilitySubrole
    }
}

enum LayoutReason: Codable, Equatable {
    case standard
    case nativeFullscreen
}

enum ManagedWindowLifetimeAuthority: Equatable, Sendable {
    case axTopLevelInventory
    case directLifecycle
}

enum HiddenReason: Equatable {
    case workspaceInactive
    case layoutTransient(HideSide)
}

struct HiddenState: Equatable {
    static func proportionalPosition(topLeft: CGPoint, in frame: CGRect) -> CGPoint {
        let width = max(1, frame.width)
        let height = max(1, frame.height)
        let x = (topLeft.x - frame.minX) / width
        let y = (frame.maxY - topLeft.y) / height
        return CGPoint(x: min(max(0, x), 1), y: min(max(0, y), 1))
    }

    let proportionalPosition: CGPoint
    let referenceMonitorId: Monitor.ID?
    let reason: HiddenReason

    var workspaceInactive: Bool {
        if case .workspaceInactive = reason {
            return true
        }
        return false
    }

    var offscreenSide: HideSide? {
        if case let .layoutTransient(side) = reason {
            return side
        }
        return nil
    }

    init(
        proportionalPosition: CGPoint,
        referenceMonitorId: Monitor.ID?,
        reason: HiddenReason
    ) {
        self.proportionalPosition = proportionalPosition
        self.referenceMonitorId = referenceMonitorId
        self.reason = reason
    }

    init(
        proportionalPosition: CGPoint,
        referenceMonitorId: Monitor.ID?,
        workspaceInactive: Bool,
        offscreenSide: HideSide? = nil
    ) {
        self.proportionalPosition = proportionalPosition
        self.referenceMonitorId = referenceMonitorId
        if workspaceInactive {
            reason = .workspaceInactive
        } else if let offscreenSide {
            reason = .layoutTransient(offscreenSide)
        } else {
            reason = .workspaceInactive
        }
    }
}

struct FloatingState: Equatable {
    var lastFrame: CGRect
    var normalizedOrigin: CGPoint?
    var referenceMonitorId: Monitor.ID?
    var restoreToFloating: Bool
}

enum HostedWindowRole: Equatable, Sendable {
    case main
    case sheet(parent: WindowToken, declarationID: String)
    case utility(parent: WindowToken, declarationID: String)

    var parent: WindowToken? {
        switch self {
        case .main: nil
        case let .sheet(parent, _),
             let .utility(parent, _): parent
        }
    }

    var declarationID: String? {
        switch self {
        case .main: nil
        case let .sheet(_, id),
             let .utility(_, id): id
        }
    }

    var isSheet: Bool {
        switch self {
        case .sheet: true
        case .main,
             .utility: false
        }
    }
}

struct HostedWindowMetadata: Equatable, Sendable {
    let appId: String
    let title: String
    let minimumSize: CGSize
    var icon = "app"
    var instanceID = UUID()
    var rootID = UUID()
    var role = HostedWindowRole.main
    var admitsFloating = false
}

extension HostedWindowMetadata {
    static let settingsAppID = Bundle.main.bundleIdentifier ?? "io.github.dappermint.Pomni"
    static let settingsIcon = "gearshape"
}

enum WindowTarget: Equatable, Sendable {
    case external(AXWindowRef)
    case hosted(HostedWindowMetadata)

    var axRef: AXWindowRef? {
        guard case let .external(reference) = self else { return nil }
        return reference
    }

    var hostedMetadata: HostedWindowMetadata? {
        guard case let .hosted(metadata) = self else { return nil }
        return metadata
    }
}

struct WindowState: Equatable {
    var token: WindowToken
    var target: WindowTarget

    var axRef: AXWindowRef? {
        target.axRef
    }

    var workspaceId: WorkspaceDescriptor.ID
    var mode: TrackedWindowMode
    var lifecyclePhase: WindowLifecyclePhase
    var observedState: ObservedWindowState
    var desiredState: DesiredWindowState
    var restoreIntent: RestoreIntent?
    var managedReplacementMetadata: ManagedReplacementMetadata?
    var floatingState: FloatingState?
    var manualLayoutOverride: ManualWindowOverride?
    var ruleEffects: ManagedWindowRuleEffects = .none
    var admissionHints: ManagedWindowAdmissionHints = .none
    var lifetimeAuthority: ManagedWindowLifetimeAuthority
    var hiddenState: HiddenState?
    var layoutReason: LayoutReason = .standard
    let admission: UInt64

    var pid: pid_t {
        token.pid
    }

    var windowId: Int {
        token.windowId
    }

    init(
        token: WindowToken,
        axRef: AXWindowRef,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        managedReplacementMetadata: ManagedReplacementMetadata?,
        ruleEffects: ManagedWindowRuleEffects,
        admissionHints: ManagedWindowAdmissionHints,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory
    ) {
        self.init(
            token: token,
            target: .external(axRef),
            workspaceId: workspaceId,
            mode: mode,
            managedReplacementMetadata: managedReplacementMetadata,
            ruleEffects: ruleEffects,
            admissionHints: admissionHints,
            lifetimeAuthority: lifetimeAuthority
        )
    }

    init(
        token: WindowToken,
        target: WindowTarget,
        workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        managedReplacementMetadata: ManagedReplacementMetadata?,
        ruleEffects: ManagedWindowRuleEffects,
        admissionHints: ManagedWindowAdmissionHints,
        lifetimeAuthority: ManagedWindowLifetimeAuthority = .axTopLevelInventory,
        admission: UInt64 = 0
    ) {
        self.token = token
        self.target = target
        self.admission = admission
        self.workspaceId = workspaceId
        self.mode = mode
        lifecyclePhase = mode == .floating ? .floating : .tiled
        observedState = .initial(
            workspaceId: workspaceId,
            monitorId: nil
        )
        desiredState = .initial(
            workspaceId: workspaceId,
            monitorId: nil,
            disposition: mode
        )
        self.managedReplacementMetadata = managedReplacementMetadata
        self.ruleEffects = ruleEffects
        self.admissionHints = admissionHints
        self.lifetimeAuthority = lifetimeAuthority
    }
}

extension WindowState {
    func isModelVisible(workspaceShown: Bool, appHidden: Bool) -> Bool {
        workspaceShown && hiddenState == nil && !appHidden && !observedState.isNativeSuppressed
    }
}

extension WindowModel {
    @MainActor
    struct ReadView {
        private let model: WindowModel

        init(model: WindowModel) {
            self.model = model
        }

        var count: Int {
            model.entries.count
        }

        func handle(for token: WindowToken) -> WindowHandle? {
            model.handle(for: token)
        }

        func entry(for token: WindowToken) -> WindowState? {
            model.entry(for: token)
        }

        func entry(for handle: WindowHandle) -> WindowState? {
            model.entry(for: handle)
        }

        func entry(forPid pid: pid_t, windowId: Int) -> WindowState? {
            model.entry(forPid: pid, windowId: windowId)
        }

        func entry(forWindowId windowId: Int) -> WindowState? {
            model.entry(forWindowId: windowId)
        }

        func entries(forPid pid: pid_t) -> [WindowState] {
            model.entries(forPid: pid)
        }

        func hasEntries(forPid pid: pid_t) -> Bool {
            model.hasEntries(forPid: pid)
        }

        func windows(in workspace: WorkspaceDescriptor.ID) -> [WindowState] {
            model.windows(in: workspace)
        }

        func tokens(in workspace: WorkspaceDescriptor.ID) -> [WindowToken] {
            model.tokens(in: workspace)
        }

        func forEachToken(in workspace: WorkspaceDescriptor.ID, _ body: (WindowToken) -> Void) {
            model.forEachToken(in: workspace, body)
        }

        func forEachToken(_ body: (WindowToken) -> Void) {
            model.forEachToken(body)
        }

        func collectStandardWindowTokens(into tokens: inout [WindowToken]) {
            model.collectStandardWindowTokens(into: &tokens)
        }

        func windowCount(in workspace: WorkspaceDescriptor.ID) -> Int {
            model.windowCount(in: workspace)
        }

        func tokens(in workspace: WorkspaceDescriptor.ID, mode: TrackedWindowMode) -> [WindowToken] {
            model.tokens(in: workspace, mode: mode)
        }

        func windows(in workspace: WorkspaceDescriptor.ID, mode: TrackedWindowMode) -> [WindowState] {
            model.windows(in: workspace, mode: mode)
        }

        func forEachWindow(
            in workspace: WorkspaceDescriptor.ID,
            mode: TrackedWindowMode,
            _ body: (borrowing WindowState) -> Void
        ) {
            for token in model.tokens(in: workspace, mode: mode) {
                if let entry = model.entry(for: token) {
                    body(entry)
                }
            }
        }

        func forEachWindowForLayoutSnapshot(
            in workspace: WorkspaceDescriptor.ID,
            mode: TrackedWindowMode,
            _ body: (borrowing WindowState) -> Void
        ) {
            model.forEachWindowForLayoutSnapshot(in: workspace, mode: mode, body)
        }

        func firstToken(
            in workspace: WorkspaceDescriptor.ID,
            mode: TrackedWindowMode,
            where predicate: (borrowing WindowState) -> Bool
        ) -> WindowToken? {
            for token in model.tokens(in: workspace, mode: mode) where model.withEntry(token, predicate) == true {
                return token
            }
            return nil
        }

        func allEntries() -> [WindowState] {
            model.allEntries()
        }

        func containsEntry(where predicate: (borrowing WindowState) -> Bool) -> Bool {
            model.containsEntry(where: predicate)
        }

        func forEachEntry<Visitor>(_ visitor: inout Visitor, _ visit: (inout Visitor, borrowing WindowState) -> Void) {
            model.forEachEntry(&visitor, visit)
        }

        func reconcileWindowSnapshots() -> [ReconcileWindowSnapshot] {
            model.reconcileWindowSnapshots()
        }

        func allEntries(mode: TrackedWindowMode) -> [WindowState] {
            model.allEntries(mode: mode)
        }

        func workspace(for token: WindowToken) -> WorkspaceDescriptor.ID? {
            model.workspace(for: token)
        }

        func withEntry<Result>(_ token: WindowToken, _ read: (borrowing WindowState) -> Result) -> Result? {
            model.withEntry(token, read)
        }

        func tiledAdmission(of token: WindowToken, in workspace: WorkspaceDescriptor.ID) -> UInt64? {
            model.withEntry(token) { $0.workspaceId == workspace && $0.mode == .tiling ? $0.admission : nil } ?? nil
        }

        func withEntry<Result>(forWindowId windowId: Int, _ read: (borrowing WindowState) -> Result) -> Result? {
            model.withEntry(forWindowId: windowId, read)
        }

        func mode(for token: WindowToken) -> TrackedWindowMode? {
            model.mode(for: token)
        }

        func lifecyclePhase(for token: WindowToken) -> WindowLifecyclePhase? {
            model.lifecyclePhase(for: token)
        }

        func observedState(for token: WindowToken) -> ObservedWindowState? {
            model.observedState(for: token)
        }

        func desiredState(for token: WindowToken) -> DesiredWindowState? {
            model.desiredState(for: token)
        }

        func restoreIntent(for token: WindowToken) -> RestoreIntent? {
            model.restoreIntent(for: token)
        }

        func managedReplacementMetadata(for token: WindowToken) -> ManagedReplacementMetadata? {
            model.managedReplacementMetadata(for: token)
        }

        func floatingState(for token: WindowToken) -> FloatingState? {
            model.floatingState(for: token)
        }

        func manualLayoutOverride(for token: WindowToken) -> ManualWindowOverride? {
            model.manualLayoutOverride(for: token)
        }

        func admissionHints(for token: WindowToken) -> ManagedWindowAdmissionHints? {
            model.admissionHints(for: token)
        }

        func hiddenState(for token: WindowToken) -> HiddenState? {
            model.hiddenState(for: token)
        }

        func isHiddenInCorner(_ token: WindowToken) -> Bool {
            model.isHiddenInCorner(token)
        }

        func layoutReason(for token: WindowToken) -> LayoutReason {
            model.layoutReason(for: token)
        }

        func isNativeFullscreenSuspended(_ token: WindowToken) -> Bool {
            model.isNativeFullscreenSuspended(token)
        }

        func cachedConstraints(for token: WindowToken, maxAge: TimeInterval = 5.0) -> WindowSizeConstraints? {
            model.cachedConstraints(for: token, maxAge: maxAge)
        }

        func observedSizeEvidence(for token: WindowToken) -> ObservedSizeEvidence? {
            model.observedSizeEvidence(for: token)
        }
    }
}

extension WindowModel {
    static func visitEntries<Visitor>(
        _ entries: inout [WindowToken: WindowState],
        _ visitor: inout Visitor,
        _ visit: (inout Visitor, borrowing WindowState) -> Void
    ) {
        func visitEntry(_ entry: inout WindowState) {
            visit(&visitor, entry)
        }
        var index = entries.startIndex
        while index != entries.endIndex {
            visitEntry(&entries.values[index])
            entries.formIndex(after: &index)
        }
    }

    static func scanStandardWindowTokens(
        _ entries: inout [WindowToken: WindowState], into tokens: inout [WindowToken]
    ) {
        func isStandard(_ entry: inout WindowState) -> Bool {
            entry.layoutReason == .standard
        }
        tokens.removeAll(keepingCapacity: true)
        tokens.reserveCapacity(entries.count)
        var index = entries.startIndex
        while index != entries.endIndex {
            if isStandard(&entries.values[index]) { tokens.append(entries.keys[index]) }
            entries.formIndex(after: &index)
        }
    }
}

extension WindowModel.ReadView {
    func hostedFamilyRoot(for token: WindowToken) -> WindowToken? {
        guard let metadata = entry(for: token)?.target.hostedMetadata else { return nil }
        guard let parent = metadata.role.parent else { return metadata.role == .main ? token : nil }
        guard let owner = entry(for: parent)?.target.hostedMetadata,
              owner.role == .main, owner.instanceID == metadata.instanceID else { return nil }
        return parent
    }

    func hostedFamilyTokens(for token: WindowToken) -> [WindowToken] {
        guard let root = hostedFamilyRoot(for: token),
              let owner = entry(for: root)?.target.hostedMetadata else { return [] }
        let children = allEntries().compactMap { entry -> WindowToken? in
            guard let metadata = entry.target.hostedMetadata,
                  metadata.role.parent == root, metadata.instanceID == owner.instanceID else { return nil }
            return entry.token
        }.sorted { $0.windowId < $1.windowId }
        return [root] + children
    }
}
