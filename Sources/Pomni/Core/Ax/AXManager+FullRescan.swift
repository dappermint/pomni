// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

extension AXManager {
    func fullRescanEnumerationSnapshot(
        scope: RescanScope = .all,
        resolvedTargetPIDs: Set<pid_t> = [],
        resolvedTargetWindowIds: Set<Int> = [],
        supplementalWindowServerInfoByWindowId: [Int: WindowServerInfo] = [:],
        preservingPIDsByWindowId: [Int: pid_t] = [:],
        identityDependencyPIDsByWindowId: [Int: Set<pid_t>] = [:],
        requiresTitleForApp: (String?, String?) -> Bool = { _, _ in false }
    ) async throws -> FullRescanEnumerationSnapshot {
        try Task.checkCancellation()
        garbageCollectContexts()
        let enumeration: FullRescanEnumeration
        switch scope {
        case .all:
            enumeration = try await fullRescanEnumeration(
                preservingPIDsByWindowId: preservingPIDsByWindowId,
                requiresTitleForApp: requiresTitleForApp
            )
        case .targeted:
            enumeration = try await targetedFullRescanEnumeration(
                inputs: FullRescanTargetInputs(
                    scope: scope,
                    resolvedTargetPIDs: resolvedTargetPIDs,
                    resolvedTargetWindowIds: resolvedTargetWindowIds,
                    preservingPIDsByWindowId: preservingPIDsByWindowId,
                    identityDependencyPIDsByWindowId: identityDependencyPIDsByWindowId
                ),
                discoveryEvidence: targetedFullRescanDiscoveryEvidence(supplementalWindowServerInfoByWindowId),
                requiresTitleForApp: requiresTitleForApp
            )
        }
        return try await finalizeFullRescanSnapshot(enumeration, preservingPIDsByWindowId: preservingPIDsByWindowId)
    }

    private func fullRescanEnumeration(
        preservingPIDsByWindowId: [Int: pid_t],
        requiresTitleForApp: (String?, String?) -> Bool
    ) async throws -> FullRescanEnumeration {
        var discoveryEvidence = fullRescanDiscoveryEvidence()
        _ = try await mergeFullRescanWindowServerEvidence(
            windowIds: Set(preservingPIDsByWindowId.keys),
            expectedPIDsByWindowId: preservingPIDsByWindowId,
            into: &discoveryEvidence
        )
        var runningApplications = NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            return pid > 0 ? (pid: pid, app: app) : nil
        }
        let knownPIDs = discoveryEvidence.pidsWithWindows.union(preservingPIDsByWindowId.values)
        runningApplications.append(contentsOf: fullRescanRunningApplications(
            for: knownPIDs.subtracting(runningApplications.map(\.pid))
        ))
        let appTargets = fullRescanAppTargets(
            runningApplications,
            selection: FullRescanAppTargetSelection(
                discoveryEvidence: discoveryEvidence,
                preservingPIDsByWindowId: preservingPIDsByWindowId,
                persistentEvidencePIDs: [],
                includedPIDs: nil,
                allowsEvidenceFreeOneShot: false
            ),
            requiresTitleForApp: requiresTitleForApp
        )
        let enumerationResults = try await enumerateFullRescanApps(appTargets)
        let coverage = FullRescanEnumerationCoverage(
            targetPIDs: Set(appTargets.map(\.pid)),
            dependencyPIDs: [],
            targetPIDsByDependencyPID: [:],
            unavailableTargetPIDs: [],
            unavailableDependencyPIDs: [],
            exactWindowIds: nil
        )
        return FullRescanEnumeration(
            appTargets: appTargets,
            results: enumerationResults,
            coverage: coverage,
            discoveryEvidence: discoveryEvidence
        )
    }

    func targetedFullRescanEnumeration(
        inputs: FullRescanTargetInputs,
        discoveryEvidence initialDiscoveryEvidence: FullRescanDiscoveryEvidence,
        requiresTitleForApp: (String?, String?) -> Bool
    ) async throws -> FullRescanEnumeration {
        var discoveryEvidence = initialDiscoveryEvidence
        let targetedAppPIDs = inputs.scope.appPIDs
        let nativeSpaceWindowIds = inputs.scope.nativeSpaceWindowIds
        let preservedTargetWindowIds = Set(
            inputs.preservingPIDsByWindowId.compactMap { windowId, pid in
                targetedAppPIDs.contains(pid) || nativeSpaceWindowIds.contains(windowId)
                    ? windowId
                    : nil
            }
        )
        let windowServerEvidenceSucceeded = try await mergeFullRescanWindowServerEvidence(
            windowIds: preservedTargetWindowIds,
            into: &discoveryEvidence
        )
        guard let resolution = FullRescanTargetResolution.fullRescanTargetResolution(
            inputs,
            ownerPIDByWindowId: discoveryEvidence.ownerPIDByWindowId
        ) else {
            return .empty(discoveryEvidence: discoveryEvidence)
        }

        var traversal = TargetedFullRescanTraversal(
            inputs: inputs,
            resolution: resolution,
            discoveryEvidence: discoveryEvidence,
            windowServerEvidenceSucceeded: windowServerEvidenceSucceeded,
            persistentEvidencePIDs: Set(inputs.preservingPIDsByWindowId.values)
                .union(inputs.identityDependencyPIDsByWindowId.values.joined())
        )
        try await traversal.enumerateTargets(manager: self, requiresTitleForApp: requiresTitleForApp)
        try await traversal.enumerateDependencies(manager: self, requiresTitleForApp: requiresTitleForApp)
        return traversal.finish()
    }
}

@MainActor
private struct TargetedFullRescanTraversal {
    let inputs: FullRescanTargetInputs
    var resolution: FullRescanTargetResolution
    var discoveryEvidence: FullRescanDiscoveryEvidence
    var windowServerEvidenceSucceeded: Bool
    var appTargets: [FullRescanAppTarget] = []
    var attemptedPIDs: Set<pid_t> = []
    var unavailableTargetPIDs: Set<pid_t> = []
    var unavailableDependencyPIDs: Set<pid_t> = []
    var results: [FullRescanAppEnumerationResult] = []

    let persistentEvidencePIDs: Set<pid_t>

    mutating func enumerateTargets(manager: AXManager, requiresTitleForApp: (String?, String?) -> Bool) async throws {
        let targetInspectionWindowIdsByPID = targetInspectionWindowIds()
        let targetAppTargets = manager.fullRescanAppTargets(
            manager.fullRescanRunningApplications(for: resolution.targetPIDs),
            selection: FullRescanAppTargetSelection(
                discoveryEvidence: discoveryEvidence,
                preservingPIDsByWindowId: inputs.preservingPIDsByWindowId,
                persistentEvidencePIDs: persistentEvidencePIDs,
                includedPIDs: resolution.targetPIDs,
                includedWindowIdsByPID: targetInspectionWindowIdsByPID,
                allowsEvidenceFreeOneShot: true
            ),
            requiresTitleForApp: requiresTitleForApp
        )
        appTargets = targetAppTargets
        attemptedPIDs = Set(targetAppTargets.map(\.pid))
        unavailableTargetPIDs = resolution.targetPIDs.subtracting(attemptedPIDs)
        results = try await manager.enumerateFullRescanApps(targetAppTargets).map { result in
            let windows = resolution.explicitAppPIDs.contains(result.pid)
                ? result.windows
                : result.windows.filter {
                    resolution.resolvedTargetWindowIds.contains($0.axRef.windowId)
                }
            return FullRescanAppEnumerationResult(
                pid: result.pid,
                route: result.route,
                windows: windows,
                failed: result.failed,
                callbackGeneration: result.callbackGeneration
            )
        }
        if try await !manager.mergeFullRescanWindowServerEvidence(
            for: results,
            into: &discoveryEvidence
        ) {
            windowServerEvidenceSucceeded = false
        }
        FullRescanTargetResolution.includeFullRescanTargetWindows(
            results,
            in: &resolution,
            preservingPIDsByWindowId: inputs.preservingPIDsByWindowId,
            ownerPIDByWindowId: discoveryEvidence.ownerPIDByWindowId,
            identityDependencyPIDsByWindowId: inputs.identityDependencyPIDsByWindowId
        )
    }

    mutating func enumerateDependencies(
        manager: AXManager,
        requiresTitleForApp: (String?, String?) -> Bool
    ) async throws {
        while true {
            try Task.checkCancellation()
            let pendingDependencyPIDs = resolution.dependencyPIDs.subtracting(attemptedPIDs)
            guard !pendingDependencyPIDs.isEmpty else { break }
            attemptedPIDs.formUnion(pendingDependencyPIDs)
            let dependencyTargets = dependencyTargets(
                for: pendingDependencyPIDs,
                manager: manager,
                requiresTitleForApp: requiresTitleForApp
            )
            let dependencyTargetPIDs = Set(dependencyTargets.map(\.pid))
            unavailableDependencyPIDs.formUnion(
                pendingDependencyPIDs.subtracting(dependencyTargetPIDs)
            )
            appTargets.append(contentsOf: dependencyTargets)
            let dependencyResults = try await manager.enumerateFullRescanApps(dependencyTargets).map { result in
                FullRescanAppEnumerationResult(
                    pid: result.pid,
                    route: result.route,
                    windows: result.windows.filter {
                        resolution.relevantWindowIds.contains($0.axRef.windowId)
                    },
                    failed: result.failed,
                    callbackGeneration: result.callbackGeneration
                )
            }
            if try await !manager.mergeFullRescanWindowServerEvidence(
                for: dependencyResults,
                into: &discoveryEvidence
            ) {
                windowServerEvidenceSucceeded = false
            }
            results.append(contentsOf: dependencyResults)
            FullRescanTargetResolution.includeFullRescanDependencyWindows(
                dependencyResults,
                in: &resolution,
                preservingPIDsByWindowId: inputs.preservingPIDsByWindowId,
                ownerPIDByWindowId: discoveryEvidence.ownerPIDByWindowId,
                identityDependencyPIDsByWindowId: inputs.identityDependencyPIDsByWindowId
            )
        }
    }

    mutating func finish() -> FullRescanEnumeration {
        if !windowServerEvidenceSucceeded {
            unavailableTargetPIDs.formUnion(resolution.targetPIDs)
        }

        return FullRescanEnumeration(
            appTargets: appTargets,
            results: results,
            coverage: FullRescanEnumerationCoverage(
                targetPIDs: resolution.targetPIDs,
                dependencyPIDs: resolution.dependencyPIDs,
                targetPIDsByDependencyPID: resolution.targetPIDsByDependencyPID,
                unavailableTargetPIDs: unavailableTargetPIDs,
                unavailableDependencyPIDs: unavailableDependencyPIDs,
                exactWindowIds: resolution.relevantWindowIds
            ),
            discoveryEvidence: discoveryEvidence
        )
    }

    private func dependencyTargets(
        for pendingDependencyPIDs: Set<pid_t>,
        manager: AXManager,
        requiresTitleForApp: (String?, String?) -> Bool
    ) -> [FullRescanAppTarget] {
        return manager.fullRescanAppTargets(
            manager.fullRescanRunningApplications(for: pendingDependencyPIDs),
            selection: FullRescanAppTargetSelection(
                discoveryEvidence: discoveryEvidence,
                preservingPIDsByWindowId: inputs.preservingPIDsByWindowId,
                persistentEvidencePIDs: persistentEvidencePIDs
                    .union(pendingDependencyPIDs),
                includedPIDs: pendingDependencyPIDs,
                includedWindowIdsByPID: Dictionary(
                    uniqueKeysWithValues: pendingDependencyPIDs.map {
                        ($0, resolution.relevantWindowIds)
                    }
                ),
                allowsEvidenceFreeOneShot: true
            ),
            requiresTitleForApp: requiresTitleForApp
        )
    }

    private func targetInspectionWindowIds() -> [pid_t: Set<Int>] {
        var targetInspectionWindowIdsByPID: [pid_t: Set<Int>] = [:]
        for pid in resolution.targetPIDs where !resolution.explicitAppPIDs.contains(pid) {
            targetInspectionWindowIdsByPID[pid] = Set(
                resolution.targetPIDsByWindowId.compactMap { windowId, targetPIDs in
                    targetPIDs.contains(pid) ? windowId : nil
                }
            )
        }
        return targetInspectionWindowIdsByPID
    }
}

extension FullRescanEnumeration {
    fileprivate static func empty(discoveryEvidence: FullRescanDiscoveryEvidence) -> Self {
        return Self(
            appTargets: [],
            results: [],
            coverage: FullRescanEnumerationCoverage(
                targetPIDs: [],
                dependencyPIDs: [],
                targetPIDsByDependencyPID: [:],
                unavailableTargetPIDs: [],
                unavailableDependencyPIDs: [],
                exactWindowIds: []
            ),
            discoveryEvidence: discoveryEvidence
        )
    }
}

extension AXManager {
    func finalizeFullRescanSnapshot(
        _ enumeration: FullRescanEnumeration,
        preservingPIDsByWindowId: [Int: pid_t]
    ) async throws -> FullRescanEnumerationSnapshot {
        let activationPolicyByPID = Dictionary(
            uniqueKeysWithValues: enumeration.appTargets.map { ($0.pid, $0.app.activationPolicy) }
        )
        let appsByPID = Dictionary(
            uniqueKeysWithValues: enumeration.appTargets.map { ($0.pid, $0.app) }
        )
        try Task.checkCancellation()
        let initialCollection = collectFullRescanCandidates(
            enumeration.results,
            discoveryEvidence: enumeration.discoveryEvidence
        )
        try Task.checkCancellation()
        var collection = initialCollection
        collection.failedPIDs.formUnion(enumeration.coverage.unavailableTargetPIDs)
        collection.failedPIDs.formUnion(enumeration.coverage.unavailableDependencyPIDs)
        var selected = FullRescanCandidateSelection.selectFullRescanCandidates(
            collection.candidatesByWindowId,
            activationPolicyByPID: activationPolicyByPID,
            preservingPIDsByWindowId: preservingPIDsByWindowId
        )
        let failedPromotions = try await promoteOneShotCandidates(selected, appsByPID: appsByPID)
        try Task.checkCancellation()
        removeFailedFullRescanPromotions(
            failedPromotions,
            selected: &selected,
            failedPIDs: &collection.failedPIDs,
            preservingPIDsByWindowId: preservingPIDsByWindowId
        )
        var successfullyEnumeratedPIDs = Set(
            enumeration.results.lazy.filter { !$0.failed }.map(\.pid)
        )
        successfullyEnumeratedPIDs.subtract(collection.failedPIDs)
        let authoritativeTargetPIDs = FullRescanTargetResolution.authoritativeFullRescanTargetPIDs(
            targetPIDs: enumeration.coverage.targetPIDs,
            successfullyEnumeratedPIDs: successfullyEnumeratedPIDs,
            failedPIDs: collection.failedPIDs,
            dependencyPIDs: enumeration.coverage.dependencyPIDs,
            targetPIDsByDependencyPID: enumeration.coverage.targetPIDsByDependencyPID
        )

        try await updateFullRescanOrdering(&selected)
        try Task.checkCancellation()
        recordSelectedFullRescanCandidates(selected)
        return enumeration.snapshot(
            selected: selected,
            collection: &collection,
            successfullyEnumeratedPIDs: successfullyEnumeratedPIDs,
            authoritativeTargetPIDs: authoritativeTargetPIDs
        )
    }

    private func updateFullRescanOrdering(_ selected: inout [FullRescanWindowCandidate]) async throws {
        let orderedWindowIds = Set(selected.compactMap { UInt32(exactly: $0.windowId) })
        if !orderedWindowIds.isEmpty,
           let ordering = try await fullRescanWindowOrderingProvider(orderedWindowIds)
        {
            for index in selected.indices {
                let candidate = selected[index]
                guard let windowId = UInt32(exactly: candidate.windowId),
                      let info = ordering[windowId],
                      info.id == windowId,
                      info.pid == (candidate.windowServerOwnerPID ?? candidate.pid)
                else { continue }
                selected[index].windowServerInfo = info
            }
        }
    }

    func collectFullRescanCandidates(
        _ results: [FullRescanAppEnumerationResult],
        discoveryEvidence: FullRescanDiscoveryEvidence
    ) -> FullRescanCandidateCollection {
        var collection = FullRescanCandidateCollection(
            candidatesByWindowId: [:],
            identityAliasesByWindowId: [:],
            failedPIDs: []
        )
        for result in results {
            if result.failed {
                collection.failedPIDs.insert(result.pid)
            }
            for window in result.windows {
                let windowId = window.axRef.windowId
                let ownerPID = discoveryEvidence.ownerPIDByWindowId[windowId]
                appendFullRescanAliases(
                    for: window,
                    logicalPID: result.pid,
                    ownerPID: ownerPID,
                    to: &collection.identityAliasesByWindowId
                )
                let candidate = FullRescanWindowCandidate(
                    enumeratedWindow: window,
                    logicalPID: result.pid,
                    windowServerInfo: discoveryEvidence.windowServerInfoByWindowId[windowId],
                    windowServerOwnerPID: ownerPID,
                    enumerationRoute: result.route,
                    callbackGeneration: result.callbackGeneration
                )
                collection.candidatesByWindowId[windowId, default: []].append(candidate)
                recordFullRescanCandidate(candidate)
            }
        }
        return collection
    }

    func appendFullRescanAliases(
        for window: AXEnumeratedWindow,
        logicalPID: pid_t,
        ownerPID: pid_t?,
        to aliasesByWindowId: inout [Int: FullRescanWindowIdentityAliases]
    ) {
        let windowId = window.axRef.windowId
        var aliases = aliasesByWindowId[windowId] ?? .init()
        aliases.pids.insert(logicalPID)
        if let axPid = window.axPid {
            aliases.pids.insert(axPid)
        }
        if let ownerPID {
            aliases.pids.insert(ownerPID)
        }
        if !aliases.axRefs.contains(where: { CFEqual($0.element, window.axRef.element) }) {
            aliases.axRefs.append(window.axRef)
        }
        aliasesByWindowId[windowId] = aliases
    }

    func recordFullRescanCandidate(_ candidate: FullRescanWindowCandidate) {
    }

    func promoteOneShotCandidates(
        _ candidates: [FullRescanWindowCandidate],
        appsByPID: [pid_t: NSRunningApplication]
    ) async throws -> Set<pid_t> {
        try Task.checkCancellation()
        var failedPIDs: Set<pid_t> = []
        try await FullRescanCandidateSelection.forEachOneShotPromotionBatch(candidates) { pid, _ in
            try Task.checkCancellation()
            guard let app = appsByPID[pid] else {
                failedPIDs.insert(pid)
                return
            }
            let hadContext = AppAXContextRegistry.contexts[pid] != nil
            var callbackGeneration: UInt64?
            do {
                guard let context = try await AppAXContextRegistry.getOrCreate(app, pid: pid) else {
                    failedPIDs.insert(pid)
                    if !hadContext {
                        destroyContextIfPresent(for: pid, reason: "promotion-failed")
                    }
                    return
                }
                callbackGeneration = context.callbackGeneration
            } catch is CancellationError {
                if !hadContext {
                    destroyContextIfPresent(for: pid, reason: "promotion-cancelled")
                }
                throw CancellationError()
            } catch {
                failedPIDs.insert(pid)
                if !hadContext {
                    destroyContextIfPresent(for: pid, reason: "promotion-failed")
                }
                Self.recordFullRescanEnumerationFailure(
                    app,
                    pid: pid,
                    reason: "promotion_\(error)",
                    callbackGeneration: callbackGeneration
                )
            }
        }
        return failedPIDs
    }

    private func recordSelectedFullRescanCandidates(_ selected: [FullRescanWindowCandidate]) {}

    private func removeFailedFullRescanPromotions(
        _ failedPromotions: Set<pid_t>,
        selected: inout [FullRescanWindowCandidate],
        failedPIDs: inout Set<pid_t>,
        preservingPIDsByWindowId: [Int: pid_t]
    ) {
        if !failedPromotions.isEmpty {
            failedPIDs.formUnion(failedPromotions)
            for candidate in selected
                where candidate.enumerationRoute == .oneShot && failedPromotions.contains(candidate.pid)
            {
                if let preservedPID = preservingPIDsByWindowId[candidate.windowId] {
                    failedPIDs.insert(preservedPID)
                }
            }
            selected.removeAll {
                $0.enumerationRoute == .oneShot && failedPromotions.contains($0.pid)
            }
        }
    }
}

extension AXManager {
    func targetedFullRescanDiscoveryEvidence(
        _ windowServerInfoByWindowId: [Int: WindowServerInfo]
    ) -> FullRescanDiscoveryEvidence {
        var evidence = FullRescanDiscoveryEvidence(
            pidsWithWindows: [],
            windowServerInfoByWindowId: [:],
            ownerPIDByWindowId: [:]
        )
        for (windowId, info) in windowServerInfoByWindowId where Int(info.id) == windowId {
            evidence.pidsWithWindows.insert(info.pid)
            evidence.windowServerInfoByWindowId[windowId] = info
            evidence.ownerPIDByWindowId[windowId] = info.pid
        }
        return evidence
    }

    @discardableResult
    func mergeFullRescanWindowServerEvidence(
        for results: [FullRescanAppEnumerationResult],
        into evidence: inout FullRescanDiscoveryEvidence
    ) async throws -> Bool {
        let windowIds = Set(results.lazy.flatMap(\.windows).map(\.axRef.windowId))
        return try await mergeFullRescanWindowServerEvidence(windowIds: windowIds, into: &evidence)
    }

    @discardableResult
    func mergeFullRescanWindowServerEvidence(
        windowIds: Set<Int>,
        expectedPIDsByWindowId: [Int: pid_t]? = nil,
        into evidence: inout FullRescanDiscoveryEvidence
    ) async throws -> Bool {
        guard let windowInfoById = try await queryFullRescanWindowServerEvidence(
            windowIds: windowIds,
            excludingWindowIds: Set(evidence.windowServerInfoByWindowId.keys),
            expectedPIDsByWindowId: expectedPIDsByWindowId
        ) else {
            return false
        }
        for (key, info) in windowInfoById {
            evidence.pidsWithWindows.insert(info.pid)
            evidence.windowServerInfoByWindowId[key] = info
            evidence.ownerPIDByWindowId[key] = info.pid
        }
        return true
    }

    func queryFullRescanWindowServerEvidence(
        windowIds: Set<Int>,
        excludingWindowIds: Set<Int>,
        expectedPIDsByWindowId: [Int: pid_t]? = nil
    ) async throws -> [Int: WindowServerInfo]? {
        let missingWindowIds = Set(
            windowIds.subtracting(excludingWindowIds).compactMap(UInt32.init(exactly:))
        )
        guard !missingWindowIds.isEmpty else { return [:] }
        let queriedInfoById = try await fullRescanWindowInfoProvider(missingWindowIds)
        try Task.checkCancellation()
        guard let queriedInfoById else {
            return nil
        }
        return Dictionary(
            uniqueKeysWithValues: queriedInfoById.compactMap { windowId, info in
                let key = Int(windowId)
                if let expectedPIDsByWindowId,
                   expectedPIDsByWindowId[key] != info.pid
                {
                    return nil
                }
                return (key, info)
            }
        )
    }

    func fullRescanRunningApplications(
        for pids: Set<pid_t>
    ) -> [(pid: pid_t, app: NSRunningApplication)] {
        pids.sorted().compactMap { pid in
            guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return (pid, app)
        }
    }

    func fullRescanAppTargets(
        _ runningApplications: [(pid: pid_t, app: NSRunningApplication)],
        selection: FullRescanAppTargetSelection,
        requiresTitleForApp: (String?, String?) -> Bool
    ) -> [FullRescanAppTarget] {
        let existingContextPIDs = Set(AppAXContextRegistry.contexts.keys)
        let preservingPIDs = Set(selection.preservingPIDsByWindowId.values)
        return runningApplications.compactMap { pid, app in
            guard selection.includedPIDs?.contains(pid) ?? true,
                  Self.shouldTrack(app, pid: pid)
            else {
                return nil
            }
            let route = AXWindowInspectionContext.fullRescanEnumerationRoute(
                activationPolicy: app.activationPolicy,
                hasDiscoveryEvidence: selection.discoveryEvidence.pidsWithWindows.contains(pid),
                hasContext: existingContextPIDs.contains(pid),
                hasPreservedState: preservingPIDs.contains(pid)
                    || selection.persistentEvidencePIDs.contains(pid)
            ) ?? (selection.allowsEvidenceFreeOneShot ? .oneShot : nil)
            guard let route else { return nil }
            return FullRescanAppTarget(
                pid: pid,
                app: app,
                route: route,
                inspectionContext: AXWindowInspectionContext.fullRescanInspectionContext(
                    activationPolicy: app.activationPolicy,
                    bundleId: app.bundleIdentifier,
                    appName: app.localizedName,
                    requiresTitleForApp: requiresTitleForApp
                ),
                includedWindowIds: selection.includedWindowIdsByPID[pid]
            )
        }
    }

    func fullRescanDiscoveryEvidence() -> FullRescanDiscoveryEvidence {
        let visibleWindows = SkyLight.shared.queryAllVisibleWindows()
        var evidence = FullRescanDiscoveryEvidence(
            pidsWithWindows: Set(visibleWindows.map { $0.pid }),
            windowServerInfoByWindowId: [:],
            ownerPIDByWindowId: [:]
        )
        for window in visibleWindows {
            evidence.windowServerInfoByWindowId[Int(window.id)] = window
            evidence.ownerPIDByWindowId[Int(window.id)] = pid_t(window.pid)
        }
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return evidence
        }
        for window in windows {
            guard let pidNumber = window[kCGWindowOwnerPID as String] as? Int,
                  let windowNumber = window[kCGWindowNumber as String] as? Int,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let alpha = window[kCGWindowAlpha as String] as? Double,
                  alpha > 0
            else { continue }
            let pid = pid_t(pidNumber)
            evidence.pidsWithWindows.insert(pid)
            evidence.ownerPIDByWindowId[windowNumber] = evidence.ownerPIDByWindowId[windowNumber] ?? pid
        }
        return evidence
    }
}

extension AXManager {
    struct FullRescanEnumerationSnapshot {
        let windows: [FullRescanWindowCandidate]
        let successfullyEnumeratedPIDs: Set<pid_t>
        let failedPIDs: Set<pid_t>
        let authoritativeTargetPIDs: Set<pid_t>
        let exactWindowIds: Set<Int>?
        let identityAliasesByWindowId: [Int: FullRescanWindowIdentityAliases]
        let windowServerInfoByWindowId: [Int: WindowServerInfo]
    }
}

private let maxConcurrentFullRescanEnumerations = 4

extension AXManager {
    func enumerateFullRescanApps(
        _ targets: [FullRescanAppTarget]
    ) async throws -> [FullRescanAppEnumerationResult] {
        try await boundedFullRescanMap(
            targets,
            maxConcurrent: maxConcurrentFullRescanEnumerations,
            priority: { $0.route == .oneShot ? .utility : nil },
            operation: { target in
                try await Self.enumerateFullRescanApp(
                    target.app,
                    pid: target.pid,
                    route: target.route,
                    inspectionContext: target.inspectionContext,
                    includedWindowIds: target.includedWindowIds
                )
            }
        )
    }

    nonisolated static func enumerateFullRescanApp(
        _ app: NSRunningApplication,
        pid: pid_t,
        route: FullRescanEnumerationRoute,
        inspectionContext: AXWindowInspectionContext,
        includedWindowIds: Set<Int>?,
        isAppUnresponsive: @Sendable (pid_t) -> Bool? = SkyLight.isAppUnresponsive
    ) async throws -> FullRescanAppEnumerationResult {
        try Task.checkCancellation()
        let unresponsive = isAppUnresponsive(pid)
        try Task.checkCancellation()
        if unresponsive == true {
            recordFullRescanEnumerationFailure(app, pid: pid, reason: "app_unresponsive")
            return .failed(pid: pid, route: route, callbackGeneration: nil)
        }
        var callbackGeneration: UInt64?
        do {
            let windows: [AXEnumeratedWindow]
            switch route {
            case .persistent:
                guard let context = try await AppAXContextRegistry.getOrCreate(app, pid: pid) else {
                    recordFullRescanEnumerationFailure(app, pid: pid, reason: "context_unavailable")
                    return .failed(pid: pid, route: route, callbackGeneration: nil)
                }
                callbackGeneration = context.callbackGeneration
                windows = try await context.getWindowsAsync(
                    timeoutSeconds: Self.perAppTimeout,
                    includeTitle: inspectionContext.includeTitle,
                    includedWindowIds: includedWindowIds
                )
            case .oneShot:
                windows = try enumerateOneShotRescanApp(
                    app,
                    pid: pid,
                    inspectionContext: inspectionContext,
                    includedWindowIds: includedWindowIds
                )
            }
            return .init(
                pid: pid,
                route: route,
                windows: windows,
                failed: false,
                callbackGeneration: callbackGeneration
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            recordFullRescanEnumerationFailure(
                app,
                pid: pid,
                reason: String(describing: error),
                callbackGeneration: callbackGeneration
            )
            return .failed(pid: pid, route: route, callbackGeneration: callbackGeneration)
        }
    }

    nonisolated static func recordFullRescanEnumerationFailure(
        _ app: NSRunningApplication,
        pid: pid_t,
        reason: String,
        callbackGeneration: UInt64? = nil
    ) {
    }

    private nonisolated static func enumerateOneShotRescanApp(
        _ app: NSRunningApplication,
        pid: pid_t,
        inspectionContext: AXWindowInspectionContext,
        includedWindowIds: Set<Int>?
    ) throws -> [AXEnumeratedWindow] {
        let windows = try AXWindowEnumerationInspector.enumerateApplication(
            pid: pid,
            timeout: Self.perAppTimeout,
            context: inspectionContext,
            includedWindowIds: includedWindowIds
        )
        try Task.checkCancellation()
        return windows
    }
}

extension AXWindowInspectionContext {
    static func fullRescanInspectionContext(
        activationPolicy: NSApplication.ActivationPolicy,
        bundleId: String?,
        appName: String?,
        requiresTitleForApp: (String?, String?) -> Bool
    ) -> AXWindowInspectionContext {
        AXWindowInspectionContext(
            appPolicy: activationPolicy,
            bundleId: bundleId,
            includeTitle: requiresTitleForApp(bundleId, appName)
        )
    }

    static func fullRescanEnumerationRoute(
        activationPolicy: NSApplication.ActivationPolicy,
        hasDiscoveryEvidence: Bool,
        hasContext: Bool,
        hasPreservedState: Bool
    ) -> FullRescanEnumerationRoute? {
        guard activationPolicy != .prohibited else { return nil }
        if hasDiscoveryEvidence || hasContext || hasPreservedState {
            return .persistent
        }
        return activationPolicy == .regular ? .oneShot : nil
    }
}
