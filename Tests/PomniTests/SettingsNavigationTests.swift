// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import Pomni
import XCTest

@MainActor
final class SettingsNavigationTests: XCTestCase {
    func testEveryDestinationAppearsInExactlyOneSidebarGroup() {
        let destinations = SettingsSectionGroup.allCases.flatMap(\.sections)
        XCTAssertEqual(Set(destinations), Set(SettingsSection.allCases))
        XCTAssertEqual(destinations.count, Set(destinations).count)
        XCTAssertEqual(SettingsSectionGroup.desktop.sections, [.bar, .menuBar])
    }

    func testDirtyRuleBlocksNavigationAndCancelKeepsTheDraft() {
        let navigation = SettingsNavigationModel()
        navigation.section = .appRules
        navigation.ruleEditorState.edit = .init(draft: AppRuleDraft(), adding: false)
        let requested = SettingsRoute(section: .bar, itemID: "clock")
        navigation.request(requested)
        XCTAssertEqual(navigation.section, .appRules)
        XCTAssertEqual(navigation.pendingRoute, requested)
        XCTAssertTrue(navigation.ruleEditorState.isDirty)
        navigation.cancelNavigation()
        XCTAssertNil(navigation.pendingRoute)
        XCTAssertTrue(navigation.ruleEditorState.isDirty)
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
        let destination = SettingsRoute(section: .menuBar)
        navigation.request(destination)
        XCTAssertEqual(intercepted, [destination])
        XCTAssertEqual(navigation.route, local)
        navigation.proceed(to: destination)
        XCTAssertEqual(navigation.route, destination)
        XCTAssertEqual(intercepted, [destination])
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

    func testReopeningUsesLastDestinationAndTab() {
        let navigation = SettingsNavigationModel()
        navigation.section = .layouts
        navigation.selectTab("niri")
        XCTAssertEqual(navigation.route, SettingsRoute(section: .layouts, tab: "niri"))
    }
}
