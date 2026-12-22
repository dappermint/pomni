// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

extension WorkspaceManager {
    func nativeFullscreenRecord(for token: WindowToken) -> NativeFullscreenRecord? {
        guard let originalToken = nativeFullscreenOriginalToken(forCurrentToken: token),
              let record = nativeFullscreenRecordsByOriginalToken[originalToken],
              record.currentToken == token
        else {
            return nil
        }
        return record
    }

    func nativeFullscreenRecord(originalToken: WindowToken) -> NativeFullscreenRecord? {
        nativeFullscreenRecordsByOriginalToken[originalToken]
    }

    func hasNativeFullscreenRecord(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains {
            $0.workspaceId == workspaceId
        }
    }

    @discardableResult
    func requestNativeFullscreenEnter(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID
    ) -> Bool {
        let existing = nativeFullscreenRecord(for: token)
        guard existing != nil || nativeFullscreenRecordsByOriginalToken[token] == nil else { return false }
        var changed = rememberFocus(token, in: workspaceId)
        let originalToken = existing?.originalToken ?? token
        var record = existing ?? NativeFullscreenRecord(
            originalToken: originalToken,
            currentToken: token,
            workspaceId: workspaceId,
            transition: .enterRequested
        )

        if record.currentToken != token {
            record.currentToken = token
            changed = true
        }
        if record.workspaceId != workspaceId {
            record.workspaceId = workspaceId
            changed = true
        }
        if record.transition != .enterRequested {
            record.transition = .enterRequested
            changed = true
        }
        if existing == nil || changed {
            upsertNativeFullscreenRecord(record)
        }

        return true
    }

    @discardableResult
    func markNativeFullscreenSuspended(
        _ token: WindowToken,
        ownsNativeFocus: Bool = true
    ) -> Bool {
        guard let entry = entry(for: token) else { return false }

        let existing = nativeFullscreenRecord(for: token)
        guard existing != nil || nativeFullscreenRecordsByOriginalToken[token] == nil else { return false }
        var changed = ownsNativeFocus ? rememberFocus(token, in: entry.workspaceId) : false
        let workspaceId = workspace(for: token) ?? entry.workspaceId
        let originalToken = existing?.originalToken ?? token
        var record = existing ?? NativeFullscreenRecord(
            originalToken: originalToken,
            currentToken: token,
            workspaceId: workspaceId,
            transition: .suspended
        )

        if record.currentToken != token {
            record.currentToken = token
            changed = true
        }
        if record.workspaceId != workspaceId {
            record.workspaceId = workspaceId
            changed = true
        }
        if record.transition != .suspended {
            record.transition = .suspended
            changed = true
        }
        if existing == nil || changed {
            upsertNativeFullscreenRecord(record)
        }

        if layoutReason(for: token) != .nativeFullscreen {
            setLayoutReason(.nativeFullscreen, for: token)
            changed = true
        }
        if ownsNativeFocus {
            changed = recordExternalFocus(pid: token.pid, windowId: token.windowId) || changed
        }
        return changed
    }

    @discardableResult
    func requestNativeFullscreenExit(_ token: WindowToken) -> Bool {
        let existing = nativeFullscreenRecord(for: token)
        if existing == nil, entry(for: token) == nil {
            return false
        }
        guard existing != nil || nativeFullscreenRecordsByOriginalToken[token] == nil else { return false }

        let originalToken = existing?.originalToken ?? token
        let workspaceId = existing?.workspaceId ?? workspace(for: token)
        guard let workspaceId else { return false }

        var record = existing ?? NativeFullscreenRecord(
            originalToken: originalToken,
            currentToken: token,
            workspaceId: workspaceId,
            transition: .exitRequested
        )

        var changed = existing == nil
        if record.currentToken != token {
            record.currentToken = token
            changed = true
        }
        if record.workspaceId != workspaceId {
            record.workspaceId = workspaceId
            changed = true
        }
        if record.transition != .exitRequested {
            record.transition = .exitRequested
            changed = true
        }
        if changed {
            upsertNativeFullscreenRecord(record)
        }

        return true
    }

    @discardableResult
    func restoreNativeFullscreenRecord(
        for token: WindowToken,
        clearsNativeFocusOwner: Bool = true
    ) -> Bool {
        let record = nativeFullscreenRecord(for: token)
        let resolvedToken = record?.currentToken ?? token
        if let record {
            _ = removeNativeFullscreenRecord(
                originalToken: record.originalToken,
                clearsNativeFocusOwner: clearsNativeFocusOwner
            )
        }
        let restored = restoreFromNativeState(
            for: resolvedToken,
            drainPendingRuntimeMonitorOverrides: false
        )
        if clearsNativeFocusOwner, record == nil, externalFocusToken == resolvedToken {
            _ = clearNativeFocusOwner()
            clearExternalFocusIdentity(matching: resolvedToken)
        }
        drainPendingRuntimeMonitorOverrideClears()
        return restored
    }

    func nativeFullscreenCommandTarget(frontmostToken: WindowToken?) -> WindowToken? {
        if let frontmostToken,
           let record = nativeFullscreenRecord(for: frontmostToken),
           record.currentToken == frontmostToken,
           record.transition == .suspended || record.transition == .exitRequested
        {
            return record.currentToken
        }

        let candidates = nativeFullscreenRecordsByOriginalToken.values.filter {
            $0.transition == .suspended || $0.transition == .exitRequested
        }
        guard candidates.count == 1 else { return nil }
        return candidates[0].currentToken
    }
}

extension WorkspaceManager {
    private static let nativeFullscreenTransitionTimeout: Duration = .seconds(10)

    var isAppFullscreenActive: Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains { $0.transition == .suspended }
    }

    var hasNativeFullscreenLifecycleContext: Bool {
        !nativeFullscreenRecordsByOriginalToken.isEmpty
    }

    var hasPendingNativeFullscreenTransition: Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains { $0.transition.isPending }
    }

    func hasPendingNativeFullscreenTransition(for token: WindowToken) -> Bool {
        nativeFullscreenRecord(for: token)?.transition.isPending == true
    }

    func hasPendingNativeFullscreenTransition(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains {
            $0.workspaceId == workspaceId && $0.transition.isPending
        }
    }

    var activeNativeFullscreenFocusOwnerToken: WindowToken? {
        guard let token = externalFocusToken,
              let record = nativeFullscreenRecord(for: token),
              record.currentToken == token,
              record.transition != .enterRequested,
              isNativeFullscreenSuspended(token)
        else {
            return nil
        }
        return token
    }

    @discardableResult
    func selectNativeFullscreenPlaceholder(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil
    ) -> Bool {
        guard showsNativeFullscreenPlaceholder(for: token),
              nativeFullscreenRecord(for: token)?.workspaceId == workspaceId
        else {
            return false
        }
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id } ?? self.monitorId(for: workspaceId)
        var changed = rememberFocus(token, in: workspaceId)
        if let normalizedMonitorId {
            changed = updateInteractionMonitor(normalizedMonitorId, preservePrevious: true, notify: false) || changed
        }
        changed = applyFocusReconcileEvent(
            .nativeFullscreenPlaceholderSelected(
                token: token,
                workspaceId: workspaceId,
                source: .workspaceManager
            )
        ) || changed
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }

    var nativeFullscreenTransitionTimeoutCount: Int {
        nativeFullscreenTransitionTimeoutTasks.count
    }

    func cancelNativeFullscreenTransitionTimeouts() {
        for (_, task) in nativeFullscreenTransitionTimeoutTasks {
            task.cancel()
        }
        nativeFullscreenTransitionTimeoutTasks.removeAll()
    }

    func resumeNativeFullscreenTransitionTimeouts() {
        for record in nativeFullscreenRecordsByOriginalToken.values where record.transition.isPending {
            updateNativeFullscreenTransitionTimeout(for: record)
        }
    }

    func updateNativeFullscreenTransitionTimeout(for record: NativeFullscreenRecord) {
        cancelNativeFullscreenTransitionTimeout(originalToken: record.originalToken)
        guard record.transition.isPending else { return }
        let originalToken = record.originalToken
        let generation = record.transitionGeneration
        nativeFullscreenTransitionTimeoutTasks[originalToken] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.nativeFullscreenTransitionTimeout)
            guard let self, !Task.isCancelled else { return }
            _ = self.postNativeFullscreenTransitionExpiry(
                originalToken: originalToken,
                generation: generation
            )
        }
    }

    @discardableResult
    func postNativeFullscreenTransitionExpiry(originalToken: WindowToken, generation: Int) -> Bool {
        guard let record = nativeFullscreenRecordsByOriginalToken[originalToken],
              record.transitionGeneration == generation
        else {
            return false
        }
        nativeFullscreenTransitionTimeoutTasks.removeValue(forKey: originalToken)
        return EventIntake.post(
            .nativeFullscreenTransitionExpired(
                originalToken: originalToken,
                generation: generation
            )
        )
    }

    func cancelNativeFullscreenTransitionTimeout(originalToken: WindowToken) {
        guard let task = nativeFullscreenTransitionTimeoutTasks.removeValue(forKey: originalToken) else { return }
        task.cancel()
    }
}

extension WorkspaceNativeFullscreenTransition {
    fileprivate var isPending: Bool {
        self == .enterRequested || self == .exitRequested
    }
}

extension WorkspaceManager {
    func commitSpaceTopology(_ topology: SpaceTopology) {
        let topology = topology.normalizingDisplayIdentifiers(using: monitors)
        guard topology != spaceTopology else { return }
        let hasFullscreenSpaces = !spaceTopology.fullscreenSpaceIds.isEmpty || !topology.fullscreenSpaceIds.isEmpty
        let surfaceScope: SessionSurfaceInvalidationScope? = if !hasFullscreenSpaces {
            nil
        } else if !spaceTopology.hasSameDisplayFullscreenState(as: topology) {
            .full
        } else {
            nil
        }
        recordReconcileEvent(.spaceTopologyChanged(topology: topology, source: .service))
        if let surfaceScope {
            onRuntimeInvalidation?(nil, [], surfaceScope)
        }
    }

    func reconcileNativeFullscreenWithTopology() {
        let topology = spaceTopology
        guard topology.isPopulated else { return }
        for entry in allEntries() where entry.mode == .tiling {
            reconcileNativeFullscreenWithTopology(for: entry.token)
        }
    }

    @discardableResult
    func reconcileNativeFullscreenWithTopology(for token: WindowToken) -> Bool {
        let topology = spaceTopology
        guard topology.isPopulated,
              let entry = entry(for: token),
              entry.mode == .tiling,
              entry.windowId > 0,
              let spaceId = topology.spaceForWindow(entry.windowId)
        else {
            return false
        }

        let onFullscreenSpace = topology.isFullscreenSpace(spaceId)
        let isSuspended = entry.layoutReason == .nativeFullscreen
        if onFullscreenSpace, !isSuspended, topology.isCurrentSpace(spaceId) {
            return markNativeFullscreenSuspended(entry.token, ownsNativeFocus: false)
        }
        if !onFullscreenSpace, isSuspended {
            return restoreNativeFullscreenRecord(
                for: entry.token,
                clearsNativeFocusOwner: false
            )
        }
        return false
    }

    func isWindowOnObservedNativeFullscreenSpace(_ windowId: Int) -> Bool {
        spaceTopology.isWindowOnFullscreenSpace(windowId)
    }
}

extension WorkspaceManager {
    func nativeFullscreenOriginalToken(forCurrentToken token: WindowToken) -> WindowToken? {
        return nativeFullscreenOriginalTokenByCurrentToken[token]
    }

    @discardableResult
    func expireNativeFullscreenTransition(originalToken: WindowToken, generation: Int) -> Bool {
        guard var record = nativeFullscreenRecordsByOriginalToken[originalToken],
              record.transitionGeneration == generation
        else { return false }
        switch record.transition {
        case .suspended:
            return false
        case .enterRequested:
            _ = removeNativeFullscreenRecord(originalToken: originalToken)
            drainPendingRuntimeMonitorOverrideClears()
            return true
        case .exitRequested:
            record.transition = .suspended
            upsertNativeFullscreenRecord(record)
            return true
        }
    }

    @discardableResult
    func upsertNativeFullscreenRecord(_ record: NativeFullscreenRecord) -> NativeFullscreenRecord {
        var record = record
        let previousRecord = nativeFullscreenRecordsByOriginalToken[record.originalToken]
        var transitionChanged = false
        if let previous = previousRecord {
            if previous.transition != record.transition {
                transitionChanged = true
                nativeFullscreenTransitionGenerationCounter += 1
                record.transitionGeneration = nativeFullscreenTransitionGenerationCounter
            } else {
                record.transitionGeneration = previous.transitionGeneration
            }
            nativeFullscreenOriginalTokenByCurrentToken.removeValue(forKey: previous.currentToken)
            if previous != record {
                noteInvalidation(workspaceId: previous.workspaceId, domains: [.workspace, .layout, .focus, .fullscreen])
                if previous.workspaceId != record.workspaceId {
                    noteInvalidation(
                        workspaceId: record.workspaceId,
                        domains: [.workspace, .layout, .focus, .fullscreen]
                    )
                }
            }
        } else {
            transitionChanged = true
            nativeFullscreenTransitionGenerationCounter += 1
            record.transitionGeneration = nativeFullscreenTransitionGenerationCounter
            noteInvalidation(workspaceId: record.workspaceId, domains: [.workspace, .layout, .focus, .fullscreen])
        }
        nativeFullscreenRecordsByOriginalToken[record.originalToken] = record
        nativeFullscreenOriginalTokenByCurrentToken[record.currentToken] = record.originalToken
        if previousRecord != record {
        }
        if transitionChanged {
            updateNativeFullscreenTransitionTimeout(for: record)
        }
        return record
    }

    @discardableResult
    func removeNativeFullscreenRecord(
        originalToken: WindowToken,
        clearsNativeFocusOwner: Bool = true
    ) -> NativeFullscreenRecord? {
        guard let record = nativeFullscreenRecordsByOriginalToken.removeValue(forKey: originalToken) else {
            return nil
        }
        let clearsFocusTarget = clearsNativeFocusOwner && externalFocusToken == record.currentToken
        let clearsNativeFocus = clearsFocusTarget
        nativeFullscreenOriginalTokenByCurrentToken.removeValue(forKey: record.currentToken)
        cancelNativeFullscreenTransitionTimeout(originalToken: originalToken)
        if clearsNativeFocus {
            _ = clearNativeFocusOwner()
        }
        if clearsFocusTarget {
            clearExternalFocusIdentity(matching: record.currentToken)
        }
        noteInvalidation(workspaceId: record.workspaceId, domains: [.workspace, .layout, .focus, .fullscreen])
        return record
    }

    @discardableResult
    func removeNativeFullscreenRecord(containing token: WindowToken) -> NativeFullscreenRecord? {
        guard let originalToken = nativeFullscreenOriginalToken(forCurrentToken: token) else {
            return nil
        }
        return removeNativeFullscreenRecord(originalToken: originalToken)
    }
}
