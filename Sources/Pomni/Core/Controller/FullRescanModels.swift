// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct FullRescanEvaluatedWindow {
    let candidate: FullRescanWindowCandidate
    let identity: FullRescanCandidateIdentity
    let decision: FullRescanWindowDecision
}

struct FullRescanAdmissionAssignment {
    let workspaceId: WorkspaceDescriptor.ID
    let ruleEffects: ManagedWindowRuleEffects
    let admissionHints: ManagedWindowAdmissionHints
}

struct FullRescanAdmission {
    let assignment: FullRescanAdmissionAssignment
    let refreshedEntry: WindowState?
    let admittedMode: TrackedWindowMode
    let managedReplacementMetadata: ManagedReplacementMetadata
    var initialPlacement: InitialWindowPlacement?
    var resolvedMonitorId: Monitor.ID?
}

struct FullRescanLayoutRequest {
    let removalPayloads: [LayoutRefreshController.WindowRemovalPayload]
    let relayoutWorkspaceIds: Set<WorkspaceDescriptor.ID>?
    let postLayoutActions: [RefreshPostLayoutAction]
    let postLayoutActionWorkspacesCurrentAtMutation: [Set<WorkspaceDescriptor.ID>]
}

struct FullRescanMutationContext {
    let controller: WMController
    let enumerationSnapshot: AXManager.FullRescanEnumerationSnapshot
    let scope: RescanScope
    let focusedWorkspaceId: WorkspaceDescriptor.ID?
    let screenFrames: [CGRect]
}

struct FullRescanProgress {
    var affectedWorkspaceIds: Set<WorkspaceDescriptor.ID>
    var observedTopLevelInventoryTokens: Set<WindowToken> = []
    var seenKeys: Set<WindowToken> = []
    var decisionBasedRemovals: [WindowToken] = []
}

struct FullRescanRetirementContext {
    let shouldPreserveMissingWindows: Bool
    let nativeFullscreenRetirementKeys: Set<WindowToken>
    let permitsMissingRetirement: Bool
}

@MainActor
struct FullRescanStartState {
    let seq: UInt64
    let hadNativeFullscreenLifecycleContext: Bool
    let entries: [WindowState]
    let preservingPIDsByWindowId: [Int: pid_t]

    init(controller: WMController) {
        seq = controller.workspaceManager.worldSeq
        hadNativeFullscreenLifecycleContext = controller.workspaceManager.hasNativeFullscreenLifecycleContext
        entries = controller.workspaceManager.allEntries()
        preservingPIDsByWindowId = Dictionary(uniqueKeysWithValues: entries.map { ($0.windowId, $0.pid) })
    }
}

struct FullRescanCandidateIdentity {
    let token: WindowToken
    let existingEntry: WindowState?
    let bundleId: String?

    var isTracked: Bool {
        existingEntry?.token != nil
    }
}

struct FullRescanWindowDecision {
    let appFullscreen: Bool
    let evaluation: WMController.WindowDecisionEvaluation
    let deferredTrackedEntry: WindowState?
    let createPlacementContext: WindowCreatePlacementContext?
    let placementOrigin: WorkspacePlacementOrigin
    let shouldPreservePreFullscreenState: Bool
    let effectiveTrackedMode: TrackedWindowMode?
}
