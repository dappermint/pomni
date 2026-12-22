// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import XCTest

final class AppRuleTests: XCTestCase {
    func testNormalizeSingleTitleDropsSubstringWhenBothSet() {
        let rule = AppRule(
            bundleId: "com.test.app",
            titleSubstring: "Main",
            titleRegex: "^Main$",
            layout: .float
        )
        XCTAssertNil(rule.titleSubstring)
        XCTAssertEqual(rule.titleRegex, "^Main$")
    }

    func testNormalizeKeepsLoneTitleMatchers() {
        let substring = AppRule(bundleId: "a", titleSubstring: "Main", layout: .float)
        XCTAssertEqual(substring.titleSubstring, "Main")
        XCTAssertNil(substring.titleRegex)

        let regex = AppRule(bundleId: "a", titleRegex: "^Main$", layout: .float)
        XCTAssertNil(regex.titleSubstring)
        XCTAssertEqual(regex.titleRegex, "^Main$")
    }

    func testNormalizeSingleTitleAppliesOnDecode() throws {
        let json = """
        {"id":"00000000-0000-0000-0000-000000000001","bundleId":"com.test.app",\
        "titleSubstring":"Main","titleRegex":"^Main$","layout":"float"}
        """
        let rule = try JSONDecoder().decode(AppRule.self, from: Data(json.utf8))
        XCTAssertNil(rule.titleSubstring)
        XCTAssertEqual(rule.titleRegex, "^Main$")
    }

    func testHasEffect() {
        XCTAssertFalse(AppRule(bundleId: "com.test.app").hasEffect)
        XCTAssertFalse(AppRule(bundleId: "com.test.app", appNameSubstring: "Test").hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", layout: .float).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", assignToWorkspace: "2").hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: 0.05).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: 1.0).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", minWidth: 400).hasEffect)
        XCTAssertTrue(AppRule(bundleId: "com.test.app", minHeight: 300).hasEffect)
    }

    func testInvalidInitialContainerPrimarySpanDoesNotCountAsEffect() {
        for value in [0.049, 1.001, .nan, .infinity, -.infinity] {
            let rule = AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: value)
            XCTAssertNil(rule.validInitialContainerPrimarySpan)
            XCTAssertFalse(rule.hasEffect)
        }
    }

    @MainActor
    func testWorkspaceAssignmentForAllWindowsRoundTripsThroughEditorAndYAML() throws {
        let oldRule = AppRule(bundleId: "com.test.app", assignToWorkspace: "32")
        var settings = SettingsExport.defaults()
        settings.appRules = [oldRule]
        let original = try SettingsYAMLFixture.initialSource(settings)
        let loaded = try XCTUnwrap(SettingsYAMLFixture.decode(original).appRules.first)
        var draft = AppRuleDraft(rule: loaded)
        XCTAssertFalse(draft.assignToWorkspaceForAllWindows)

        draft.assignToWorkspaceForAllWindows = true
        XCTAssertFalse(draft.represents(loaded))
        settings.appRules = [draft.makeRule()]
        let enabled = try SettingsYAMLFixture.editing(original, to: settings)
        let enabledRule = try XCTUnwrap(SettingsYAMLFixture.decode(enabled).appRules.first)
        XCTAssertTrue(AppRuleDraft(rule: enabledRule).assignToWorkspaceForAllWindows)

        draft.assignToWorkspaceForAllWindows = false
        settings.appRules = [draft.makeRule()]
        let disabled = try SettingsYAMLFixture.editing(enabled, to: settings)
        XCTAssertFalse(String(decoding: disabled, as: UTF8.self).contains("assignToWorkspaceForAllWindows"))
        XCTAssertEqual(try SettingsYAMLFixture.decode(disabled).appRules.first, loaded)
    }

    func testInitialContainerPrimarySpanRoundTripsThroughYAML() throws {
        var export = SettingsExport.defaults()
        export.appRules = [AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: 0.5)]

        let data = try SettingsYAMLFixture.initialSource(export)
        let source = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(source.contains("initialContainerPrimarySpan: 0.5"))
        XCTAssertEqual(try SettingsYAMLFixture.decode(data).appRules.first?.initialContainerPrimarySpan, 0.5)
    }

    func testNilInitialContainerPrimarySpanIsOmittedFromJSONAndYAML() throws {
        let rule = AppRule(bundleId: "com.test.app", layout: .float)
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any]
        )
        XCTAssertNil(json["initialContainerPrimarySpan"])

        var export = SettingsExport.defaults()
        export.appRules = [rule]
        let sourceData = try SettingsYAMLFixture.initialSource(export)
        let source = try XCTUnwrap(String(data: sourceData, encoding: .utf8))
        XCTAssertFalse(source.contains("initialContainerPrimarySpan"))
        XCTAssertNil(try SettingsYAMLFixture.decode(sourceData).appRules.first?.initialContainerPrimarySpan)
    }

    func testLegacyInitialColumnWidthYAMLKeyIsRejected() throws {
        var export = SettingsExport.defaults()
        export.appRules = [
            AppRule(
                bundleId: "com.test.app",
                layout: .float,
                initialContainerPrimarySpan: 0.5
            )
        ]
        let canonical = String(decoding: try SettingsYAMLFixture.initialSource(export), as: UTF8.self)
        let legacy = Data(
            canonical.replacingOccurrences(
                of: "initialContainerPrimarySpan",
                with: "initialColumnWidth"
            ).utf8
        )

        XCTAssertThrowsError(try SettingsYAMLFixture.decode(legacy)) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("appRules[0].initialColumnWidth"),
                error.localizedDescription
            )
        }
    }

    @MainActor
    func testAppRulesRevisionChangesOnlyForDistinctRules() {
        let root = TestTemporaryDirectory.make(prefix: "PomniRuleRevision")
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        let baseline = settings.appRulesRevision
        let rules = [AppRule(bundleId: "com.test.app", layout: .float)]

        settings.appRules = rules
        XCTAssertEqual(settings.appRulesRevision, baseline + 1)

        settings.appRules = rules
        XCTAssertEqual(settings.appRulesRevision, baseline + 1)
    }

    func testDraftDefaultsAndRoundTripsInitialContainerPrimarySpan() {
        let emptyDraft = AppRuleDraft()
        XCTAssertFalse(emptyDraft.initialContainerPrimarySpanEnabled)
        XCTAssertEqual(emptyDraft.initialContainerPrimarySpan, 0.5)

        let rule = AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: 0.75)
        let draft = AppRuleDraft(rule: rule)
        XCTAssertTrue(draft.initialContainerPrimarySpanEnabled)
        XCTAssertEqual(draft.initialContainerPrimarySpan, 0.75)
        XCTAssertNil(draft.initialContainerPrimarySpanError)
        XCTAssertEqual(draft.makeRule(), rule)
    }

    func testSelectingBundledApplicationReplacesOnlyApplicationIdentityMatchers() {
        var draft = populatedDraft()
        let expectedId = draft.id

        draft.selectApplication(bundleId: "com.example.Bundled", appName: "Bundled")

        XCTAssertEqual(draft.id, expectedId)
        XCTAssertEqual(draft.bundleId, "com.example.Bundled")
        XCTAssertFalse(draft.appNameMatcherEnabled)
        XCTAssertEqual(draft.appNameSubstring, "")
        assertUnrelatedSelectionState(draft)
    }

    func testSelectingBundlelessApplicationReplacesOnlyApplicationIdentityMatchers() {
        var draft = populatedDraft()
        let expectedId = draft.id

        draft.selectApplication(bundleId: nil, appName: "Bundleless")

        XCTAssertEqual(draft.id, expectedId)
        XCTAssertEqual(draft.bundleId, "")
        XCTAssertTrue(draft.appNameMatcherEnabled)
        XCTAssertEqual(draft.appNameSubstring, "Bundleless")
        assertUnrelatedSelectionState(draft)
    }

    func testSelectingAnApplicationWithAnInvalidBundleIdUsesItsName() {
        let identifier = "Viewer 1.2-arm64"
        XCTAssertNotNil(AppRuleDraft(bundleId: identifier).bundleIdError)

        var draft = AppRuleDraft(bundleId: "com.example.Previous")
        draft.layoutAction = .float
        draft.selectApplication(bundleId: identifier, appName: "Viewer")

        XCTAssertTrue(draft.isValid)
        let rule = draft.makeRule()
        XCTAssertEqual(rule.bundleId, "")
        XCTAssertEqual(rule.appNameSubstring, "Viewer")
        XCTAssertEqual(rule.layout, .float)
    }

    func testGuidedRulePrefersAMatchableIdentifierAndKeepsWindowFiltersOnFallback() throws {
        func snapshot(_ bundleId: String, name: String?) -> WindowDecisionDebugSnapshot {
            WindowDecisionDebugSnapshot(
                token: nil,
                appName: name,
                bundleId: bundleId,
                title: "Document",
                axRole: "AXWindow",
                axSubrole: "AXStandardWindow",
                appFullscreen: false,
                manualOverride: nil,
                disposition: .managed,
                source: .heuristic,
                layoutDecisionKind: .fallbackLayout,
                deferredReason: nil,
                admissionOutcome: .trackedTiling,
                workspaceName: nil,
                minWidth: nil,
                minHeight: nil,
                initialNiriContainerPrimarySpan: nil,
                ruleProvenance: .none,
                heuristicReasons: [],
                attributeFetchSucceeded: true
            )
        }

        let name = "Viewer"
        let invalid = "Viewer 1.2-arm64"
        XCTAssertNotNil(AppRuleDraft(bundleId: invalid).bundleIdError)
        let window = snapshot(invalid, name: name)
        let fallback = try XCTUnwrap(AppRuleDraft.guided(from: window)).makeRule()
        XCTAssertEqual(fallback.bundleId, "")
        XCTAssertEqual(fallback.appNameSubstring, name)
        XCTAssertEqual(fallback.titleSubstring, window.title)
        XCTAssertEqual(fallback.axRole, window.axRole)
        XCTAssertEqual(fallback.axSubrole, window.axSubrole)
        XCTAssertNil(AppRuleDraft.guided(from: snapshot(invalid, name: nil)))

        let valid = "com.example.Viewer"
        let identified = try XCTUnwrap(AppRuleDraft.guided(from: snapshot(valid, name: name))).makeRule()
        XCTAssertEqual(identified.bundleId, valid)
        XCTAssertNil(identified.appNameSubstring)
    }

    func testInitialContainerPrimarySpanPercentConversionHandlesFractionsAndExtremeValues() {
        let proportion = 0.5555
        let percent = AppRulePrimarySpanPercent.percent(from: proportion)
        XCTAssertEqual(percent, 55.55)
        XCTAssertEqual(
            AppRulePrimarySpanPercent.proportion(from: percent),
            proportion
        )
        XCTAssertTrue(AppRulePrimarySpanPercent.percent(from: .greatestFiniteMagnitude).isInfinite)
        XCTAssertTrue(AppRulePrimarySpanPercent.percent(from: .nan).isNaN)
        XCTAssertEqual(AppRulePrimarySpanPercent.percent(from: .infinity), .infinity)
        XCTAssertEqual(AppRulePrimarySpanPercent.percent(from: -.infinity), -.infinity)
        XCTAssertEqual(
            AppRulePrimarySpanPercent.displayText(for: proportion, locale: Locale(identifier: "en_US_POSIX")),
            "55.55"
        )

        var invalidDraft = AppRuleDraft(bundleId: "com.test.app")
        invalidDraft.initialContainerPrimarySpanEnabled = true
        invalidDraft.initialContainerPrimarySpan = AppRulePrimarySpanPercent.proportion(from: 4.9)
        XCTAssertEqual(invalidDraft.initialContainerPrimarySpan, 0.049)
        XCTAssertNotNil(invalidDraft.initialContainerPrimarySpanError)
    }

    func testDraftEqualityAndRuleRepresentationAreNaNStable() {
        let rule = AppRule(bundleId: "com.test.app", initialContainerPrimarySpan: .nan)
        let lhs = AppRuleDraft(rule: rule)
        let rhs = AppRuleDraft(rule: rule)

        XCTAssertEqual(lhs, rhs)
        XCTAssertTrue(lhs.represents(rule))

        var changed = lhs
        changed.initialContainerPrimarySpan = .infinity
        XCTAssertNotEqual(changed, rhs)
        XCTAssertFalse(changed.represents(rule))
    }

    private func populatedDraft() -> AppRuleDraft {
        var draft = AppRuleDraft(bundleId: "com.example.Previous")
        draft.layoutAction = .float
        draft.assignToWorkspaceEnabled = true
        draft.assignToWorkspace = "work"
        draft.initialContainerPrimarySpanEnabled = true
        draft.initialContainerPrimarySpan = 0.7
        draft.minWidthEnabled = true
        draft.minWidth = 640
        draft.minHeightEnabled = true
        draft.minHeight = 480
        draft.appNameMatcherEnabled = true
        draft.appNameSubstring = "Previous"
        draft.titleMatcherMode = .regex
        draft.titleSubstring = "unchanged substring"
        draft.titleRegex = "^Document"
        draft.axRoleEnabled = true
        draft.axRole = "AXWindow"
        draft.axSubroleEnabled = true
        draft.axSubrole = "AXStandardWindow"
        return draft
    }

    private func assertUnrelatedSelectionState(_ draft: AppRuleDraft) {
        XCTAssertEqual(draft.layoutAction, .float)
        XCTAssertTrue(draft.assignToWorkspaceEnabled)
        XCTAssertEqual(draft.assignToWorkspace, "work")
        XCTAssertTrue(draft.initialContainerPrimarySpanEnabled)
        XCTAssertEqual(draft.initialContainerPrimarySpan, 0.7)
        XCTAssertTrue(draft.minWidthEnabled)
        XCTAssertEqual(draft.minWidth, 640)
        XCTAssertTrue(draft.minHeightEnabled)
        XCTAssertEqual(draft.minHeight, 480)
        XCTAssertEqual(draft.titleMatcherMode, .regex)
        XCTAssertEqual(draft.titleSubstring, "unchanged substring")
        XCTAssertEqual(draft.titleRegex, "^Document")
        XCTAssertTrue(draft.axRoleEnabled)
        XCTAssertEqual(draft.axRole, "AXWindow")
        XCTAssertTrue(draft.axSubroleEnabled)
        XCTAssertEqual(draft.axSubrole, "AXStandardWindow")
    }
}
