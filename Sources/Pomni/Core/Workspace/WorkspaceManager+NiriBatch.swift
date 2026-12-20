// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

extension WorkspaceManager {
    func commitNiriBatch(_ plan: NiriBatchPlan) -> Bool {
        guard worldSeq == plan.seq, let engine = niriEngine, !engine.isMutationSanctioned else { return false }
        guard !plan.edits.isEmpty else { return true }
        let before = plan.viewports.map { recordedViewportStates[$0.workspaceId] }
        commitWorldEvent(
            .userCommand(workspaceId: nil, label: "niri_batch", source: .command),
            monitors: monitors,
            preMutate: { applyNiriBatch(plan) },
            resolvePlan: { plan, _, _ in plan }
        )
        for (patch, previous) in zip(plan.viewports, before) {
            animationDriver.reconcileViewportCommit(
                workspaceId: patch.workspaceId, previous: previous,
                next: niriViewportState(for: patch.workspaceId), transition: OffsetTransition()
            )
        }
        noteInvalidation(workspaceIds: plan.workspaceIds, domains: [.workspace, .focus])
        schedulePersistedWindowRestoreCatalogSave()
        return true
    }
}
