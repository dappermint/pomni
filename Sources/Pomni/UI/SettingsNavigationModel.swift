// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Observation

struct SettingsRoute: Equatable, Hashable {
    var section: SettingsSection
    var tab: String?
    var anchor: String?
    var itemID: String?
}

@MainActor
@Observable
final class SettingsNavigationModel {
    private(set) var route = SettingsRoute(section: .general)
    private(set) var pendingRoute: SettingsRoute?
    private var pendingRuleDraft: AppRuleDraft?
    let ruleEditorState = AppRulesEditorState()
    @ObservationIgnored var leaveGuard: (@MainActor (SettingsRoute?) -> Bool)?
    @ObservationIgnored var closeWindow: (@MainActor () -> Void)?

    var section: SettingsSection {
        get { route.section }
        set { request(SettingsRoute(section: newValue)) }
    }

    func request(_ destination: SettingsRoute) {
        guard route != destination else {
            return
        }
        if route.section == .appRules, ruleEditorState.isDirty {
            pendingRoute = destination
        } else if destination.section == route.section || leaveGuard?(destination) != true {
            route = destination
        }
    }

    func proceed(to destination: SettingsRoute?) {
        guard let destination else { return closeWindow?() ?? () }
        route = destination
        if destination.section == .appRules, let pendingRuleDraft {
            ruleEditorState.requestedDraft = pendingRuleDraft
            self.pendingRuleDraft = nil
        }
    }

    func finishPendingNavigation() {
        guard let pendingRoute else { return }
        ruleEditorState.edit = nil
        route = pendingRoute
        if let pendingRuleDraft {
            ruleEditorState.requestedDraft = pendingRuleDraft
        }
        pendingRuleDraft = nil
        self.pendingRoute = nil
    }

    func reflect(_ destination: SettingsRoute) {
        route = destination
    }

    func cancelNavigation() {
        pendingRoute = nil
        pendingRuleDraft = nil
    }

    func selectTab(_ tab: String) {
        request(SettingsRoute(section: route.section, tab: tab))
    }

    func presentRuleDraft(_ draft: AppRuleDraft) {
        let destination = SettingsRoute(section: .appRules)
        if ruleEditorState.isDirty {
            pendingRoute = destination
            pendingRuleDraft = draft
        } else {
            request(destination)
            if route == destination { ruleEditorState.requestedDraft = draft }
            else { pendingRuleDraft = draft }
        }
    }
}
