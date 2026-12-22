// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation
import PomniAutomation
import PomniIPC

@MainActor
final class WorkspaceCatalog {
    private var workspacesById: [WorkspaceDescriptor.ID: WorkspaceDescriptor] = [:]
    private var workspaceIdByName: [String: WorkspaceDescriptor.ID] = [:]
    private var cachedSortedWorkspaces: [WorkspaceDescriptor]?

    var count: Int {
        workspacesById.count
    }

    var descriptors: [WorkspaceDescriptor.ID: WorkspaceDescriptor] {
        workspacesById
    }

    func contains(_ id: WorkspaceDescriptor.ID) -> Bool {
        workspacesById.index(forKey: id) != nil
    }

    func descriptor(for id: WorkspaceDescriptor.ID) -> WorkspaceDescriptor? {
        workspacesById[id]
    }

    func name(for id: WorkspaceDescriptor.ID) -> String? {
        guard var descriptor = workspacesById[id] else { return nil }
        var name = ""
        swap(&name, &descriptor.name)
        return name
    }

    @inline(__always)
    func withPlacementName(
        _ id: WorkspaceDescriptor.ID?, bundleId: borrowing String?,
        _ match: (borrowing String?, borrowing String?) -> Int?
    ) -> Int? {
        guard let id else { return match(nil, bundleId) }
        return Self.withPlacementName(id, bundleId: bundleId, in: &workspacesById, match)
    }

    @inline(__always)
    private static func withPlacementName(
        _ id: WorkspaceDescriptor.ID, bundleId: borrowing String?,
        in workspaces: inout [WorkspaceDescriptor.ID: WorkspaceDescriptor],
        _ match: (borrowing String?, borrowing String?) -> Int?
    ) -> Int? {
        guard let index = workspaces.index(forKey: id) else { return match(nil, bundleId) }
        return matchStoredName(&workspaces.values[index].name, bundleId: bundleId, match)
    }

    @inline(__always)
    private static func matchStoredName(
        _ name: inout String, bundleId: borrowing String?, _ match: (borrowing String?, borrowing String?) -> Int?
    ) -> Int? {
        match(name, bundleId)
    }

    func workspaceId(named name: String) -> WorkspaceDescriptor.ID? {
        workspaceIdByName[name]
    }

    func sortedWorkspaces() -> [WorkspaceDescriptor] {
        if let cachedSortedWorkspaces { return cachedSortedWorkspaces }
        let sorted = workspacesById.values.sorted { WorkspaceIDPolicy.sortsBefore($0.name, $1.name) }
        cachedSortedWorkspaces = sorted
        return sorted
    }

    func invalidateSortedWorkspaces() {
        cachedSortedWorkspaces = nil
    }

    func storeDescriptor(_ workspace: WorkspaceDescriptor) {
        workspacesById[workspace.id] = workspace
    }

    func storeRelocatedWorkspace(_ workspace: WorkspaceDescriptor) {
        storeDescriptor(workspace)
        invalidateSortedWorkspaces()
    }

    func updateWorkspace(
        _ workspaceId: WorkspaceDescriptor.ID,
        update: (inout WorkspaceDescriptor) -> Void
    ) -> (previous: WorkspaceDescriptor, current: WorkspaceDescriptor)? {
        guard var workspace = workspacesById[workspaceId] else { return nil }
        let previous = workspace
        let oldName = workspace.name
        update(&workspace)
        workspacesById[workspaceId] = workspace
        if workspace.name != oldName {
            workspaceIdByName.removeValue(forKey: oldName)
            workspaceIdByName[workspace.name] = workspaceId
            cachedSortedWorkspaces = nil
        }
        return (previous, workspace)
    }

    func insertWorkspace(_ workspace: WorkspaceDescriptor) {
        workspacesById[workspace.id] = workspace
        workspaceIdByName[workspace.name] = workspace.id
        cachedSortedWorkspaces = nil
    }

    func removeDescriptors(_ ids: [WorkspaceDescriptor.ID]) {
        for id in ids { workspacesById.removeValue(forKey: id) }
    }

    func finishRemovingDescriptors(_ ids: Set<WorkspaceDescriptor.ID>) {
        cachedSortedWorkspaces = nil
        workspaceIdByName = workspaceIdByName.filter { !ids.contains($0.value) }
    }
}

@MainActor
enum WorkspaceEntryOrdering {
    static func orderedEntries(
        _ entries: consuming [WindowState],
        topology: LayoutTopology
    ) -> [WindowState] {
        guard topology.hasColumns, !entries.isEmpty else { return entries }
        var order = orderedIndices(entries.indices, in: entries, topology: topology)
        for start in order.indices where order[start] != start {
            var current = start
            while order[current] != start {
                let source = order[current]
                order[current] = current
                entries.swapAt(current, source)
                current = source
            }
            order[current] = current
        }
        return entries
    }

    static func orderedIndices(
        _ indices: some Collection<Int>,
        in entries: [WindowState],
        topology: LayoutTopology,
        visitsGroups: Bool = false,
        visitGroup: (Int, ArraySlice<Int>) -> Void = { _, _ in }
    ) -> [Int] {
        guard topology.hasColumns, !indices.isEmpty else { return Array(indices) }

        var indexByToken: [WindowToken: Int] = [:]
        indexByToken.reserveCapacity(indices.count)
        for index in indices {
            indexByToken[entries[index].token] = index
        }

        var ordered: [Int] = []
        ordered.reserveCapacity(indices.count)
        for (offset, column) in topology.columns.enumerated() {
            let start = ordered.count
            for tile in NiriMemberOrder.screenOrder(column) {
                if let index = indexByToken.removeValue(forKey: tile.token) {
                    ordered.append(index)
                }
            }
            if visitsGroups, ordered.count - start > 1 {
                visitGroup(offset, ordered[start...])
            }
        }
        guard !indexByToken.isEmpty else { return ordered }
        for index in indices where indexByToken[entries[index].token] != nil {
            ordered.append(index)
        }
        return ordered
    }
}

enum WorkspacePlacementRung: String, Sendable {
    case existingEntry = "existing_entry"
    case structuralReplacement = "structural_replacement"
    case trackedParent = "tracked_parent"
    case workspaceRule = "workspace_rule"
    case pendingFocusContext = "pending_focus_context"
    case interactionWorkspace = "interaction_workspace"
    case focusedContext = "focused_context"
    case nativeSpace = "native_space"
    case floatingSpawn = "floating_spawn"
    case liveManagedFocus = "live_managed_focus"
    case frame = "frame"
    case axFrame = "ax_frame"
    case interactionMonitor = "interaction_monitor"
    case fallbackWorkspace = "fallback_workspace"
    case defaultWorkspace = "default_workspace"
}

enum WorkspacePlacementOrigin: Equatable, Sendable {
    case liveCreate
    case discovery
}

enum WorkspaceRuleSkipReason: String, Sendable {
    case workspaceNotMaterialized = "workspace_not_materialized"
    case appAlreadyHasEntries = "app_already_has_entries"
}

struct WorkspacePlacementResolution: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let rung: WorkspacePlacementRung
    var ruleSkipReason: WorkspaceRuleSkipReason?
}

struct WorkspacePlacementWindow {
    let axRef: AXWindowRef?
    let pid: pid_t?
    let parentWindowId: UInt32?
    let placementMode: TrackedWindowMode
    let appKitFrame: CGRect?
    let existingEntry: WindowState?
}

struct WorkspacePlacementRules {
    let workspaceName: String?
    let assignToWorkspaceForAllWindows: Bool
    let inheritTrackedParentWorkspace: Bool
    let structuralReplacementWorkspaceId: WorkspaceDescriptor.ID?
    let allowsFloatingSpawnPlacement: Bool
}

struct WorkspacePlacementContext {
    let origin: WorkspacePlacementOrigin
    let createPlacementContext: WindowCreatePlacementContext?
    let fallbackWorkspaceId: WorkspaceDescriptor.ID?
    let reevaluation: WindowRuleReevaluationContext
}

@MainActor
final class PlacementResolver {
    private struct WorkspacePlacementTarget {
        let workspaceId: WorkspaceDescriptor.ID?
        let rung: WorkspacePlacementRung
    }

    private let workspaceManager: WorkspaceManager

    init(workspaceManager: WorkspaceManager) {
        self.workspaceManager = workspaceManager
    }

    func monitorForInteraction() -> Monitor? {
        if let id = workspaceManager.interactionMonitorId, let monitor = workspaceManager.monitor(byId: id) {
            return monitor
        }
        return workspaceManager.fallbackInteractionMonitor()
    }

    func resolveWorkspacePlacement(
        window: WorkspacePlacementWindow,
        rules: WorkspacePlacementRules,
        context: WorkspacePlacementContext
    ) -> WorkspacePlacementResolution {
        let existingEntry = window.existingEntry

        if context.reevaluation == .automatic, let existingEntry {
            return WorkspacePlacementResolution(workspaceId: existingEntry.workspaceId, rung: .existingEntry)
        }

        if existingEntry == nil,
           let structuralReplacementWorkspaceId = rules.structuralReplacementWorkspaceId,
           workspaceManager.descriptor(for: structuralReplacementWorkspaceId) != nil
        {
            return WorkspacePlacementResolution(
                workspaceId: structuralReplacementWorkspaceId,
                rung: .structuralReplacement
            )
        }

        if existingEntry == nil,
           rules.inheritTrackedParentWorkspace,
           let parentWorkspaceId = workspaceForTrackedParentWindow(
               parentWindowId: window.parentWindowId,
               pid: window.pid
           )
        {
            return WorkspacePlacementResolution(workspaceId: parentWorkspaceId, rung: .trackedParent)
        }

        var ruleSkipReason: WorkspaceRuleSkipReason?
        if let workspaceName = rules.workspaceName {
            if !shouldApplyWorkspaceRule(pid: window.pid, rules: rules, context: context.reevaluation) {
                ruleSkipReason = .appAlreadyHasEntries
            } else if let workspaceId = workspaceManager.workspaceId(for: workspaceName, createIfMissing: false) {
                return WorkspacePlacementResolution(workspaceId: workspaceId, rung: .workspaceRule)
            } else {
                ruleSkipReason = .workspaceNotMaterialized
            }
        }

        if let existingEntry {
            return WorkspacePlacementResolution(
                workspaceId: existingEntry.workspaceId,
                rung: .existingEntry,
                ruleSkipReason: ruleSkipReason
            )
        }

        let placementTarget = createPlacementTarget(window: window, rules: rules, context: context)

        var resolution = defaultWorkspacePlacement(placementTarget: placementTarget)
        resolution.ruleSkipReason = ruleSkipReason
        return resolution
    }

    private func workspaceForTrackedParentWindow(
        parentWindowId: UInt32?,
        pid _: pid_t?
    ) -> WorkspaceDescriptor.ID? {
        guard let parentWindowId, parentWindowId != 0 else { return nil }
        return workspaceManager.entry(forWindowId: Int(parentWindowId))?.workspaceId
    }

    private func shouldApplyWorkspaceRule(
        pid: pid_t?,
        rules: WorkspacePlacementRules,
        context: WindowRuleReevaluationContext
    ) -> Bool {
        if rules.assignToWorkspaceForAllWindows || context == .explicitRuleApply {
            return true
        }
        guard let pid else { return true }
        return !workspaceManager.hasEntries(forPid: pid)
    }

    func floatingSpawnMonitorId(pid: pid_t) -> Monitor.ID? {
        let tiled = workspaceManager.entries(forPid: pid).filter { $0.mode == .tiling }
        guard !tiled.isEmpty else { return nil }

        if let focused = workspaceManager.selectedManagedToken,
           let entry = tiled.first(where: { $0.token == focused }),
           let monitorId = workspaceManager.monitorId(for: entry.workspaceId)
        {
            return monitorId
        }

        if let recent = workspaceManager.lastTiledFocusedToken,
           let entry = tiled.first(where: { $0.token == recent }),
           let monitorId = workspaceManager.monitorId(for: entry.workspaceId)
        {
            return monitorId
        }

        let monitors = Set(tiled.compactMap { workspaceManager.monitorId(for: $0.workspaceId) })
        return monitors.count == 1 ? monitors.first : nil
    }

    private func defaultWorkspacePlacement(
        placementTarget: WorkspacePlacementTarget
    ) -> WorkspacePlacementResolution {
        if let workspaceId = placementTarget.workspaceId {
            return WorkspacePlacementResolution(workspaceId: workspaceId, rung: placementTarget.rung)
        }

        if let monitor = monitorForInteraction(),
           let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        {
            return WorkspacePlacementResolution(workspaceId: workspace.id, rung: .defaultWorkspace)
        }
        if let workspaceId = workspaceManager.primaryWorkspace()?.id ?? workspaceManager.workspaces.first?.id {
            return WorkspacePlacementResolution(workspaceId: workspaceId, rung: .defaultWorkspace)
        }
        if let createdWorkspaceId = workspaceManager.workspaceId(for: "1", createIfMissing: false) {
            return WorkspacePlacementResolution(workspaceId: createdWorkspaceId, rung: .defaultWorkspace)
        }
        fatal("resolveWorkspaceForNewWindow: no workspaces exist")
    }
}

extension PlacementResolver {
    private func createPlacementTarget(
        window: WorkspacePlacementWindow,
        rules: WorkspacePlacementRules,
        context: WorkspacePlacementContext
    ) -> WorkspacePlacementTarget {
        let axRef = window.axRef
        let placementMode = window.placementMode
        let createPlacementContext = context.createPlacementContext

        let preferManagedFocusPlacement = placementMode == .tiling
        let nativeSpaceTarget = nativeSpacePlacement(context.createPlacementContext)
        let floatingSpawnTarget = floatingSpawnPlacement(window: window, rules: rules)

        if let target = initialCreatePlacement(
            context: context, preferManagedFocusPlacement: preferManagedFocusPlacement,
            nativeSpaceTarget: nativeSpaceTarget, floatingSpawnTarget: floatingSpawnTarget
        ) { return target }

        if preferManagedFocusPlacement {
            if let target = managedFocusPlacementTarget(
                createPlacementContext?.focusedWorkspaceId,
                createPlacementContext?.focusedMonitorId,
                rung: .focusedContext
            ) {
                return target
            }
        }

        if let nativeSpaceTarget {
            return nativeSpaceTarget
        }

        if let floatingSpawnTarget {
            return floatingSpawnTarget
        }

        if preferManagedFocusPlacement,
           let target = liveManagedFocusPlacementTarget()
        {
            return target
        }

        if let monitor = monitorForAppKitFrame(window.appKitFrame),
           let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        {
            return WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: .frame
            )
        }

        if workspaceManager.monitors.count > 1,
           let axRef,
           let monitor = monitorForAppKitFrame(AXWindowService.framePreferFast(axRef)),
           let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitor.id)
        {
            return WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: .axFrame
            )
        }

        return fallbackCreatePlacement(context: context, preferManagedFocusPlacement: preferManagedFocusPlacement)
    }

    private func nativeSpacePlacement(_ createPlacementContext: WindowCreatePlacementContext?)
        -> WorkspacePlacementTarget?
    {
        return if let monitorId = createPlacementContext?
            .nativeSpaceMonitorId,
            let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        {
            WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: .nativeSpace
            )
        } else {
            nil
        }
    }

    private func floatingSpawnPlacement(
        window: WorkspacePlacementWindow,
        rules: WorkspacePlacementRules
    ) -> WorkspacePlacementTarget? {
        let allowsFloatingSpawnPlacement = rules.allowsFloatingSpawnPlacement
        let preferManagedFocusPlacement = window.placementMode == .tiling
        let pid = window.pid
        return if allowsFloatingSpawnPlacement,
                  !preferManagedFocusPlacement,
                  let pid,
                  let monitorId = floatingSpawnMonitorId(pid: pid),
                  let workspace = workspaceManager.activeWorkspaceOrFirst(
                      on: monitorId
                  )
        {
            WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: .floatingSpawn
            )
        } else {
            nil
        }
    }

    private func initialCreatePlacement(
        context: WorkspacePlacementContext, preferManagedFocusPlacement: Bool,
        nativeSpaceTarget: WorkspacePlacementTarget?, floatingSpawnTarget: WorkspacePlacementTarget?
    ) -> WorkspacePlacementTarget? {
        let origin = context.origin
        let createPlacementContext = context.createPlacementContext
        if origin == .liveCreate {
            if let target = managedFocusPlacementTarget(
                createPlacementContext?.pendingFocusedWorkspaceId,
                createPlacementContext?.pendingFocusedMonitorId,
                rung: .pendingFocusContext
            ) {
                return target
            }

            if let floatingSpawnTarget {
                if let nativeSpaceTarget {
                    return nativeSpaceTarget
                }
                return floatingSpawnTarget
            }

            if let target = capturedInteractionPlacementTarget(createPlacementContext) {
                return target
            }

            if let target = liveInteractionPlacementTarget() {
                return target
            }
        } else if preferManagedFocusPlacement,
                  let target = managedFocusPlacementTarget(
                      createPlacementContext?.pendingFocusedWorkspaceId,
                      createPlacementContext?.pendingFocusedMonitorId,
                      rung: .pendingFocusContext
                  )
        {
            return target
        }

        return nil
    }

    private func fallbackCreatePlacement(
        context: WorkspacePlacementContext, preferManagedFocusPlacement: Bool
    ) -> WorkspacePlacementTarget {
        let origin = context.origin
        let createPlacementContext = context.createPlacementContext
        let fallbackWorkspaceId = context.fallbackWorkspaceId
        if !preferManagedFocusPlacement {
            if origin == .discovery,
               let target = managedFocusPlacementTarget(
                   createPlacementContext?.pendingFocusedWorkspaceId,
                   createPlacementContext?.pendingFocusedMonitorId,
                   rung: .pendingFocusContext
               )
            {
                return target
            }

            if let target = managedFocusPlacementTarget(
                createPlacementContext?.focusedWorkspaceId,
                createPlacementContext?.focusedMonitorId,
                rung: .focusedContext
            ) {
                return target
            }
        }

        if origin == .discovery,
           let target = capturedInteractionPlacementTarget(createPlacementContext)
        {
            return target
        }

        if let fallbackWorkspaceId,
           workspaceManager.descriptor(for: fallbackWorkspaceId) != nil
        {
            return WorkspacePlacementTarget(
                workspaceId: fallbackWorkspaceId,
                rung: .fallbackWorkspace
            )
        }

        return WorkspacePlacementTarget(
            workspaceId: nil,
            rung: .defaultWorkspace
        )
    }

    private func capturedInteractionPlacementTarget(
        _ context: WindowCreatePlacementContext?
    ) -> WorkspacePlacementTarget? {
        if let workspaceId = context?.interactionWorkspaceId,
           workspaceManager.descriptor(for: workspaceId) != nil
        {
            return WorkspacePlacementTarget(
                workspaceId: workspaceId,
                rung: .interactionWorkspace
            )
        }

        if let monitorId = context?.interactionMonitorId,
           let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        {
            return WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: .interactionMonitor
            )
        }

        return nil
    }

    private func liveInteractionPlacementTarget() -> WorkspacePlacementTarget? {
        guard let monitorId = workspaceManager.interactionMonitorId,
              let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        else {
            return nil
        }
        return WorkspacePlacementTarget(
            workspaceId: workspace.id,
            rung: .interactionMonitor
        )
    }

    private func liveManagedFocusPlacementTarget() -> WorkspacePlacementTarget? {
        let candidates: [WindowToken?]
        switch workspaceManager.nativeFocusOwner {
        case let .managed(token):
            candidates = [token, workspaceManager.lastTiledFocusedToken]
        case .external,
             .ownedSurface:
            return nil
        case .none:
            candidates = [workspaceManager.lastTiledFocusedToken]
        }
        for token in candidates {
            guard let token,
                  let entry = workspaceManager.entry(for: token),
                  let target = managedFocusPlacementTarget(entry.workspaceId, nil, rung: .liveManagedFocus)
            else {
                continue
            }
            return target
        }
        return nil
    }

    private func managedFocusPlacementTarget(
        _ workspaceId: WorkspaceDescriptor.ID?,
        _ monitorId: Monitor.ID?,
        rung: WorkspacePlacementRung
    ) -> WorkspacePlacementTarget? {
        if let workspaceId,
           workspaceManager.descriptor(for: workspaceId) != nil
        {
            return WorkspacePlacementTarget(
                workspaceId: workspaceId,
                rung: rung
            )
        }

        if let monitorId,
           let workspace = workspaceManager.activeWorkspaceOrFirst(on: monitorId)
        {
            return WorkspacePlacementTarget(
                workspaceId: workspace.id,
                rung: rung
            )
        }

        return nil
    }

    func monitorForAppKitFrame(_ frame: CGRect?) -> Monitor? {
        guard let frame, !frame.isNull, !frame.isEmpty else { return nil }
        return frame.center.monitorApproximation(in: workspaceManager.monitors)
    }
}

extension WorkspaceManager {
    func interactionMonitorID() -> Monitor.ID? {
        if let interactionMonitorId, hasMonitor(interactionMonitorId) {
            return interactionMonitorId
        }
        return fallbackInteractionMonitor()?.id
    }

    func fallbackInteractionMonitor() -> Monitor? {
        if let token = nativeManagedFocusToken, let workspace = workspace(for: token),
           let monitor = monitor(for: workspace)
        {
            return monitor
        }
        return monitors.first
    }
}

enum WorkspaceTargetResolutionError: Equatable, Error {
    case invalidTarget
    case ambiguousDisplayName
    case notFound
}

@MainActor
struct WorkspaceTargetResolver {
    let settings: SettingsStore
    let workspaceManager: WorkspaceManager

    func resolve(_ target: WorkspaceTarget) -> Result<String, WorkspaceTargetResolutionError> {
        switch target {
        case let .rawID(rawID):
            guard WorkspaceIDPolicy.normalizeRawID(rawID) != nil else {
                return .failure(.invalidTarget)
            }
            guard workspaceManager.workspaceId(for: rawID, createIfMissing: false) != nil else {
                return .failure(.notFound)
            }
            return .success(rawID)
        case let .displayName(displayName):
            guard !displayName.isEmpty else {
                return .failure(.invalidTarget)
            }

            let matches = settings.workspaces.configurations.filter {
                $0.effectiveDisplayName.caseInsensitiveCompare(displayName) == .orderedSame
            }

            guard !matches.isEmpty else {
                return .failure(.notFound)
            }
            guard matches.count == 1, let match = matches.first else {
                return .failure(.ambiguousDisplayName)
            }
            guard workspaceManager.workspaceId(for: match.name, createIfMissing: false) != nil else {
                return .failure(.notFound)
            }
            return .success(match.name)
        }
    }
}

enum WorkspaceBarAppKey: Equatable {
    case hosted(UInt64)
    case bundle(UInt64)
    case process(pid_t)

    static func hosted(appId: borrowing String) -> Self {
        .hosted(hash(appId.utf8, folding: false))
    }

    static func bundle(_ bundleId: borrowing String) -> Self? {
        let bytes = trimmed(bundleId.utf8)
        return bytes.isEmpty ? nil : .bundle(hash(bytes, folding: true))
    }

    static func sameBundle(_ first: borrowing String, _ second: borrowing String) -> Bool {
        trimmed(first.utf8).elementsEqual(trimmed(second.utf8)) { folded($0) == folded($1) }
    }

    private static func trimmed(_ bytes: String.UTF8View) -> Substring.UTF8View {
        guard let start = bytes.firstIndex(where: { !isSpace($0) }),
              let end = bytes.lastIndex(where: { !isSpace($0) })
        else { return bytes[bytes.endIndex...] }
        return bytes[start ... end]
    }

    private static func hash(_ bytes: some Sequence<UInt8>, folding: Bool) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes {
            hash = (hash ^ UInt64(folding ? folded(byte) : byte)) &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    private static func folded(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || (byte >= 0x09 && byte <= 0x0D)
    }
}

@MainActor
protocol WorkspaceBarPillSource {
    func key(of member: Int) -> WorkspaceBarAppKey
    func isSameApp(_ member: Int, as first: Int) -> Bool
    func isHidden(_ member: Int) -> Bool
    func isFocused(_ member: Int) -> Bool
}

struct WorkspaceBarPill {
    let position: Int
    let first: Int
    let key: WorkspaceBarAppKey?
    var start = 0
    var count = 0
    var hiddenCount = 0
    var isFocused = false

    var isAppHidden: Bool {
        hiddenCount == count
    }

    struct Rank {
        let hidden: Bool
        let position: Int
    }

    static func sortsBefore(
        _ rank: Rank, named name: borrowing String, _ other: Rank, named otherName: borrowing String
    ) -> Bool {
        if rank.hidden != other.hidden { return !rank.hidden }
        if name != otherName { return name < otherName }
        return rank.position < other.position
    }
}

struct WorkspaceBarPillGrouping {
    private(set) var pills: [WorkspaceBarPill] = []
    private(set) var members: [Int] = []
    private var pillOfMember: [Int] = []
    private var nextSlot: [Int] = []

    @MainActor
    mutating func group(count: Int, deduplicating: Bool, source: some WorkspaceBarPillSource) {
        pills.removeAll(keepingCapacity: true)
        pillOfMember.removeAll(keepingCapacity: true)
        for member in 0 ..< count {
            let key = deduplicating ? source.key(of: member) : nil
            var pill = pills.endIndex
            if let key {
                for candidate in pills.indices
                    where pills[candidate].key == key && source.isSameApp(member, as: pills[candidate].first)
                {
                    pill = candidate
                    break
                }
            }
            if pill == pills.endIndex {
                pills.append(WorkspaceBarPill(position: pill, first: member, key: key))
            }
            pills[pill].count += 1
            if source.isHidden(member) { pills[pill].hiddenCount += 1 }
            if source.isFocused(member) { pills[pill].isFocused = true }
            pillOfMember.append(pill)
        }
        layOutMembers(count: count)
    }

    func members(of pill: borrowing WorkspaceBarPill) -> ArraySlice<Int> {
        members[pill.start ..< pill.start + pill.count]
    }

    private mutating func layOutMembers(count: Int) {
        nextSlot.removeAll(keepingCapacity: true)
        var start = 0
        for index in pills.indices {
            pills[index].start = start
            nextSlot.append(start)
            start += pills[index].count
        }
        members.removeAll(keepingCapacity: true)
        members.append(contentsOf: repeatElement(0, count: count))
        for member in 0 ..< count {
            let pill = pillOfMember[member]
            members[nextSlot[pill]] = member
            nextSlot[pill] += 1
        }
    }
}

@MainActor
final class WorkspaceProjectionCache {
    private unowned let manager: WorkspaceManager
    private var _cachedSortedMonitors: [Monitor]?
    private var _cachedTopologyProfile: TopologyProfile?
    private var _cachedConfiguredWorkspaceNames: [String]?
    private var _cachedConfiguredWorkspaceNameSet: Set<String>?
    private var _cachedMonitorDescriptionByWorkspaceName: [String: MonitorDescription]?
    private var _cachedWorkspaceIdsByMonitor: [Monitor.ID: [WorkspaceDescriptor.ID]]?
    private var _cachedVisibleWorkspaceIds: Set<WorkspaceDescriptor.ID>?
    private var _cachedVisibleWorkspaceMap: [Monitor.ID: WorkspaceDescriptor.ID]?
    private var _cachedMonitorIdByVisibleWorkspace: [WorkspaceDescriptor.ID: Monitor.ID]?

    init(manager: WorkspaceManager) {
        self.manager = manager
    }

    func invalidateMonitorProjections() {
        _cachedSortedMonitors = nil
        _cachedTopologyProfile = nil
    }

    func invalidateSettingsProjectionCaches() {
        _cachedConfiguredWorkspaceNames = nil
        _cachedConfiguredWorkspaceNameSet = nil
        _cachedMonitorDescriptionByWorkspaceName = nil
    }

    func invalidateWorkspaceProjectionCaches() {
        _cachedWorkspaceIdsByMonitor = nil
        _cachedVisibleWorkspaceIds = nil
        _cachedVisibleWorkspaceMap = nil
        _cachedMonitorIdByVisibleWorkspace = nil
    }

    func sortedMonitors() -> [Monitor] {
        if let cached = _cachedSortedMonitors {
            return cached
        }
        let sorted = Monitor.sortedByPosition(manager.monitors)
        _cachedSortedMonitors = sorted
        return sorted
    }

    func currentTopologyProfile() -> TopologyProfile {
        if let cached = _cachedTopologyProfile {
            return cached
        }
        let profile = TopologyProfile(sortedMonitors: sortedMonitors())
        _cachedTopologyProfile = profile
        return profile
    }

    func configuredWorkspaceNames() -> [String] {
        if let cached = _cachedConfiguredWorkspaceNames {
            return cached
        }
        let names = manager.settings.workspaces.configuredNames()
        _cachedConfiguredWorkspaceNames = names
        return names
    }

    func configuredWorkspaceNameSet() -> Set<String> {
        if let cached = _cachedConfiguredWorkspaceNameSet {
            return cached
        }
        let names = Set(configuredWorkspaceNames())
        _cachedConfiguredWorkspaceNameSet = names
        return names
    }

    func monitorDescriptionByWorkspaceName() -> [String: MonitorDescription] {
        if let cached = _cachedMonitorDescriptionByWorkspaceName {
            return cached
        }
        var descriptions: [String: MonitorDescription] = [:]
        for configuration in manager.settings.workspaces.configurations {
            descriptions[configuration.name] = configuration.monitorAssignment.toMonitorDescription()
        }
        _cachedMonitorDescriptionByWorkspaceName = descriptions
        return descriptions
    }

    func cachedAssignedMonitor(for workspace: WorkspaceDescriptor.ID) -> Monitor.ID? {
        _cachedWorkspaceIdsByMonitor?.first(where: { $0.value.contains(workspace) })?.key
    }

    func workspaceIdsByMonitor(
        context: @autoclosure () -> WorkspaceManager.MonitorResolutionContext? = nil
    ) -> [Monitor.ID: [WorkspaceDescriptor.ID]] {
        if let cached = _cachedWorkspaceIdsByMonitor {
            return cached
        }

        let context = context() ?? manager.monitorResolutionContext()
        var workspaceIdsByMonitor: [Monitor.ID: [WorkspaceDescriptor.ID]] = [:]
        for workspace in manager.sortedWorkspaces() {
            guard let monitorId = manager.effectiveMonitor(for: workspace.id, context: context)?.id else { continue }
            workspaceIdsByMonitor[monitorId, default: []].append(workspace.id)
        }

        _cachedWorkspaceIdsByMonitor = workspaceIdsByMonitor
        return workspaceIdsByMonitor
    }

    func visibleWorkspaceMap() -> [Monitor.ID: WorkspaceDescriptor.ID] {
        if let cached = _cachedVisibleWorkspaceMap {
            return cached
        }

        let visibleWorkspaceMap = manager.activeVisibleWorkspaceMap(from: manager.monitorSessionSnapshots)
        _cachedVisibleWorkspaceMap = visibleWorkspaceMap
        _cachedMonitorIdByVisibleWorkspace = Dictionary(
            uniqueKeysWithValues: visibleWorkspaceMap.map { ($0.value, $0.key) }
        )
        _cachedVisibleWorkspaceIds = Set(visibleWorkspaceMap.values)
        return visibleWorkspaceMap
    }

    func visibleWorkspaceIds() -> Set<WorkspaceDescriptor.ID> {
        if let cached = _cachedVisibleWorkspaceIds {
            return cached
        }
        return Set(visibleWorkspaceMap().values)
    }

    func monitorIdShowingWorkspace(_ workspaceId: WorkspaceDescriptor.ID) -> Monitor.ID? {
        if let cached = _cachedMonitorIdByVisibleWorkspace {
            return cached[workspaceId]
        }
        _ = visibleWorkspaceMap()
        return _cachedMonitorIdByVisibleWorkspace?[workspaceId]
    }
}

struct WorkspaceDescriptor: Identifiable, Hashable {
    typealias ID = UUID
    let id: ID
    var name: String
    var assignedMonitorPoint: CGPoint?
    var runtimeMonitorOverride: OutputId?

    init(name: String, assignedMonitorPoint: CGPoint? = nil) {
        id = UUID()
        self.name = name
        self.assignedMonitorPoint = assignedMonitorPoint
        runtimeMonitorOverride = nil
    }
}

struct WorkspaceFloatingRelocation: Equatable {
    let workspaceId: WorkspaceDescriptor.ID
    let token: WindowToken
    let frame: CGRect
}

struct WorkspaceMonitorRelocation {
    let workspaceId: WorkspaceDescriptor.ID
    let targetMonitor: Monitor
    let floatingStates: [WindowToken: FloatingState]
}

struct WorkspaceMonitorMoveVisibility {
    let sourceWasVisible: Bool
    let destinationWorkspaceId: WorkspaceDescriptor.ID?
    let sourceReplacementWorkspaceId: WorkspaceDescriptor.ID?
    let makesMovedWorkspaceVisible: Bool
    let transfersManagedFocus: Bool
}

struct WorkspaceMonitorMoveOutcome: Equatable {
    enum Status: Equatable {
        case executed
        case conflict
        case notFound
        case stateConflict
    }

    let status: Status
    let affectedWorkspaces: Set<WorkspaceDescriptor.ID>
    let floatingRelocations: [WorkspaceFloatingRelocation]
}

enum WorkspaceNativeFullscreenTransition: Equatable {
    case enterRequested
    case suspended
    case exitRequested
}

struct WorkspaceNativeFullscreenRecord: Equatable {
    let originalToken: WindowToken
    var currentToken: WindowToken
    var workspaceId: WorkspaceDescriptor.ID
    var transition: WorkspaceNativeFullscreenTransition
    var transitionGeneration: Int = 0
}

extension WorkspaceMonitorMoveOutcome {
    init(unchanged status: Status) {
        self.init(status: status, affectedWorkspaces: [], floatingRelocations: [])
    }
}

extension WorkspaceFloatingRelocation {
    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.token.pid != rhs.token.pid {
            return lhs.token.pid < rhs.token.pid
        }
        return lhs.token.windowId < rhs.token.windowId
    }
}

extension WorkspaceManager {
    struct MonitorResolutionContext {
        let monitors: [Monitor]
        let sortedMonitors: [Monitor]
        let topologyProfile: TopologyProfile
        let configuredWorkspaceNames: Set<String>
        let monitorDescriptionByWorkspaceName: [String: MonitorDescription]
        let monitorRanking: [OutputId]
    }
}
