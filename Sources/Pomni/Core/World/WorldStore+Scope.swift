// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

extension WorldStore {
    static var validatesScopesByDefault: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    var validatesEveryScope: Bool {
        validatesScopes || scopeValidationRequested
    }

    func invariantViolationCountsDump() -> String {
        guard !invariantViolationCounts.isEmpty else { return "clean" }
        return invariantViolationCounts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
    }

    func recordInvariantViolations(
        in snapshot: ReconcileSnapshot,
        after event: WMEvent,
        plan: inout ActionPlan
    ) -> [ReconcileInvariantViolation] {
        let violations = InvariantChecks.validate(snapshot: snapshot)
        guard !violations.isEmpty else { return violations }
        plan.notes.append(contentsOf: violations.map(\.traceNote))
        for violation in violations {
            invariantViolationCounts[violation.code, default: 0] += 1
        }
        assertionFailure(
            "Reconcile invariants violated after \(event.summary): "
                + violations.map(\.code).joined(separator: ",")
        )
        return violations
    }

    func isSeqCurrent(
        _ plannedSeq: UInt64,
        for workspaceId: WorkspaceDescriptor.ID,
        domains: InvalidationDomain
    ) -> Bool {
        invalidationMarks(for: workspaceId).isCurrent(plannedSeq, domains: domains)
    }

    func isSeqEpochCurrent(_ plannedSeq: UInt64, domains: InvalidationDomain) -> Bool {
        epochMarks.isCurrent(plannedSeq, domains: domains)
    }

    func pushEngineSanction() {
        let sanctioned = isEngineMutationSanctioned
        niriEngine?.isMutationSanctioned = sanctioned
    }

    var isEngineMutationSanctioned: Bool {
        commitDepth > 0
    }

    func assertInCommit(_ operation: StaticString) {
        assert(commitDepth > 0, "\(operation) must run inside WorldStore.commit")
    }

    func commitScope(
        in workspaceId: WorkspaceDescriptor.ID?,
        label: String,
        source: WMEventSource,
        snapshot: () -> ReconcileSnapshot,
        _ body: () -> Void
    ) {
        let event = WMEvent.userCommand(workspaceId: workspaceId, label: label, source: source)
        let transactionsAtEntry = transactionCount
        inCommitFrame(event) { isOutermost in
            body()
            if isOutermost && (validatesEveryScope || transactionCount != transactionsAtEntry) {
                var plan = ActionPlan()
                plan.notes = ActionPlan.userCommandNotes
                _ = recordInvariantViolations(in: snapshot(), after: event, plan: &plan)
            }
        }
    }
}
