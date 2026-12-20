// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriFirstPairTests: XCTestCase {
    private typealias Fixture = NiriInitialPlacementFixture

    func testRatioIsOptionalValidatedAndRoundTripsThroughTheStore() throws {
        XCTAssertNil(SettingsExport.defaults().niri.firstPairRatio)
        for value in ["0", "1", "-0.1", "1.5", ".nan", ".inf", "true"] {
            XCTAssertThrowsError(try SettingsDocument(Data("niri: { firstPairRatio: \(value) }".utf8))) { error in
                XCTAssertTrue(error.localizedDescription.contains("firstPairRatio"))
            }
        }
        let document = try SettingsDocument(Data("niri: { firstPairRatio: 0.625 }".utf8))
        let settings = NiriSettings()
        settings.apply(document.export.niri, baseline: .defaults())
        XCTAssertEqual(settings.export().firstPairRatio, 0.625)
        XCTAssertEqual(try SettingsDocument(document.data).export.niri.firstPairRatio, 0.625)
    }

    func testOnlyTheSecondLiveWindowSplitsTheStripOnEitherAxis() async throws {
        for orientation in Monitor.Orientation.allCases {
            let fixture = try Fixture(orientation: orientation)
            defer { fixture.stop() }
            let ratio = 2.0 / 3
            let niri = fixture.controller.settings.niri
            niri.firstPairRatio = ratio
            niri.defaultContainerPrimarySpan = ratio
            niri.shrinkToFit = true
            niri.fitToVisibleContainerCount = true
            niri.singleWindowFit = .fullScreen
            fixture.controller.updateNiriConfig(
                singleWindowFit: .fullScreen, defaultContainerPrimarySpan: ratio, shrinkToFit: true
            )
            let first = fixture.window()
            await fixture.admit(first)
            _ = try fixture.plan()
            let second = fixture.window()
            await fixture.admit(second)
            let plan = try fixture.plan()
            let span: KeyPath<CGRect, CGFloat> = orientation == .horizontal ? \.width : \.height
            let firstSpan = try plan.frame(for: first.token)[keyPath: span]
            let secondSpan = try plan.frame(for: second.token)[keyPath: span]
            let gap = fixture.controller.innerGap(for: fixture.primary)
            XCTAssertEqual(firstSpan + gap, 2 * (secondSpan + gap), accuracy: 2)
            let axis: KeyPath<NiriContainer, ProportionalSize> = orientation == .horizontal ? \.width : \.height
            let existing = try fixture.column(first)
            let opened = try fixture.column(second)
            XCTAssertEqual(existing[keyPath: axis], .proportion(ratio))
            XCTAssertEqual(opened[keyPath: axis], .proportion(1 - ratio))

            fixture.manager.withEngineMutationScope {
                existing.width = .proportion(0.6)
                existing.height = .proportion(0.6)
            }
            try fixture.focus(first)
            _ = try fixture.plan()
            XCTAssertEqual(existing[keyPath: axis], .proportion(0.6))
            let third = fixture.window()
            await fixture.admit(third)
            _ = try fixture.plan()
            XCTAssertEqual(existing[keyPath: axis], .proportion(0.6))
            XCTAssertEqual(try fixture.column(third)[keyPath: axis], .proportion(ratio))
        }
    }

    func testInventoryWithoutALiveOpenKeepsTheNormalWidths() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        let first = fixture.window()
        await fixture.admit(first)
        _ = try fixture.plan()
        let original = try fixture.column(first).width
        fixture.controller.settings.niri.firstPairRatio = 0.625
        let second = fixture.window()
        fixture.finishViaRescan(second)
        _ = try fixture.plan()
        XCTAssertEqual(try fixture.column(first).width, original)
        XCTAssertEqual(try fixture.column(second).width, original)
    }

    func testRuleDirectedOpensOnlySizeTheDestinationWorkspace() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.niri.firstPairRatio = 0.625
        let bundle = "org.omniwm.fixture.secondary"
        fixture.setRules(.init(bundleId: bundle, assignToWorkspace: Fixture.secondaryName))
        let other = fixture.window()
        await fixture.admit(other)
        _ = try fixture.plan()
        let original = try fixture.column(other).width
        let first = fixture.window(bundleId: bundle)
        let second = fixture.window(bundleId: bundle)
        await fixture.admit(first)
        await fixture.admit(second)
        _ = try fixture.plan(fixture.destination)
        XCTAssertEqual(try fixture.column(first, in: fixture.destination).width, .proportion(0.625))
        XCTAssertEqual(try fixture.column(second, in: fixture.destination).width, .proportion(0.375))
        XCTAssertEqual(try fixture.column(other).width, original)
    }

    func testMoveBeforeFirstLayoutDropsTheSplit() async throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        fixture.controller.settings.niri.firstPairRatio = 0.625
        let first = fixture.window()
        await fixture.admit(first)
        _ = try fixture.plan()
        let original = try fixture.column(first).width
        let moving = fixture.window()
        await fixture.admit(moving)
        fixture.manager.setWorkspace(for: moving.token, to: fixture.destination)
        _ = try fixture.plan(fixture.destination)
        fixture.manager.setWorkspace(for: moving.token, to: fixture.source)
        _ = try fixture.plan()
        XCTAssertEqual(try fixture.column(first).width, original)
    }
}
