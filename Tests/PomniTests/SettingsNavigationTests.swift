// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import Pomni
import XCTest

@MainActor
final class SettingsNavigationTests: XCTestCase {
    func testCancelingGuardedNavigationClearsLauncherDraft() {
        let navigation = SettingsNavigationModel()
        navigation.section = .bar
        navigation.leaveGuard = { _ in true }
        navigation.presentLauncherEntry(.init(entry: LauncherEntry()))
        XCTAssertEqual(navigation.section, .bar)
        navigation.cancelNavigation()
        XCTAssertNil(navigation.launcherEditorRequest)
        navigation.leaveGuard = nil
        navigation.section = .launcher
        XCTAssertNil(navigation.launcherEditorRequest)
    }

    func testEveryDestinationAppearsInExactlyOneSidebarGroup() {
        let destinations = SettingsSectionGroup.allCases.flatMap(\.sections)
        XCTAssertEqual(Set(destinations), Set(SettingsSection.allCases))
        XCTAssertEqual(destinations.count, Set(destinations).count)
        XCTAssertEqual(SettingsSectionGroup.desktop.sections, [.bar, .menuBar])
    }

    func testSearchFindsIndividualControls() throws {
        XCTAssertTrue(SettingsSearchIndex.results(for: "Bar Height").contains { $0.route.section == .bar })
        let border = try XCTUnwrap(
            SettingsSearchIndex.results(for: "Border Width")
                .first { $0.title == "Border Width" }
        )
        XCTAssertEqual(border.route, SettingsRoute(section: .appearance, tab: "borders", anchor: "Border Width"))
        let spacing = try XCTUnwrap(SettingsSearchIndex.results(for: "Inner Gaps").first { $0.route.tab == "spacing" })
        XCTAssertEqual(spacing.route.section, .layouts)
        XCTAssertEqual(spacing.route.anchor, "Inner Gaps")
        for title in ["Niri Edge Navigation", "Edge navigation interval"] {
            let route = SettingsRoute(section: .mouseTrackpad, tab: "mouse", anchor: title)
            XCTAssertTrue(SettingsSearchIndex.results(for: title).contains { $0.route == route })
        }
        XCTAssertTrue(
            SettingsSearchIndex.results(for: "Show Results on Open").contains { $0.route.section == .commandPalette }
        )
        for query in ["Delete Workspace", "Display Name", "Home Monitor", "Home Display"] {
            let result = try XCTUnwrap(SettingsSearchIndex.results(for: query).first, query)
            XCTAssertEqual(result.route, SettingsRoute(section: .workspaces, anchor: "Workspace Configurations"))
        }
        let destinations: [(String, SettingsSection, String)] = [
            ("Monitor Setup", .monitors, "Display Setup"),
            ("Request Permission", .hotkeys, "Input Monitoring"),
            ("Reset Hotkeys", .hotkeys, "Reset to Defaults"),
            ("Review Summary", .diagnostics, "Saved Diagnostics")
        ]
        for (query, section, anchor) in destinations {
            let route = SettingsRoute(section: section, anchor: anchor)
            XCTAssertTrue(SettingsSearchIndex.results(for: query).contains { $0.route == route }, query)
        }
        let transientTitles = ["Cancel", "OK", "Reset Hotkeys", "Request Permission", "Copy File", "Reveal"]
        XCTAssertFalse(SettingsSearchIndex.entries.contains { transientTitles.contains($0.title) })
        XCTAssertTrue(SettingsSearchIndex.results(for: "zqvnomatch").isEmpty)
        XCTAssertTrue(SettingsSearchIndex.results(for: "  ").isEmpty)
    }

    func testDirtyRuleBlocksNavigationAndCancelKeepsTheDraft() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        navigation.searchText = "widgets"
        let requested = SettingsRoute(section: .bar, itemID: "clock")
        navigation.request(requested)
        XCTAssertEqual(navigation.section, .appRules)
        XCTAssertEqual(navigation.pendingRoute, requested)
        XCTAssertTrue(navigation.ruleEditorState.isDirty)
        navigation.cancelNavigation()
        XCTAssertNil(navigation.pendingRoute)
        XCTAssertTrue(navigation.ruleEditorState.isDirty)
        XCTAssertEqual(navigation.searchText, "widgets")
    }

    func testDiscardNavigatesToTheExactRequestedControl() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        let requested = SettingsRoute(section: .layouts, tab: "niri", anchor: "Resize Increment")
        navigation.request(requested)
        navigation.finishPendingNavigation()
        XCTAssertEqual(navigation.route, requested)
        XCTAssertFalse(navigation.ruleEditorState.isDirty)
        XCTAssertNil(navigation.pendingRoute)
    }

    func testRuleCreationWaitsForDiscardApproval() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        let draft = AppRuleDraft()
        navigation.presentRuleDraft(draft)
        XCTAssertNil(navigation.ruleEditorState.requestedDraft)
        navigation.cancelNavigation()
        XCTAssertNil(navigation.ruleEditorState.requestedDraft)
        XCTAssertTrue(navigation.ruleEditorState.isDirty)
        navigation.presentRuleDraft(draft)
        navigation.finishPendingNavigation()
        XCTAssertEqual(navigation.ruleEditorState.requestedDraft?.id, draft.id)
        XCTAssertFalse(navigation.ruleEditorState.isDirty)
    }

    func testCanceledMonitorSetupDoesNotAppearOnALaterDisplayVisit() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        navigation.requestMonitorSetupPresentation()
        XCTAssertFalse(navigation.consumeMonitorSetupPresentationRequest())
        navigation.cancelNavigation()
        navigation.ruleEditorState.edit = nil
        navigation.section = .monitors
        XCTAssertFalse(navigation.consumeMonitorSetupPresentationRequest())
    }

    func testEditorLeaveGuardInterceptsAnotherSectionAndAllowsLocalRoutes() {
        let navigation = SettingsNavigationModel()
        navigation.proceed(to: SettingsRoute(section: .bar))
        var intercepted: [SettingsRoute?] = []
        navigation.leaveGuard = { route in
            intercepted.append(route)
            return true
        }
        let local = SettingsRoute(section: .bar, itemID: "clock")
        navigation.request(local)
        XCTAssertEqual(navigation.route, local)
        XCTAssertTrue(intercepted.isEmpty)
        navigation.searchText = "weather"
        let destination = SettingsRoute(section: .menuBar)
        navigation.request(destination)
        XCTAssertEqual(intercepted, [destination])
        XCTAssertEqual(navigation.route, local)
        XCTAssertEqual(navigation.searchText, "weather")
        navigation.proceed(to: destination)
        XCTAssertEqual(navigation.route, destination)
        XCTAssertEqual(intercepted, [destination])
        XCTAssertTrue(navigation.searchText.isEmpty)
    }

    func testProceedWithoutARouteClosesTheEditorWindow() {
        let navigation = SettingsNavigationModel()
        let initial = SettingsRoute(section: .bar, itemID: "clock")
        navigation.proceed(to: initial)
        var closed = 0
        navigation.closeWindow = { closed += 1 }
        navigation.proceed(to: nil)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(navigation.route, initial)
    }

    func testDismissingTheRuleDiscardPromptAfterMonitorNavigationKeepsSetupArmed() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        navigation.requestMonitorSetupPresentation()
        XCTAssertEqual(navigation.pendingRoute, SettingsRoute(section: .monitors))
        navigation.finishPendingNavigation()
        XCTAssertEqual(navigation.section, .monitors)
        XCTAssertTrue(navigation.hasPendingMonitorSetupPresentation)
        navigation.cancelNavigation()
        XCTAssertTrue(navigation.hasPendingMonitorSetupPresentation)
        XCTAssertTrue(navigation.consumeMonitorSetupPresentationRequest())
        XCTAssertFalse(navigation.consumeMonitorSetupPresentationRequest())
    }

    func testReopeningUsesLastDestinationAndTab() {
        let navigation = SettingsNavigationModel()
        navigation.section = .layouts
        navigation.selectTab("dwindle")
        XCTAssertEqual(navigation.route, SettingsRoute(section: .layouts, tab: "dwindle"))
    }
}
