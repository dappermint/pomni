// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMAutomation
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

@MainActor
final class InactiveDimmingAutomationTests: XCTestCase {
    private let sessionToken = "inactive-dimming-tests"

    private func makeController() -> WMController {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("InactiveDimmingAutomationTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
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
            autosaveEnabled: true
        )
        return WMController(settings: settings)
    }

    private func persisted(_ controller: WMController) throws -> InactiveWindowDimming? {
        try SettingsDocument(Data(contentsOf: controller.settings.settingsFileURL)).export.borders
            .inactiveWindowDimming
    }

    func testCommandsChangeAndSaveTheSettingAndReportUnchangedValues() throws {
        let controller = makeController()
        var expected = InactiveWindowDimming.default
        let range = IPCInactiveDimmingStrength.range
        let steps: [(IPCInactiveDimmingCommand, ExternalCommandResult, (inout InactiveWindowDimming) -> Void)] = [
            (.toggle, .executed, { $0.enabled.toggle() }),
            (.set(enabled: !expected.enabled), .noChange, { _ in }),
            (.setDirection(.light), .executed, { $0.direction = .light }),
            (.setDirection(.light), .noChange, { _ in }),
            (.setStrength(range.upperBound), .executed, { $0.strength = range.upperBound }),
            (.toggle, .executed, { $0.enabled.toggle() }),
            (.set(enabled: expected.enabled), .noChange, { _ in }),
            (.set(enabled: !expected.enabled), .executed, { $0.enabled.toggle() })
        ]
        for (command, result, change) in steps {
            XCTAssertEqual(
                controller.commandHandler.performCommand(.inactiveDimming(command), source: .ipc),
                result,
                "\(command)"
            )
            change(&expected)
            XCTAssertEqual(controller.settings.borders.inactiveWindowDimming, expected, "\(command)")
            if result == .executed { XCTAssertEqual(try persisted(controller), expected, "\(command)") }
        }
    }

    func testCLIWordsBuildTheCommandsAndRejectValuesOutsideTheirRange() throws {
        let range = IPCInactiveDimmingStrength.range
        let accepted: [([String], IPCInactiveDimmingCommand)] = [
            (["toggle-inactive-dimming"], .toggle),
            (["set-inactive-dimming", IPCSwitchState.on.rawValue], .set(enabled: true)),
            (["set-inactive-dimming", IPCSwitchState.off.rawValue], .set(enabled: false)),
            (["set-inactive-dimming", "direction", IPCInactiveDimmingDirection.light.rawValue], .setDirection(.light)),
            (["set-inactive-dimming", "strength", String(range.lowerBound)], .setStrength(range.lowerBound)),
            (["set-inactive-dimming", "strength", String(range.upperBound)], .setStrength(range.upperBound))
        ]
        for (words, command) in accepted {
            XCTAssertEqual(IPCCommandRequest(commandWords: words)?.command, .inactiveDimming(command), "\(words)")
            let parsed = try CLIParser.parse(arguments: ["omniwmctl", "command"] + words)
            XCTAssertEqual(parsed.request.payload, .command(IPCCommandRequest(.inactiveDimming(command))))
        }
        let rejected = [
            ["set-inactive-dimming", "strength", String(range.upperBound.nextUp)],
            ["set-inactive-dimming", "strength", String(range.lowerBound.nextDown)],
            ["set-inactive-dimming", "strength", "nan"],
            ["set-inactive-dimming", "direction", IPCSwitchState.on.rawValue],
            ["set-inactive-dimming", IPCInactiveDimmingDirection.dark.rawValue],
            ["toggle-inactive-dimming", IPCSwitchState.on.rawValue]
        ]
        for words in rejected {
            XCTAssertNil(IPCCommandRequest(commandWords: words), "\(words)")
        }
        XCTAssertThrowsError(
            try IPCCommandRequest(name: .inactiveDimming(.setStrength), argumentValues: [
                .dimmingStrength(range.upperBound.nextUp)
            ])
        )
    }

    func testTheToggleIsAnUnassignedShortcutActionAndAPaletteCommand() throws {
        let controller = makeController()
        let command = HotkeyCommand.inactiveDimming(.toggle)
        XCTAssertEqual(HotkeyCommand(direct: .inactiveDimming(.toggle)), command)
        let spec = try XCTUnwrap(ActionCatalog.spec(for: "toggleInactiveDimming"))
        XCTAssertEqual(spec.command, command)
        XCTAssertEqual(spec.title, "Toggle Dim Inactive Windows")
        XCTAssertEqual(spec.defaultBinding, .unassigned)
        XCTAssertEqual(spec.visibility, .normal)
        XCTAssertEqual(spec.ipcCommandName, .inactiveDimming(.toggle))
        XCTAssertEqual(
            ActionCatalog.defaultHotkeyBindings().first { $0.id == spec.id },
            HotkeyBinding(id: spec.id, command: command, binding: .unassigned)
        )

        let items = CommandPaletteSearch.buildCommandItems(from: controller)
        let item = try XCTUnwrap(items.first { $0.spec.id == spec.id })
        XCTAssertFalse(item.hasShortcut)
        XCTAssertEqual(CommandPaletteSearch.filterCommandItems(items, query: "dim inactive").first?.spec.id, spec.id)
    }

    func testTheQueryReadsTheSettingAndRoundTripsOnTheWireAndInTheCLI() throws {
        let controller = makeController()
        controller.settings.borders.inactiveWindowDimming = InactiveWindowDimming(
            enabled: true, direction: .light, strength: IPCInactiveDimmingStrength.range.upperBound
        )
        let router = IPCQueryRouter(controller: controller, appVersion: nil, sessionToken: sessionToken)
        let result = IPCResult(query: IPCQueryRequest(name: .inactiveDimming), queryRouter: router)
        let expected = IPCInactiveDimmingQueryResult(
            enabled: true, direction: .light, strength: IPCInactiveDimmingStrength.range.upperBound
        )
        XCTAssertEqual(result, IPCResult(inactiveDimming: expected))

        let response = IPCResponse.success(id: "inactive-dimming", kind: .query, result: result)
        let line = try IPCWire.encodeResponseLine(response)
        XCTAssertEqual(try IPCWire.decodeResponse(from: line), response)
        for pretty in [false, true] {
            var reference = try IPCWire.makeEncoder(prettyPrinted: pretty).encode(response)
            reference.append(0x0A)
            XCTAssertEqual(try IPCWire.encodeResponseLine(response, prettyPrinted: pretty), reference)
        }

        let parsed = try CLIParser.parse(arguments: ["omniwmctl", "query", "inactive-dimming"])
        XCTAssertEqual(parsed.request.payload, .query(IPCQueryRequest(name: .inactiveDimming)))
        XCTAssertNotNil(IPCAutomationManifest.queryDescriptor(for: .inactiveDimming))
        XCTAssertTrue(CLICompletionSelector.suggestions(words: ["omniwmctl", "query", ""]).contains("inactive-dimming"))
        let output = try CLIRenderer.responseOutput(response, format: .tsv)
        XCTAssertEqual(
            try XCTUnwrap(String(data: output.data, encoding: .utf8)).trimmingCharacters(in: .newlines)
                .components(separatedBy: "\n"),
            ["ENABLED\tDIRECTION\tSTRENGTH", "true\tlight\t\(expected.strength)"]
        )
    }
}
