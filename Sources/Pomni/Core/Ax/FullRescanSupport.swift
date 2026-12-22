// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

private struct IndexedAsyncValue<Value: Sendable>: Sendable {
    let index: Int
    let value: Value
}

func boundedFullRescanMap<Input: Sendable, Output: Sendable>(
    _ inputs: [Input],
    maxConcurrent: Int,
    priority: @Sendable @escaping (Input) -> TaskPriority? = { _ in nil },
    operation: @Sendable @escaping (Input) async throws -> Output
) async throws -> [Output] {
    guard !inputs.isEmpty else { return [] }
    precondition(maxConcurrent > 0)
    return try await withThrowingTaskGroup(of: IndexedAsyncValue<Output>.self) { group in
        var nextIndex = 0
        let initialCount = min(maxConcurrent, inputs.count)
        for index in 0 ..< initialCount {
            try Task.checkCancellation()
            let input = inputs[index]
            guard group.addTaskUnlessCancelled(priority: priority(input), operation: {
                IndexedAsyncValue(index: index, value: try await operation(input))
            }) else { throw CancellationError() }
            nextIndex += 1
        }

        var completed: [IndexedAsyncValue<Output>] = []
        completed.reserveCapacity(inputs.count)
        while let result = try await group.next() {
            completed.append(result)
            try Task.checkCancellation()
            if nextIndex < inputs.count {
                let index = nextIndex
                let input = inputs[index]
                guard group.addTaskUnlessCancelled(priority: priority(input), operation: {
                    IndexedAsyncValue(index: index, value: try await operation(input))
                }) else { throw CancellationError() }
                nextIndex += 1
            }
        }
        completed.sort { $0.index < $1.index }
        return completed.map(\.value)
    }
}

struct FullRescanAppEnumerationResult: Sendable {
    let pid: pid_t
    let route: FullRescanEnumerationRoute
    let windows: [AXEnumeratedWindow]
    let failed: Bool
    let callbackGeneration: UInt64?
}

extension FullRescanAppEnumerationResult {
    static func failed(
        pid: pid_t,
        route: FullRescanEnumerationRoute,
        callbackGeneration: UInt64?
    ) -> Self {
        .init(pid: pid, route: route, windows: [], failed: true, callbackGeneration: callbackGeneration)
    }
}

struct FullRescanAppTargetSelection {
    let discoveryEvidence: FullRescanDiscoveryEvidence
    let preservingPIDsByWindowId: [Int: pid_t]
    let persistentEvidencePIDs: Set<pid_t>
    let includedPIDs: Set<pid_t>?
    var includedWindowIdsByPID: [pid_t: Set<Int>] = [:]
    let allowsEvidenceFreeOneShot: Bool
}

@MainActor
enum FullRescanCandidateSelection {
    static func selectFullRescanCandidates(
        _ candidatesByWindowId: [Int: [FullRescanWindowCandidate]],
        activationPolicyByPID: [pid_t: NSApplication.ActivationPolicy],
        preservingPIDsByWindowId: [Int: pid_t]
    ) -> [FullRescanWindowCandidate] {
        var selected: [FullRescanWindowCandidate] = []
        selected.reserveCapacity(candidatesByWindowId.count)
        for windowId in candidatesByWindowId.keys.sorted() {
            guard let candidates = candidatesByWindowId[windowId], var current = candidates.first else {
                continue
            }
            for candidate in candidates.dropFirst() {
                let preference = Self.fullRescanCandidatePreference(
                    candidate,
                    over: current,
                    activationPolicyByPID: activationPolicyByPID,
                    ownerPID: candidate.windowServerOwnerPID ?? current.windowServerOwnerPID,
                    existingPID: preservingPIDsByWindowId[windowId]
                )
                if preference.prefersCandidate {
                    current = candidate
                }
            }
            selected.append(current)
        }
        return selected
    }

    static func oneShotPromotionCandidatesByPID(
        _ selectedCandidates: [FullRescanWindowCandidate]
    ) -> [pid_t: [FullRescanWindowCandidate]] {
        Dictionary(
            grouping: selectedCandidates.filter { $0.enumerationRoute == .oneShot },
            by: \.pid
        )
    }

    static func forEachOneShotPromotionBatch(
        _ selectedCandidates: [FullRescanWindowCandidate],
        operation: (pid_t, [FullRescanWindowCandidate]) async throws -> Void
    ) async rethrows {
        let grouped = oneShotPromotionCandidatesByPID(selectedCandidates)
        for pid in grouped.keys.sorted() {
            guard let candidates = grouped[pid] else { continue }
            try await operation(pid, candidates)
        }
    }

    static func fullRescanCandidatePreference(
        _ candidate: FullRescanWindowCandidate,
        over current: FullRescanWindowCandidate,
        activationPolicyByPID: [pid_t: NSApplication.ActivationPolicy],
        ownerPID: pid_t?,
        existingPID: pid_t?
    ) -> FullRescanCandidatePreference {
        if candidate.isManageable != current.isManageable {
            return .init(prefersCandidate: candidate.isManageable, reason: .manageability)
        }
        let candidateIsExisting = candidate.pid == existingPID
        let currentIsExisting = current.pid == existingPID
        if candidateIsExisting != currentIsExisting {
            return .init(prefersCandidate: candidateIsExisting, reason: .preservedLogicalPID)
        }
        let candidateIsRegular = activationPolicyByPID[candidate.pid] == .regular
        let currentIsRegular = activationPolicyByPID[current.pid] == .regular
        if candidateIsRegular != currentIsRegular {
            return .init(prefersCandidate: candidateIsRegular, reason: .regularActivationPolicy)
        }
        let candidateHostsAXElement = candidate.pid == candidate.axPid
        let currentHostsAXElement = current.pid == current.axPid
        if candidateHostsAXElement != currentHostsAXElement {
            return .init(prefersCandidate: candidateHostsAXElement, reason: .axHostPID)
        }
        let candidateOwnsWindow = candidate.pid == ownerPID
        let currentOwnsWindow = current.pid == ownerPID
        if candidateOwnsWindow != currentOwnsWindow {
            return .init(prefersCandidate: candidateOwnsWindow, reason: .windowServerOwnerPID)
        }
        guard candidate.pid != current.pid else {
            return .init(prefersCandidate: false, reason: .stableFirstCandidate)
        }
        return .init(prefersCandidate: candidate.pid < current.pid, reason: .lowerPID)
    }
}

struct FullRescanAppTarget: Sendable {
    let pid: pid_t
    let app: NSRunningApplication
    let route: FullRescanEnumerationRoute
    let inspectionContext: AXWindowInspectionContext
    let includedWindowIds: Set<Int>?
}

struct FullRescanDiscoveryEvidence {
    var pidsWithWindows: Set<pid_t>
    var windowServerInfoByWindowId: [Int: WindowServerInfo]
    var ownerPIDByWindowId: [Int: pid_t]
}

struct FullRescanCandidateCollection {
    var candidatesByWindowId: [Int: [FullRescanWindowCandidate]]
    var identityAliasesByWindowId: [Int: FullRescanWindowIdentityAliases]
    var failedPIDs: Set<pid_t>
}

struct FullRescanEnumerationCoverage {
    let targetPIDs: Set<pid_t>
    let dependencyPIDs: Set<pid_t>
    let targetPIDsByDependencyPID: [pid_t: Set<pid_t>]
    let unavailableTargetPIDs: Set<pid_t>
    let unavailableDependencyPIDs: Set<pid_t>
    let exactWindowIds: Set<Int>?
}

struct FullRescanEnumeration {
    let appTargets: [FullRescanAppTarget]
    let results: [FullRescanAppEnumerationResult]
    let coverage: FullRescanEnumerationCoverage
    let discoveryEvidence: FullRescanDiscoveryEvidence
}

struct AXManagedWindowRebindAcknowledgement {
    let oldPID: pid_t
    let oldContext: AppAXContext?
    let oldCallbackGeneration: UInt64?
    let destinationContext: AppAXContext
    let destinationCallbackGeneration: UInt64
    let destinationBinding: AppAXWindowRebindBinding
}

enum FullRescanCandidatePreferenceReason: String, Equatable, Sendable {
    case manageability = "manageability"
    case preservedLogicalPID = "preserved_logical_pid"
    case regularActivationPolicy = "regular_activation_policy"
    case axHostPID = "ax_host_pid"
    case windowServerOwnerPID = "window_server_owner_pid"
    case lowerPID = "lower_pid"
    case stableFirstCandidate = "stable_first_candidate"
}

struct FullRescanCandidatePreference: Equatable, Sendable {
    let prefersCandidate: Bool
    let reason: FullRescanCandidatePreferenceReason
}

struct FullRescanWindowIdentityAliases {
    var pids: Set<pid_t> = []
    var axRefs: [AXWindowRef] = []
}

extension FullRescanEnumeration {
    func snapshot(
        selected: [FullRescanWindowCandidate],
        collection: inout FullRescanCandidateCollection,
        successfullyEnumeratedPIDs: Set<pid_t>,
        authoritativeTargetPIDs: Set<pid_t>
    ) -> AXManager.FullRescanEnumerationSnapshot {
        let selectedWindowIds = Set(selected.map(\.windowId))
        collection.identityAliasesByWindowId = collection.identityAliasesByWindowId.filter {
            selectedWindowIds.contains($0.key)
        }
        let windowServerInfoByWindowId: [Int: WindowServerInfo]
        if let exactWindowIds = coverage.exactWindowIds {
            windowServerInfoByWindowId = discoveryEvidence.windowServerInfoByWindowId.filter {
                exactWindowIds.contains($0.key)
            }
        } else {
            windowServerInfoByWindowId = discoveryEvidence.windowServerInfoByWindowId
        }
        return .init(
            windows: selected,
            successfullyEnumeratedPIDs: successfullyEnumeratedPIDs,
            failedPIDs: collection.failedPIDs,
            authoritativeTargetPIDs: authoritativeTargetPIDs,
            exactWindowIds: coverage.exactWindowIds,
            identityAliasesByWindowId: collection.identityAliasesByWindowId,
            windowServerInfoByWindowId: windowServerInfoByWindowId
        )
    }
}

struct FullRescanTargetInputs {
    let scope: RescanScope
    let resolvedTargetPIDs: Set<pid_t>
    let resolvedTargetWindowIds: Set<Int>
    let preservingPIDsByWindowId: [Int: pid_t]
    let identityDependencyPIDsByWindowId: [Int: Set<pid_t>]
}

struct FullRescanTargetResolution: Equatable {
    let explicitAppPIDs: Set<pid_t>
    let resolvedTargetPIDs: Set<pid_t>
    let resolvedTargetWindowIds: Set<Int>
    let targetPIDs: Set<pid_t>
    let nativeSpaceIds: Set<UInt64>
    let nativeSpaceWindowIdsByPID: [pid_t: Set<Int>]
    let createdWindowIds: Set<Int>
    var relevantWindowIds: Set<Int>
    var targetPIDsByWindowId: [Int: Set<pid_t>]
    var dependencyPIDs: Set<pid_t>
    var targetPIDsByDependencyPID: [pid_t: Set<pid_t>]

    var effectiveScope: RescanScope {
        .targeted(
            appPIDs: targetPIDs.union(dependencyPIDs),
            nativeSpaceIds: nativeSpaceIds,
            nativeSpaceWindowIdsByPID: nativeSpaceWindowIdsByPID,
            createdWindowIds: createdWindowIds
        )
    }
}

extension FullRescanTargetResolution {
    static func fullRescanTargetResolution(
        _ inputs: FullRescanTargetInputs,
        ownerPIDByWindowId: [Int: pid_t]
    ) -> FullRescanTargetResolution? {
        guard case let .targeted(
            requestedPIDs,
            nativeSpaceIds,
            nativeSpaceWindowIdsByPID,
            createdWindowIds
        ) = inputs.scope else {
            return nil
        }
        let targetPIDs = requestedPIDs.union(inputs.resolvedTargetPIDs)
        var relevantWindowIds = createdWindowIds
        var targetPIDsByWindowId: [Int: Set<pid_t>] = [:]
        for (windowId, pid) in inputs.preservingPIDsByWindowId where requestedPIDs.contains(pid) {
            relevantWindowIds.insert(windowId)
            targetPIDsByWindowId[windowId, default: []].insert(pid)
        }
        for (windowId, pid) in ownerPIDByWindowId where requestedPIDs.contains(pid) {
            relevantWindowIds.insert(windowId)
            targetPIDsByWindowId[windowId, default: []].insert(pid)
        }
        relevantWindowIds.formUnion(inputs.resolvedTargetWindowIds)
        for windowId in inputs.resolvedTargetWindowIds {
            if let pid = inputs.preservingPIDsByWindowId[windowId], targetPIDs.contains(pid) {
                targetPIDsByWindowId[windowId, default: []].insert(pid)
            }
            if let pid = ownerPIDByWindowId[windowId], targetPIDs.contains(pid) {
                targetPIDsByWindowId[windowId, default: []].insert(pid)
            }
        }
        var resolution = FullRescanTargetResolution(
            explicitAppPIDs: requestedPIDs,
            resolvedTargetPIDs: inputs.resolvedTargetPIDs,
            resolvedTargetWindowIds: inputs.resolvedTargetWindowIds,
            targetPIDs: targetPIDs,
            nativeSpaceIds: nativeSpaceIds,
            nativeSpaceWindowIdsByPID: nativeSpaceWindowIdsByPID,
            createdWindowIds: createdWindowIds,
            relevantWindowIds: relevantWindowIds,
            targetPIDsByWindowId: targetPIDsByWindowId,
            dependencyPIDs: [],
            targetPIDsByDependencyPID: [:]
        )
        includeFullRescanKnownDependencies(
            in: &resolution,
            preservingPIDsByWindowId: inputs.preservingPIDsByWindowId,
            ownerPIDByWindowId: ownerPIDByWindowId,
            identityDependencyPIDsByWindowId: inputs.identityDependencyPIDsByWindowId
        )
        return resolution
    }

    static func includeFullRescanTargetWindows(
        _ results: [FullRescanAppEnumerationResult],
        in resolution: inout FullRescanTargetResolution,
        preservingPIDsByWindowId: [Int: pid_t],
        ownerPIDByWindowId: [Int: pid_t],
        identityDependencyPIDsByWindowId: [Int: Set<pid_t>]
    ) {
        for result in results where resolution.targetPIDs.contains(result.pid) {
            for window in result.windows {
                let windowId = window.axRef.windowId
                resolution.relevantWindowIds.insert(windowId)
                resolution.targetPIDsByWindowId[windowId, default: []].insert(result.pid)
            }
        }
        includeFullRescanObservedDependencies(results, in: &resolution)
        includeFullRescanKnownDependencies(
            in: &resolution,
            preservingPIDsByWindowId: preservingPIDsByWindowId,
            ownerPIDByWindowId: ownerPIDByWindowId,
            identityDependencyPIDsByWindowId: identityDependencyPIDsByWindowId
        )
    }

    static func includeFullRescanDependencyWindows(
        _ results: [FullRescanAppEnumerationResult],
        in resolution: inout FullRescanTargetResolution,
        preservingPIDsByWindowId: [Int: pid_t],
        ownerPIDByWindowId: [Int: pid_t],
        identityDependencyPIDsByWindowId: [Int: Set<pid_t>]
    ) {
        includeFullRescanObservedDependencies(results, in: &resolution)
        includeFullRescanKnownDependencies(
            in: &resolution,
            preservingPIDsByWindowId: preservingPIDsByWindowId,
            ownerPIDByWindowId: ownerPIDByWindowId,
            identityDependencyPIDsByWindowId: identityDependencyPIDsByWindowId
        )
    }

    private static func includeFullRescanObservedDependencies(
        _ results: [FullRescanAppEnumerationResult],
        in resolution: inout FullRescanTargetResolution
    ) {
        for result in results {
            for window in result.windows {
                let windowId = window.axRef.windowId
                guard resolution.relevantWindowIds.contains(windowId),
                      let targetPIDs = resolution.targetPIDsByWindowId[windowId],
                      let axPid = window.axPid
                else {
                    continue
                }
                let dependentTargetPIDs = targetPIDs.subtracting([axPid])
                guard !dependentTargetPIDs.isEmpty else { continue }
                resolution.dependencyPIDs.insert(axPid)
                resolution.targetPIDsByDependencyPID[axPid, default: []]
                    .formUnion(dependentTargetPIDs)
            }
        }
    }

    private static func includeFullRescanKnownDependencies(
        in resolution: inout FullRescanTargetResolution,
        preservingPIDsByWindowId: [Int: pid_t],
        ownerPIDByWindowId: [Int: pid_t],
        identityDependencyPIDsByWindowId: [Int: Set<pid_t>]
    ) {
        for windowId in resolution.relevantWindowIds {
            guard let targetPIDs = resolution.targetPIDsByWindowId[windowId] else { continue }
            var relatedPIDs = identityDependencyPIDsByWindowId[windowId] ?? []
            if let preservedPID = preservingPIDsByWindowId[windowId] {
                relatedPIDs.insert(preservedPID)
            }
            if let ownerPID = ownerPIDByWindowId[windowId] {
                relatedPIDs.insert(ownerPID)
            }
            for pid in relatedPIDs {
                let dependentTargetPIDs = targetPIDs.subtracting([pid])
                guard !dependentTargetPIDs.isEmpty else { continue }
                resolution.dependencyPIDs.insert(pid)
                resolution.targetPIDsByDependencyPID[pid, default: []]
                    .formUnion(dependentTargetPIDs)
            }
        }
    }

    static func authoritativeFullRescanTargetPIDs(
        targetPIDs: Set<pid_t>,
        successfullyEnumeratedPIDs: Set<pid_t>,
        failedPIDs: Set<pid_t>,
        dependencyPIDs: Set<pid_t>,
        targetPIDsByDependencyPID: [pid_t: Set<pid_t>]
    ) -> Set<pid_t> {
        var authoritative = targetPIDs
            .intersection(successfullyEnumeratedPIDs)
            .subtracting(failedPIDs)
        for failedDependencyPID in dependencyPIDs.intersection(failedPIDs) {
            authoritative.subtract(targetPIDsByDependencyPID[failedDependencyPID] ?? [])
        }
        return authoritative
    }
}
