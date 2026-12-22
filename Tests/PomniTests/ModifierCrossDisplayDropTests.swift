// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import Pomni
import XCTest

extension CrossDisplayDragTests {
    private func beginModifierMove(_ token: WindowToken, in fixture: Fixture) throws -> CGPoint {
        fixture.controller.settings.gestures.mouseMoveModifier = .option
        let point = try XCTUnwrap(fixture.frame(token)).center
        XCTAssertTrue(fixture.handler.beginModifierMouseInteraction(
            .left, at: point, modifiers: .maskAlternate, windowIdUnderPointer: token.windowId
        ))
        return point
    }

    func testModifierCrossingUsesTheReleaseDisplayEvenWithoutAPrecedingDragThere() throws {
        let f = try makeFixture([.niri, .niri, .niri], sourceOrientation: .horizontal)
        let moved = addWindow(1, to: f.source, f)
        let other = addWindow(2, to: f.target, f)
        let third = f.workspaces[2]
        let partner = addWindow(3, to: third, f)
        f.layout()
        _ = try beginModifierMove(moved, in: f)
        let target = try XCTUnwrap(f.frame(other))
        f.handler.handleModifierMouseMove(at: target.center, released: false)
        XCTAssertEqual(f.handler.state.modifierDropFrame, target)
        f.handler.handleModifierMouseMove(at: try XCTUnwrap(f.frame(partner)).center, released: true)
        XCTAssertNil(f.handler.state.modifierDropFrame)
        XCTAssertFalse(f.handler.state.isMoving)
        XCTAssertEqual(f.manager.workspace(for: moved), third)
        XCTAssertEqual(f.manager.workspace(for: partner), f.source)
        XCTAssertEqual(f.manager.workspace(for: other), f.target)
    }
}
