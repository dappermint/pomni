// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Combine
@testable import Pomni
import PomniAutomation
import PomniIPC
import XCTest

@MainActor
final class CommandPaletteFocusTests: XCTestCase {
    func testAnimatedPaletteRevealsCompactAndExpandsWhileSearchStaysFocused() async throws {
        let fixture = CommandPaletteFocusFixture(animationsEnabled: true)
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        let compactFrame = panel.frame

        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(fixture.palette.isExpanded)
        XCTAssertLessThan(compactFrame.height, 100)

        let revealed = expectation(description: "Compact palette completes its reveal")
        let revealObservation = panel.publisher(for: \.alphaValue, options: [.initial, .new])
            .first { $0 >= 0.99 }
            .sink { _ in revealed.fulfill() }
        await fulfillment(of: [revealed], timeout: failureBound)
        revealObservation.cancel()
        XCTAssertEqual(panel.frame.height, compactFrame.height)

        let expanded = expectation(description: "Animated panel reaches expanded height")
        let resizeEvents = NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel)
            .compactMap { ($0.object as? NSPanel)?.frame.height }
            .share()
        let expandedObservation = resizeEvents
            .first { $0 >= CommandPalettePanel.expandedHeight - 0.5 }
            .sink { _ in expanded.fulfill() }

        try fixture.insertText("first")
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(panel.frame.height, compactFrame.height)
        await fulfillment(of: [expanded], timeout: failureBound)
        expandedObservation.cancel()
        fixture.layout()
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(panel.frame.height, CommandPalettePanel.expandedHeight)
        XCTAssertTrue(panel.firstResponder is NSTextView)
        try fixture.insertText(" second")
        XCTAssertEqual(fixture.palette.searchText, "first second")

        let closing = expectation(description: "Cancel animation starts collapsing the panel")
        let closingObservation = resizeEvents
            .first { $0 < CommandPalettePanel.expandedHeight - 0.5 }
            .sink { _ in closing.fulfill() }
        fixture.palette.toggle(wmController: fixture.controller)
        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertEqual(panel.frame.height, CommandPalettePanel.expandedHeight)
        XCTAssertEqual(fixture.palette.searchText, "first second")
        await fulfillment(of: [closing], timeout: failureBound)
        closingObservation.cancel()
        XCTAssertEqual(fixture.palette.searchText, "first second")

        let reopenedPanel = try await showAndWaitForEditing(fixture)
        XCTAssertTrue(reopenedPanel === panel)
        let reopenedExpansion = expectation(description: "Reopened palette reaches expanded height")
        let reopenedObservation = resizeEvents
            .first { $0 >= CommandPalettePanel.expandedHeight - 0.5 }
            .sink { _ in reopenedExpansion.fulfill() }
        try fixture.insertText("reopened")
        await fulfillment(of: [reopenedExpansion], timeout: failureBound)
        reopenedObservation.cancel()
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(fixture.palette.searchText, "reopened")
        XCTAssertTrue(panel.firstResponder is NSTextView)
    }

    func testCollapsedDownAndEnterExpandWindowsWithoutSkippingFirstRow() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let manager = fixture.controller.workspaceManager
        let workspaceId = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        for windowId in [92_201, 92_202] {
            _ = manager.addWindow(
                AXWindowRef(element: AXUIElementCreateApplication(92_200), windowId: windowId),
                pid: 92_200,
                windowId: windowId,
                to: workspaceId
            )
        }
        _ = try fixture.show()
        let first = try XCTUnwrap(fixture.palette.filteredWindowItems.first?.id)
        let second = try XCTUnwrap(fixture.palette.filteredWindowItems.dropFirst().first?.id)
        XCTAssertFalse(fixture.palette.isExpanded)
        XCTAssertEqual(fixture.palette.selectedItemID, .window(first))

        fixture.palette.moveSelection(by: 1)
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(fixture.palette.selectedItemID, .window(first))
        fixture.palette.moveSelection(by: 1)
        XCTAssertEqual(fixture.palette.selectedItemID, .window(second))

        fixture.palette.toggle(wmController: fixture.controller)
        _ = try fixture.show()
        XCTAssertFalse(fixture.palette.isExpanded)
        fixture.palette.selectCurrent()
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(fixture.palette.selectedItemID, .window(first))
    }

    func testShowResultsOnOpenOpensEveryModeExpanded() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        fixture.controller.settings.commandPalette.openExpanded = true

        for mode in [CommandPaletteMode.windows, .commands, .clipboard] {
            fixture.controller.settings.commandPaletteLastMode = mode
            _ = try fixture.show()
            XCTAssertEqual(fixture.palette.selectedMode, mode)
            XCTAssertTrue(fixture.palette.isExpanded, "\(mode) opened collapsed")
            fixture.palette.toggle(wmController: fixture.controller)
        }

        fixture.controller.settings.commandPalette.unifiedSearch = true
        _ = try fixture.show()
        XCTAssertTrue(fixture.palette.isExpanded, "unified search opened collapsed")
    }

    func testShowResultsOnOpenKeepsAnEmptyUnifiedSearchCompact() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let settings = fixture.controller.settings.commandPalette
        settings.openExpanded = true
        settings.unifiedSearch = true
        XCTAssertTrue(settings.searchedModes.contains(.windows))
        settings.searchedModes.removeAll { $0 == .windows }

        _ = try fixture.show()

        XCTAssertTrue(fixture.palette.isUnifiedSearch)
        XCTAssertFalse(fixture.palette.isExpanded, "an empty unified search without windows opened blank")
    }

    func testDefaultOpenExpandsOnlyLauncherModes() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        XCTAssertFalse(fixture.controller.settings.commandPalette.openExpanded)

        for mode in CommandPaletteMode.allCases where mode != .menu {
            fixture.controller.settings.commandPaletteLastMode = mode
            _ = try fixture.show()
            XCTAssertEqual(fixture.palette.selectedMode, mode)
            XCTAssertEqual(fixture.palette.isExpanded, mode == .applications || mode == .files, "\(mode)")
            fixture.palette.toggle(wmController: fixture.controller)
        }

        fixture.controller.settings.commandPalette.unifiedSearch = true
        _ = try fixture.show()
        XCTAssertFalse(fixture.palette.isExpanded, "unified search opened expanded")
    }

    func testTypingExpandsCompactPaletteAndKeepsSearchEditable() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        let compactFrame = panel.frame

        XCTAssertFalse(fixture.palette.isExpanded)
        XCTAssertLessThan(compactFrame.height, 100)

        try fixture.insertText("first")
        fixture.layout()

        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertGreaterThan(panel.frame.height, compactFrame.height + 200)
        XCTAssertEqual(panel.frame.maxY, compactFrame.maxY)
        try fixture.insertText(" second")
        XCTAssertEqual(fixture.palette.searchText, "first second")
    }

    func testModeSelectionExpandsCompactPaletteAndKeepsSearchEditable() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        let compactFrame = panel.frame

        fixture.palette.selectMode(.clipboard)
        fixture.layout()

        XCTAssertEqual(fixture.palette.selectedMode, .clipboard)
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertGreaterThan(panel.frame.height, compactFrame.height + 200)
        XCTAssertEqual(panel.frame.maxY, compactFrame.maxY)
        await waitForSearchEditing(panel)
        try fixture.insertText("clipboard")
        XCTAssertEqual(fixture.palette.searchText, "clipboard")
    }

    func testResizedExpandedPaletteKeepsPlacementAcrossReopen() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)

        fixture.palette.selectMode(.clipboard)
        fixture.layout()
        let initialFrame = panel.frame
        let requestedFrame = panel.constrainFrameRect(
            NSRect(
                x: initialFrame.minX + 24,
                y: initialFrame.minY + 20,
                width: initialFrame.width + 40,
                height: initialFrame.height + 32
            ),
            to: try XCTUnwrap(panel.screen)
        )
        panel.setFrame(requestedFrame, display: true)
        fixture.layout()
        let resizedFrame = panel.frame

        XCTAssertGreaterThan(resizedFrame.width, initialFrame.width + 20)
        XCTAssertGreaterThan(resizedFrame.height, initialFrame.height + 16)
        XCTAssertEqual(resizedFrame.minX, requestedFrame.minX)
        XCTAssertEqual(resizedFrame.minY, requestedFrame.minY)

        fixture.palette.toggle(wmController: fixture.controller)
        XCTAssertFalse(panel.isVisible)

        let reopenedPanel = try await showAndWaitForEditing(fixture)
        XCTAssertTrue(reopenedPanel === panel)
        XCTAssertFalse(fixture.palette.isExpanded)
        XCTAssertEqual(reopenedPanel.frame.minX, resizedFrame.minX)
        XCTAssertEqual(reopenedPanel.frame.width, resizedFrame.width)
        XCTAssertEqual(reopenedPanel.frame.maxY, resizedFrame.maxY)

        fixture.palette.selectMode(.clipboard)
        fixture.layout()
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(reopenedPanel.frame.minX, resizedFrame.minX)
        XCTAssertEqual(reopenedPanel.frame.width, resizedFrame.width)
        XCTAssertEqual(reopenedPanel.frame.height, resizedFrame.height)
        XCTAssertEqual(reopenedPanel.frame.maxY, resizedFrame.maxY)
    }

    func testOpeningAndReopeningFocusSearchWithoutClicking() async throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)

        try fixture.insertText("first")
        XCTAssertEqual(fixture.palette.searchText, "first")

        fixture.palette.toggle(wmController: fixture.controller)
        fixture.layout()
        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertFalse(panel.isVisible)

        let reopenedPanel = try await showAndWaitForEditing(fixture)
        XCTAssertTrue(reopenedPanel === panel)
        XCTAssertEqual(fixture.palette.searchText, "")
        try fixture.insertText("second")
        XCTAssertEqual(fixture.palette.searchText, "second")
    }

    func testChangingModeReturnsFocusToSearch() async throws {
        let app = NSRunningApplication.current
        let fixture = CommandPaletteFocusFixture { environment in
            environment.frontmostApplication = { app }
            environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
            environment.ownBundleIdentifier = { "org.example.palette-test" }
            environment.fetchMenuItems = { _ in [] }
        }
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        for mode in [CommandPaletteMode.clipboard, .windows, .commands, .menu] {
            XCTAssertTrue(panel.makeFirstResponder(nil))
            fixture.palette.selectedMode = mode
            fixture.layout()
            await waitForSearchEditing(panel)
            try fixture.insertText(mode.rawValue)
            XCTAssertTrue(fixture.palette.searchText.hasSuffix(mode.rawValue))
            XCTAssertEqual(fixture.palette.selectedMode, mode)
        }
    }

    func testRequestedModeOpensSwitchesAndClosesPalette() throws {
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard)
        defer { fixture.cleanup() }

        _ = try fixture.show(mode: .windows)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, .windows)
        XCTAssertEqual(fixture.controller.settings.commandPaletteLastMode, .windows)

        fixture.palette.searchText = "query"
        fixture.palette.toggle(wmController: fixture.controller, mode: .commands)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, .commands)
        XCTAssertEqual(fixture.palette.searchText, "query")

        fixture.palette.toggle(wmController: fixture.controller, mode: .commands)
        XCTAssertFalse(fixture.palette.isVisible)

        fixture.palette.toggle(wmController: fixture.controller)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, .commands)
    }

    func testArrowKeysNavigateBeforeAnyMouseInteraction() async throws {
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard)
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        let first = try XCTUnwrap(fixture.palette.filteredClipboardItems.first)
        let last = try XCTUnwrap(fixture.palette.filteredClipboardItems.last)
        XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(first.id))

        try sendKey(keyCode: 125, characters: "\u{F701}", to: panel)
        XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(last.id))
        try sendKey(keyCode: 126, characters: "\u{F700}", to: panel)
        XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(first.id))

        for (action, expected) in [(PaletteShortcut.nextResult, last), (.previousResult, first)] {
            let chord = try CommandPaletteTestShortcuts.chord(action)
            try sendKey(
                keyCode: UInt16(chord.keyCode), characters: "",
                modifiers: CommandPaletteTestShortcuts.modifiers(chord), to: panel
            )
            XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(expected.id))
        }

        try fixture.insertText("typed")
        XCTAssertEqual(fixture.palette.searchText, "typed")
    }

    func testMarkedTextKeepsClipboardNavigationAndSelectionInTextEditor() async throws {
        var copyCount = 0
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard) { environment in
            environment.copyClipboardItem = { _, _ in
                copyCount += 1
                return true
            }
        }
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
        let selection = fixture.palette.selectedItemID

        let action = try XCTUnwrap(ActionCatalog.spec(for: .paletteShortcut(.nextResult)))
        let chord = KeyBinding(keyCode: UInt32(kVK_ANSI_F), modifiers: action.defaultBinding.modifiers)
        fixture.controller.settings.updateTrigger(for: action.id, newTrigger: .chord(chord))
        fixture.palette.refreshPaletteShortcutsIfVisible()

        editor.setMarkedText(
            "候",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(editor.hasMarkedText())
        try sendKey(keyCode: 125, characters: "\u{F701}", to: panel)
        XCTAssertEqual(fixture.palette.selectedItemID, selection)
        XCTAssertTrue(editor.hasMarkedText())
        try sendKey(
            keyCode: UInt16(chord.keyCode), characters: "f",
            modifiers: CommandPaletteTestShortcuts.modifiers(chord), to: panel
        )
        XCTAssertEqual(fixture.palette.selectedItemID, selection)

        editor.setMarkedText(
            "候",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(editor.hasMarkedText())
        try sendKey(keyCode: 36, characters: "\r", to: panel)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(copyCount, 0)

        editor.setMarkedText(
            "候",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try sendKey(keyCode: 53, characters: "\u{1B}", to: panel)
        XCTAssertTrue(fixture.palette.isVisible)

        editor.setMarkedText(
            "候",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        try sendKey(keyCode: 48, characters: "\t", to: panel)
        XCTAssertEqual(fixture.palette.selectedMode, .clipboard)
    }

    func testClipboardReturnCopiesSelectedItem() async throws {
        var copiedIDs: [UUID] = []
        let copied = expectation(description: "Selected clipboard item was copied")
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard) { environment in
            environment.copyClipboardItem = { _, id in
                copiedIDs.append(id)
                copied.fulfill()
                return true
            }
        }
        defer { fixture.cleanup() }
        let panel = try await showAndWaitForEditing(fixture)
        fixture.palette.selectMode(.clipboard)
        let selected = try XCTUnwrap(fixture.palette.filteredClipboardItems.dropFirst().first)
        XCTAssertEqual(selected.title, "Beta")
        fixture.palette.selectedItemID = .clipboard(selected.id)

        try sendKey(keyCode: 36, characters: "\r", to: panel)
        await fulfillment(of: [copied], timeout: failureBound)
        XCTAssertEqual(copiedIDs, [selected.id])
        XCTAssertFalse(fixture.palette.isVisible)
    }

    func testClipboardChangesReloadSelectedPreviewAndUnsubscribeOnDismiss() async throws {
        let first = ClipboardPaletteItem(
            id: UUID(), title: "First", subtitle: "", kind: .text, sourceBundleIdentifier: nil,
            lastCopiedAt: .distantPast, numberOfCopies: 1, byteCount: 5
        )
        let second = ClipboardPaletteItem(
            id: UUID(), title: "Second", subtitle: "", kind: .text, sourceBundleIdentifier: nil,
            lastCopiedAt: .distantPast, numberOfCopies: 1, byteCount: 6
        )
        let firstPreview = expectation(description: "First selected item preview loaded")
        let secondPreview = expectation(description: "New selected item preview loaded")
        var observer: (@MainActor @Sendable ([ClipboardPaletteItem]) -> Void)?
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard) { environment in
            environment.clipboardItems = { _ in [first] }
            environment.observeClipboardItems = { _, callback in observer = callback }
            environment.clipboardItemPreview = { _, id in
                if id == first.id {
                    firstPreview.fulfill()
                    return .text("First full text")
                }
                secondPreview.fulfill()
                return .text("Second full text")
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()
        await fulfillment(of: [firstPreview], timeout: failureBound)
        XCTAssertEqual(fixture.palette.clipboardPreview, .text("First full text"))

        observer?([second])
        await fulfillment(of: [secondPreview], timeout: failureBound)
        XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(second.id))
        XCTAssertEqual(fixture.palette.clipboardPreview, .text("Second full text"))

        fixture.palette.toggle(wmController: fixture.controller)
        XCTAssertNil(observer)
    }

    func testClipboardDisableWhileOpenClearsModeAndRejectsEdits() throws {
        let item = ClipboardPaletteItem(
            id: UUID(), title: "Saved", subtitle: "", kind: .text, sourceBundleIdentifier: nil,
            lastCopiedAt: .distantPast, numberOfCopies: 1, byteCount: 5
        )
        var historyEnabled = true
        var observer: (@MainActor @Sendable ([ClipboardPaletteItem]) -> Void)?
        var mutationCalls = 0
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard) { environment in
            environment.clipboardItems = { _ in [item] }
            environment.isClipboardHistoryEnabled = { _ in historyEnabled }
            environment.observeClipboardItems = { _, callback in observer = callback }
            environment.setClipboardItemPinned = { _, _, _ in
                mutationCalls += 1
                return []
            }
            environment.deleteClipboardItem = { _, _ in
                mutationCalls += 1
                return []
            }
            environment.confirmClearClipboardHistory = {
                mutationCalls += 1
                return true
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()
        XCTAssertEqual(fixture.palette.selectedItemID, .clipboard(item.id))

        historyEnabled = false
        observer?([])

        XCTAssertFalse(fixture.palette.isClipboardHistoryEnabled)
        XCTAssertTrue(fixture.palette.clipboardItems.isEmpty)
        XCTAssertNil(fixture.palette.selectedItemID)
        XCTAssertNil(fixture.palette.clipboardPreview)
        fixture.palette.setClipboardItemPinned(true, id: item.id)
        fixture.palette.deleteClipboardItem(item.id)
        fixture.palette.clearClipboardHistory()
        XCTAssertEqual(mutationCalls, 0)
    }

    func testClipboardClearFailureKeepsItemsAndShowsError() async throws {
        enum ClearFailure: Error { case saveFailed }
        let failed = expectation(description: "Clipboard clear failed")
        var resignKey: (() -> Void)?
        let fixture = CommandPaletteFocusFixture(initialMode: .clipboard) { environment in
            environment.confirmClearClipboardHistory = {
                resignKey?()
                return true
            }
            environment.clearClipboardHistory = { _ in
                failed.fulfill()
                throw ClearFailure.saveFailed
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()
        fixture.palette.selectMode(.clipboard)
        let itemCount = fixture.palette.clipboardItems.count
        let event = try CommandPaletteTestShortcuts.event(.nextResult)
        resignKey = {
            XCTAssertFalse(fixture.palette.handlesLocalKey(event))
            fixture.palette.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        }

        let error = "Could not clear clipboard history."
        fixture.palette.clearClipboardHistory()
        XCTAssertTrue(fixture.palette.handlesLocalKey(event))
        await fulfillment(of: [failed], timeout: failureBound)
        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertTrue(fixture.palette.isExpanded)
        XCTAssertEqual(fixture.palette.clipboardItems.count, itemCount)
        XCTAssertEqual(fixture.palette.clipboardErrorText, error)
        fixture.palette.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertFalse(fixture.palette.isVisible)
    }

    func testCommandSelectionRunsThroughDispatcherAndDismisses() throws {
        var dispatched: [HotkeyCommand] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.performCommand = { _, command in
                dispatched.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()

        fixture.palette.selectMode(.commands)
        fixture.palette.selectedItemID = .command("openMenuAnywhere")
        fixture.palette.selectCurrent()

        XCTAssertEqual(dispatched, [.openMenuAnywhere])
        XCTAssertFalse(fixture.palette.isVisible)
    }

    func testOpeningSettingsOrWelcomeRunsWithoutRestoringTheCapturedApp() throws {
        let app = NSRunningApplication.current
        var dispatched: [HotkeyCommand] = []
        var failures: [String] = []
        var restoreAttempts: [pid_t] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.ownProcessIdentifier = { app.processIdentifier &+ 1 }
            environment.frontmostApplication = { app }
            environment.runningApplication = { $0 == app.processIdentifier ? app : nil }
            environment.restoreCommandFocus = {
                restoreAttempts.append($0.app.processIdentifier)
                return false
            }
            environment.presentCommandFailure = { failures.append($0) }
            environment.performCommand = { _, command in
                dispatched.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }
        for (id, expected) in [
            ("openMenuAnywhere", [HotkeyCommand]()), ("openSettings", [.openSettings]), ("openWelcome", [.openWelcome])
        ] {
            dispatched.removeAll()
            failures.removeAll()
            restoreAttempts.removeAll()
            _ = try fixture.show()
            XCTAssertEqual(
                fixture.palette.focusSession.restoreFocusTarget?.app.processIdentifier,
                app.processIdentifier
            )
            fixture.palette.selectMode(.commands)
            fixture.palette.selectedItemID = .command(id)
            fixture.palette.selectCurrent()
            XCTAssertEqual(dispatched, expected, id)
            XCTAssertEqual(failures.isEmpty, !expected.isEmpty, id)
            XCTAssertEqual(restoreAttempts, expected.isEmpty ? [app.processIdentifier] : [], id)
        }
    }

    func testCommandForInactiveLayoutCannotBeSelected() throws {
        var dispatched: [HotkeyCommand] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.performCommand = { _, command in
                dispatched.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()
        let incompatible = try XCTUnwrap(fixture.palette.commandItems.first { !$0.isLayoutCompatible })

        fixture.palette.selectMode(.commands)
        fixture.palette.selectedItemID = .command(incompatible.id)
        fixture.palette.selectCurrent()

        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertTrue(fixture.palette.isVisible)
    }

    func testSelectingPaletteToggleClosesWithoutReopening() throws {
        var dispatched: [HotkeyCommand] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.performCommand = { _, command in
                dispatched.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()

        fixture.palette.selectMode(.commands)
        fixture.palette.selectedItemID = .command("openCommandPalette")
        fixture.palette.selectCurrent()

        XCTAssertFalse(fixture.palette.isVisible)
        XCTAssertTrue(dispatched.isEmpty)
    }

    func testSelectingPaletteModeCommandClearsQueryAndSwitchesModeInPlace() throws {
        var dispatched: [HotkeyCommand] = []
        let fixture = CommandPaletteFocusFixture { environment in
            environment.performCommand = { _, command in
                dispatched.append(command)
                return .executed
            }
        }
        defer { fixture.cleanup() }
        _ = try fixture.show()

        fixture.palette.selectMode(.commands)
        fixture.palette.searchText = "clipboard"
        fixture.palette.selectedItemID = .command("openCommandPalette.clipboard")
        fixture.palette.selectCurrent()

        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, .clipboard)
        XCTAssertEqual(fixture.palette.searchText, "")
        XCTAssertEqual(fixture.palette.filteredClipboardItems.map(\.title), ["Alpha", "Beta"])
        XCTAssertTrue(dispatched.isEmpty)
    }

    func testSelectingLauncherModeCommandStartsWithEmptyQuery() throws {
        for mode in [CommandPaletteMode.applications, .files] {
            var submittedQueries: [String] = []
            let fixture = CommandPaletteFocusFixture { environment in
                environment.submitApplicationSearch = { _, query, _, _, _ in submittedQueries.append(query) }
                environment.submitFileSearch = { _, query, _, _, _ in submittedQueries.append(query) }
            }
            defer { fixture.cleanup() }
            _ = try fixture.show(mode: .commands)

            fixture.palette.searchText = mode.rawValue
            fixture.palette.selectedItemID = .command("openCommandPalette.\(mode.rawValue)")
            fixture.palette.selectCurrent()

            XCTAssertTrue(fixture.palette.isVisible)
            XCTAssertEqual(fixture.palette.selectedMode, mode)
            XCTAssertEqual(submittedQueries, [""])
        }
    }

    func testSelectingCurrentPaletteModeCommandKeepsQueryAndStaysOpen() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        _ = try fixture.show(mode: .commands)

        fixture.palette.searchText = "commands"
        fixture.palette.selectedItemID = .command("openCommandPalette.commands")
        fixture.palette.selectCurrent()

        XCTAssertTrue(fixture.palette.isVisible)
        XCTAssertEqual(fixture.palette.selectedMode, .commands)
        XCTAssertEqual(fixture.palette.searchText, "commands")
        XCTAssertEqual(fixture.palette.selectedItemID, .command("openCommandPalette.commands"))
    }

    func testCommandWaitsForCapturedAppAndWindowFocus() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var focusedWindowID: CGWindowID = 43
        var dispatched: [HotkeyCommand] = []
        var environment = CommandPaletteEnvironment()
        environment.ownProcessIdentifier = { -1 }
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = { frontmostApp }
        environment.restoreCommandFocus = { _ in true }
        environment.focusedWindowID = { _ in focusedWindowID }
        environment.performCommand = { _, command in
            dispatched.append(command)
            return .executed
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let target = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: 42)

        executor.perform(.command(fixture.controller, .openMenuAnywhere, target))
        XCTAssertTrue(dispatched.isEmpty)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertTrue(dispatched.isEmpty)
        focusedWindowID = 42
        executor.focusedWindowChanged(pid: app.processIdentifier)
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(dispatched, [.openMenuAnywhere])
    }

    func testCancelledCommandHandoffDoesNotDispatch() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var dispatched: [HotkeyCommand] = []
        var presentedMessages: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.ownProcessIdentifier = { -1 }
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = { frontmostApp }
        environment.restoreCommandFocus = { _ in true }
        environment.performCommand = { _, command in
            dispatched.append(command)
            return .executed
        }
        environment.presentCommandFailure = { presentedMessages.append($0) }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let target = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: nil)

        executor.perform(.command(fixture.controller, .openMenuAnywhere, target))
        executor.cancelPendingCommand()
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertTrue(presentedMessages.isEmpty)
    }

    func testUnrelatedActivationCancelsCommandHandoff() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var dispatched: [HotkeyCommand] = []
        var presentedMessages: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.ownProcessIdentifier = { -1 }
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = { frontmostApp }
        environment.restoreCommandFocus = { _ in true }
        environment.performCommand = { _, command in
            dispatched.append(command)
            return .executed
        }
        environment.presentCommandFailure = { presentedMessages.append($0) }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let target = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: nil)

        executor.perform(.command(fixture.controller, .openMenuAnywhere, target))
        executor.applicationActivated(pid: app.processIdentifier + 1)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertEqual(presentedMessages, ["Focus moved to another app."])
    }

    func testUnavailableCommandTargetReportsFailureWithoutRetargeting() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        var dispatched = false
        var presentedMessages: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.ownProcessIdentifier = { -1 }
        environment.runningApplication = { _ in nil }
        environment.performCommand = { _, _ in
            dispatched = true
            return .executed
        }
        environment.presentCommandFailure = { presentedMessages.append($0) }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let target = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: nil)

        executor.perform(.command(fixture.controller, .openMenuAnywhere, target))

        XCTAssertFalse(dispatched)
        XCTAssertEqual(presentedMessages, ["The original app is no longer available."])
    }

    func testCommandDispatcherFailureIsReported() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        var presentedMessages: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.performCommand = { _, _ in .windowActionFailed }
        environment.presentCommandFailure = { presentedMessages.append($0) }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)

        executor.perform(.command(fixture.controller, .windowState(.close), nil))

        XCTAssertEqual(presentedMessages, ["The command could not be completed."])
    }

    func testUnreachableWorkspaceCommandsOnOneMonitorStaySilent() throws {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let controller = fixture.controller
        let manager = controller.workspaceManager
        let monitor = try XCTUnwrap(manager.monitors.first)
        manager.applyMonitorConfigurationChange([monitor])
        manager.applySettings()
        let workspace = try XCTUnwrap(manager.activeWorkspaceOrFirst(on: monitor.id))
        let pid = ProcessInfo.processInfo.processIdentifier
        let windowID = Int(pid)
        let window = manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowID),
            pid: pid, windowId: windowID, to: workspace.id
        )
        XCTAssertTrue(manager.setManagedFocus(window, in: workspace.id))
        let names = controller.settings.workspaces.configurations.map(\.name)
        let unused = try XCTUnwrap(Int(WorkspaceIDPolicy.lowestUnusedRawID(in: names)))
        let missingSlot = names.count + 1
        var failures: [String] = []
        var results: [ExternalCommandResult] = []
        var environment = CommandPaletteEnvironment()
        environment.presentCommandFailure = { failures.append($0) }
        environment.performCommand = { controller, command in
            let result = controller.commandHandler.performCommand(command)
            results.append(result)
            return result
        }
        let executor = CommandPaletteActionExecutor(
            environment: environment, focusSession: CommandPaletteFocusSession(environment: environment)
        )
        let commands: [HotkeyCommand] = [
            .workspace(.moveToMonitor(.right)), .workspace(.switchTo(unused - 1)), .workspace(.switchSlot(missingSlot))
        ]
        for command in commands { executor.perform(.command(controller, command, nil)) }
        XCTAssertEqual(results, commands.map { _ in .notFound })
        XCTAssertTrue(failures.isEmpty)
        controller.isEnabled = false
        executor.perform(.command(controller, commands[0], nil))
        XCTAssertEqual(results.last, .ignoredDisabled)
        XCTAssertEqual(failures, ["This feature is disabled."])
    }

    func testFailedWorkspaceSlotMoveIsSilentButAttachedWindowIsReported() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        var result = ExternalCommandResult.workspaceStateConflict
        var failures: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.presentCommandFailure = { failures.append($0) }
        environment.performCommand = { _, _ in result }
        let executor = CommandPaletteActionExecutor(
            environment: environment, focusSession: CommandPaletteFocusSession(environment: environment)
        )
        let firstSlot = 1
        let command = HotkeyCommand.workspace(.moveToSlot(firstSlot))
        executor.perform(.command(fixture.controller, command, nil))
        XCTAssertTrue(failures.isEmpty)
        result = .attachedWindow
        executor.perform(.command(fixture.controller, command, nil))
        XCTAssertEqual(failures, ["Attached windows stay floating and follow their parent."])
    }

    func testCommandNoChangeDoesNotPresentFailure() {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        var presentedMessages: [String] = []
        var environment = CommandPaletteEnvironment()
        environment.performCommand = { _, _ in .noChange }
        environment.presentCommandFailure = { presentedMessages.append($0) }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)

        executor.perform(.command(fixture.controller, .openMenuAnywhere, nil))

        XCTAssertTrue(presentedMessages.isEmpty)
    }

    func testClipboardPasteWaitsForExpectedAppAndWindowAndCancelPreventsLatePaste() async {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        let itemID = UUID()
        var frontmostApp: NSRunningApplication?
        var focusedWindowID: CGWindowID?
        var ownWindowKey = true
        var focusedInputPID: pid_t?
        var pasteCount = 0
        var copyCount = 0
        var readyExpectation: XCTestExpectation?
        var environment = CommandPaletteEnvironment()
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = {
            readyExpectation?.fulfill()
            readyExpectation = nil
            return frontmostApp
        }
        environment.focusedWindowID = { _ in focusedWindowID }
        environment.isOwnWindowKey = { ownWindowKey }
        environment.focusedInputProcessIdentifier = { focusedInputPID }
        environment.copyClipboardItem = { _, _ in
            copyCount += 1
            return true
        }
        environment.isAccessibilityTrusted = { true }
        environment.isSecureInputActive = { false }
        environment.isLockScreenActive = { _ in false }
        environment.postPasteShortcut = {
            pasteCount += 1
            return true
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let focusTarget = CommandPaletteFocusTarget(
            app: .init(app: app), focusedWindow: nil, focusedWindowID: 42
        )
        let pasteTarget = CommandPaletteClipboardPasteTarget(focusTarget: focusTarget, expectedWindowId: 42)

        let firstReady = expectation(description: "First paste is waiting for focus")
        readyExpectation = firstReady
        executor.perform(.pasteClipboard(fixture.controller, itemID, pasteTarget, false))
        await fulfillment(of: [firstReady], timeout: failureBound)
        XCTAssertEqual(copyCount, 1)
        XCTAssertEqual(pasteCount, 0)

        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 0)
        focusedWindowID = 42
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 0)
        ownWindowKey = false
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 0)
        focusedInputPID = app.processIdentifier
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 1)

        frontmostApp = nil
        focusedWindowID = nil
        ownWindowKey = true
        focusedInputPID = nil
        let secondReady = expectation(description: "Second paste is waiting for focus")
        readyExpectation = secondReady
        executor.perform(.pasteClipboard(fixture.controller, itemID, pasteTarget, false))
        await fulfillment(of: [secondReady], timeout: failureBound)
        XCTAssertEqual(copyCount, 2)
        executor.cancelPendingCommand()
        frontmostApp = app
        focusedWindowID = 42
        executor.applicationActivated(pid: app.processIdentifier)
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 1)
    }

    func testPasteWithoutWindowTargetCopiesWithoutSendingShortcut() async {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let app = NSRunningApplication.current
        let copied = expectation(description: "Clipboard item copied")
        var pasteCount = 0
        var environment = CommandPaletteEnvironment()
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = { app }
        environment.copyClipboardItem = { _, _ in
            copied.fulfill()
            return true
        }
        environment.isAccessibilityTrusted = { true }
        environment.isSecureInputActive = { false }
        environment.isLockScreenActive = { _ in false }
        environment.postPasteShortcut = {
            pasteCount += 1
            return true
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        executor.perform(.pasteClipboard(fixture.controller, UUID(), nil, false))
        await fulfillment(of: [copied], timeout: failureBound)
        XCTAssertEqual(pasteCount, 0)
        executor.focusedWindowChanged(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 0)
    }

    func testSecureInputBlocksClipboardPasteAfterCopy() async {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let copied = expectation(description: "Clipboard item copied before secure input check")
        let awaitingFocus = expectation(description: "Paste waits for target focus")
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var readyExpectation: XCTestExpectation? = awaitingFocus
        var secureInputChecks = 0
        var pasteCount = 0
        var environment = CommandPaletteEnvironment()
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = {
            readyExpectation?.fulfill()
            readyExpectation = nil
            return frontmostApp
        }
        environment.focusedWindowID = { _ in 42 }
        environment.isOwnWindowKey = { false }
        environment.focusedInputProcessIdentifier = { app.processIdentifier }
        environment.copyClipboardItem = { _, _ in
            copied.fulfill()
            return true
        }
        environment.isSecureInputActive = {
            secureInputChecks += 1
            return secureInputChecks > 1
        }
        environment.isAccessibilityTrusted = { true }
        environment.isLockScreenActive = { _ in false }
        environment.postPasteShortcut = {
            pasteCount += 1
            return true
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let focusTarget = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: 42)
        let pasteTarget = CommandPaletteClipboardPasteTarget(focusTarget: focusTarget, expectedWindowId: 42)

        executor.perform(.pasteClipboard(fixture.controller, UUID(), pasteTarget, false))
        await fulfillment(of: [copied, awaitingFocus], timeout: failureBound)
        XCTAssertEqual(secureInputChecks, 1)
        XCTAssertEqual(pasteCount, 0)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(secureInputChecks, 2)
        XCTAssertEqual(pasteCount, 0)
    }

    func testClipboardPasteIgnoresSecureInputWhenItsPauseIsOff() async {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        fixture.controller.settings.pausePalettePasteDuringSecureInput = false
        let copied = expectation(description: "Clipboard item copied")
        let awaitingFocus = expectation(description: "Paste waits for target focus")
        let app = NSRunningApplication.current
        var frontmostApp: NSRunningApplication?
        var readyExpectation: XCTestExpectation? = awaitingFocus
        var pasteCount = 0
        var environment = CommandPaletteEnvironment()
        environment.runningApplication = { pid in pid == app.processIdentifier ? app : nil }
        environment.frontmostApplication = {
            readyExpectation?.fulfill()
            readyExpectation = nil
            return frontmostApp
        }
        environment.focusedWindowID = { _ in 42 }
        environment.isOwnWindowKey = { false }
        environment.focusedInputProcessIdentifier = { app.processIdentifier }
        environment.copyClipboardItem = { _, _ in
            copied.fulfill()
            return true
        }
        environment.isSecureInputActive = { true }
        environment.isAccessibilityTrusted = { true }
        environment.isLockScreenActive = { _ in false }
        environment.postPasteShortcut = {
            pasteCount += 1
            return true
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)
        let focusTarget = CommandPaletteFocusTarget(app: .init(app: app), focusedWindow: nil, focusedWindowID: 42)
        let pasteTarget = CommandPaletteClipboardPasteTarget(focusTarget: focusTarget, expectedWindowId: 42)

        executor.perform(.pasteClipboard(fixture.controller, UUID(), pasteTarget, false))
        await fulfillment(of: [copied, awaitingFocus], timeout: failureBound)
        XCTAssertEqual(pasteCount, 0)
        frontmostApp = app
        executor.applicationActivated(pid: app.processIdentifier)
        XCTAssertEqual(pasteCount, 1)
    }

    func testPasteWithoutFormattingUsesPlainTextCopy() async {
        let fixture = CommandPaletteFocusFixture()
        defer { fixture.cleanup() }
        let plainCopied = expectation(description: "Plain text representation copied")
        var environment = CommandPaletteEnvironment()
        environment.copyClipboardItem = { _, _ in
            XCTFail("Formatted copy must not run")
            return false
        }
        environment.copyClipboardItemPlainText = { _, _ in
            plainCopied.fulfill()
            return true
        }
        let focusSession = CommandPaletteFocusSession(environment: environment)
        let executor = CommandPaletteActionExecutor(environment: environment, focusSession: focusSession)

        executor.perform(.pasteClipboard(fixture.controller, UUID(), nil, true))
        await fulfillment(of: [plainCopied], timeout: failureBound)
    }

    private func showAndWaitForEditing(_ fixture: CommandPaletteFocusFixture) async throws -> NSPanel {
        let panel = try fixture.show()
        await waitForSearchEditing(panel)
        return panel
    }

    private func waitForSearchEditing(_ panel: NSPanel) async {
        let editing = expectation(description: "Search becomes the first responder")
        let observation = panel.publisher(for: \.firstResponder, options: [.initial, .new])
            .first { $0 is NSTextView }
            .sink { _ in editing.fulfill() }
        await fulfillment(of: [editing], timeout: failureBound)
        observation.cancel()
    }

    private func sendKey(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = [],
        to panel: NSPanel
    ) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
        NSApp.sendEvent(event)
    }
}

@MainActor
final class CommandPaletteFocusFixture {
    let root = TestTemporaryDirectory.makeProcessScoped(prefix: "PomniPaletteFocusTests")
    let controller: WMController
    let palette: CommandPaletteController
    let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
    private(set) var panel: NSPanel?

    init(
        initialMode: CommandPaletteMode = .windows,
        animationsEnabled: Bool = false,
        configureEnvironment: ((inout CommandPaletteEnvironment) -> Void)? = nil
    ) {
        _ = NSApplication.shared
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config"),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(directory: root.appendingPathComponent("state"), deferSaves: false),
            autosaveEnabled: false
        )
        settings.commandPaletteLastMode = initialMode
        controller = WMController(
            settings: settings,
            clipboardHistoryDirectory: root.appendingPathComponent("clipboard"),
            diagnosticsDirectory: root.appendingPathComponent("diagnostics"),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        var environment = CommandPaletteEnvironment()
        environment.presentationShortcuts = { controller in
            PresentationShortcuts(bindings: controller.settings.hotkeyBindings)
        }
        environment.frontmostApplication = { nil }
        environment.runningApplication = { _ in nil }
        environment.isClipboardHistoryEnabled = { _ in true }
        environment.clipboardItems = { _ in
            ["Alpha", "Beta"].map { title in
                ClipboardPaletteItem(
                    id: UUID(),
                    title: title,
                    subtitle: "",
                    kind: .text,
                    sourceBundleIdentifier: nil,
                    lastCopiedAt: Date(timeIntervalSince1970: 0),
                    numberOfCopies: 1,
                    byteCount: title.utf8.count
                )
            }
        }
        configureEnvironment?(&environment)
        palette = CommandPaletteController(
            motionPolicy: MotionPolicy(animationsEnabled: animationsEnabled),
            environment: environment,
            ownedWindowRegistry: registry
        )
    }

    func show(mode: CommandPaletteMode? = nil) throws -> NSPanel {
        palette.show(wmController: controller, mode: mode)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === palette } as? NSPanel)
        panel.isReleasedWhenClosed = false
        self.panel = panel
        layout()
        return panel
    }

    func layout() {
        panel?.contentView?.needsLayout = true
        panel?.contentView?.layoutSubtreeIfNeeded()
        panel?.displayIfNeeded()
    }

    func insertText(_ text: String) throws {
        let panel = try XCTUnwrap(panel)
        let editor = try XCTUnwrap(
            panel.firstResponder as? NSTextView,
            "visible=\(palette.isVisible) key=\(panel.isKeyWindow) responder=\(String(describing: panel.firstResponder))"
        )
        XCTAssertTrue(editor.isFieldEditor)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func cleanup() {
        if palette.isVisible {
            palette.toggle(wmController: controller)
        }
        if let panel {
            registry.unregister(panel)
            panel.close()
            panel.contentView = nil
            panel.delegate = nil
        }
    }
}

@MainActor
enum CommandPaletteTestShortcuts {
    static func chord(_ action: PaletteShortcut) throws -> KeyBinding {
        try XCTUnwrap(ActionCatalog.spec(for: .paletteShortcut(action))?.defaultBinding)
    }

    static func modifiers(_ chord: KeyBinding) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(ModifierFlagMask.independentFlags(carbon: chord.modifiers)))
    }

    static func event(_ action: PaletteShortcut, characters: String = "") throws -> NSEvent {
        try event(chord(action), characters: characters)
    }

    static func event(_ chord: KeyBinding, characters: String = "") throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers(chord),
            timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: UInt16(chord.keyCode)
        ))
    }
}
