// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class CommandPaletteNativeMenuTests: XCTestCase {
    func testDisabledModesStayOutOfThePickerAndIgnoreDirectOpenCommands() throws {
        let disabled: [CommandPaletteMode] = [.clipboard, .applications, .files]
        let explicitMode = try XCTUnwrap(disabled.first)
        let restoredMode = try XCTUnwrap(disabled.last)
        let fixture = CommandPaletteFocusFixture(initialMode: restoredMode)
        defer { fixture.cleanup() }
        let names = disabled.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        let source = "commandPalette: {disabledModes: [\(names)]}"
        let config = try SettingsYAMLFixture.decode(Data(source.utf8))
        let settings = fixture.controller.settings.commandPalette
        settings.apply(config.commandPalette)
        fixture.palette.toggle(wmController: fixture.controller, mode: explicitMode)
        XCTAssertFalse(fixture.palette.isVisible)

        let enabled = CommandPaletteMode.allCases.filter { !disabled.contains($0) }
        let navigable = enabled.filter { $0 != .menu }
        let initial = try XCTUnwrap(navigable.first)
        let next = try XCTUnwrap(navigable.dropFirst().first)
        _ = try fixture.show()
        XCTAssertEqual(fixture.palette.selectedMode, initial)
        fixture.palette.expandResults()
        XCTAssertEqual(fixture.palette.enabledModes, enabled)

        for (action, expected) in [(PaletteShortcut.nextGroup, next), (.previousGroup, initial)] {
            let tab = try CommandPaletteTestShortcuts.event(action, characters: "\t")
            XCTAssertTrue(fixture.palette.handleKeyDown(tab))
            XCTAssertEqual(fixture.palette.selectedMode, expected)
        }

        fixture.palette.toggle(wmController: fixture.controller, mode: restoredMode)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, initial)
        settings.disabledModes.removeAll { $0 == restoredMode }
        let updated = CommandPaletteMode.allCases.filter { $0 == restoredMode || !disabled.contains($0) }
        XCTAssertEqual(fixture.palette.enabledModes, updated)
    }

    func testDisablingEveryModeLeavesThePaletteClosedWithoutCapturingFocus() {
        var capturedFocus = false
        let fixture = CommandPaletteFocusFixture {
            $0.frontmostApplication = {
                capturedFocus = true
                return nil
            }
        }
        defer { fixture.cleanup() }
        fixture.controller.settings.commandPalette.disabledModes = CommandPaletteMode.allCases
        fixture.palette.toggle(wmController: fixture.controller)
        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertNil(fixture.palette.presentation.panel)
        XCTAssertFalse(capturedFocus)
    }

    func testDisablingAnOpenClipboardClosesItAndRejectsItsSelectionImmediately() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        _ = try fixture.show(mode: .clipboard)
        fixture.palette.expandResults()
        let row = try XCTUnwrap(fixture.palette.clipboardItems.first)
        fixture.palette.selectedItemID = .clipboard(row.id)
        XCTAssertNotNil(fixture.palette.resolvedSelectionAction(for: .primary))
        let closed = expectation(description: "The open clipboard closes after its mode is disabled")
        withObservationTracking {
            _ = fixture.palette.isVisible
        } onChange: { closed.fulfill() }

        fixture.controller.settings.commandPalette.disabledModes = [.clipboard]

        XCTAssertNil(fixture.palette.resolvedSelectionAction(for: .primary))
        await fulfillment(of: [closed], timeout: failureBound)
        XCTAssertFalse(fixture.palette.isVisible)
    }
}
