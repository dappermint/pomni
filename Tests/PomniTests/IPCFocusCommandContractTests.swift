// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import PomniAutomation
import PomniIPC
import XCTest

final class IPCFocusCommandContractTests: XCTestCase {
    func testEveryFocusCommandMatchesTheExistingNameConstructionAndWireContract() throws {
        XCTAssertEqual(Self.fixtures.map(\.command.name), IPCFocusCommandName.allCases)
        for fixture in Self.fixtures {
            try assertConstructionAndRoundTrip(fixture)
        }
    }

    func testFocusPayloadValuesPreserveDirectionsAndUnconstrainedIntegerRange() throws {
        for direction: IPCDirection in [.left, .right, .up, .down] {
            try assertConstructionAndRoundTrip(.init(
                command: .spatial(direction: direction), arguments: [.direction(direction)]
            ))
        }
        for value in [Int.min, -1, 0, 1, Int.max] {
            try assertConstructionAndRoundTrip(.init(
                command: .column(columnIndex: value),
                arguments: [.integer(value)]
            ))
            try assertConstructionAndRoundTrip(.init(
                command: .windowInColumn(windowIndex: value), arguments: [.integer(value)]
            ))
        }
    }

    private func assertConstructionAndRoundTrip(
        _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let command = try IPCFocusCommand(name: fixture.command.name, arguments: .init(values: fixture.arguments))
        let request = try IPCCommandRequest(name: .focus(fixture.command.name), argumentValues: fixture.arguments)
        XCTAssertEqual(command, fixture.command, file: file, line: line)
        XCTAssertEqual(request.command, .focus(fixture.command), file: file, line: line)
        XCTAssertEqual(request.name.rawValue, command.name.rawValue, file: file, line: line)
        let data = try JSONEncoder().encode(request)
        if fixture.arguments.isEmpty {
            let omitted = Data(#"{"name":"\#(fixture.command.name.rawValue)"}"#.utf8)
            XCTAssertEqual(data, omitted, command.name.rawValue, file: file, line: line)
        }
        XCTAssertEqual(try JSONDecoder().decode(IPCCommandRequest.self, from: data), request, file: file, line: line)
    }

    func testArgumentFreeFocusCommandsRejectCLIArguments() {
        for fixture in Self.fixtures where fixture.arguments.isEmpty {
            for arguments: [IPCCommandArgumentValue] in [[.integer(1)], [.direction(.left), .integer(2)]] {
                XCTAssertThrowsError(try IPCFocusCommand(
                    name: fixture.command.name,
                    arguments: .init(values: arguments)
                )) {
                    XCTAssertEqual($0 as? IPCCommandRequestConstructionError, .invalidArgumentCount)
                }
            }
        }
    }

    func testPayloadFocusCommandsPreserveCLIArgumentCountAndTypeFailures() {
        for fixture in Self.fixtures where !fixture.arguments.isEmpty {
            let wrongType: IPCCommandArgumentValue = fixture.command.name == .spatial ? .integer(1) : .direction(.left)
            for arguments in [[], fixture.arguments + fixture.arguments, [wrongType]] {
                XCTAssertThrowsError(try IPCFocusCommand(
                    name: fixture.command.name,
                    arguments: .init(values: arguments)
                )) {
                    XCTAssertEqual($0 as? IPCCommandRequestConstructionError, .invalidArgumentType)
                }
            }
            XCTAssertThrowsError(try IPCCommandRequest(
                name: .focus(fixture.command.name), argumentValues: fixture.arguments + fixture.arguments
            )) {
                XCTAssertEqual($0 as? IPCCommandRequestConstructionError, .invalidArgumentType)
            }
        }
    }

    func testPayloadFocusCommandsPreserveDecodingErrorKindsSubjectsAndPaths() throws {
        let payloadFields: [(IPCFocusCommandName, String, String)] = [
            (.spatial, "direction", "String"),
            (.windowInColumn, "windowIndex", "Int"),
            (.column, "columnIndex", "Int")
        ]
        for (name, field, valueType) in payloadFields {
            let cases: [(String, String, String?, [String])] = [
                ("[]", "typeMismatch", "Dictionary<String, Any>", ["arguments"]),
                (#"{"\#(field)":null}"#, "valueNotFound", valueType, ["arguments", field]),
                (#"{"\#(field)":false}"#, "typeMismatch", valueType, ["arguments", field]),
                (
                    #"{"\#(field)":"unknown"}"#,
                    name == .spatial ? "dataCorrupted" : "typeMismatch",
                    name == .spatial ? nil : "Int",
                    ["arguments", field]
                )
            ]
            for (arguments, kind, subject, path) in cases {
                let json = #"{"name":"\#(name.rawValue)","arguments":\#(arguments)}"#
                try IPCCommandAssertions.assertFailure(json, kind: kind, subject: subject, path: path)
            }
        }
    }

    private struct Fixture {
        let command: IPCFocusCommand
        var arguments: [IPCCommandArgumentValue] = []
    }

    private static let fixtures = [
        Fixture(
            command: .spatial(direction: .left),
            arguments: [.direction(.left)]
        ),
        Fixture(command: .previous),
        Fixture(command: .downOrLeft),
        Fixture(command: .upOrRight),
        Fixture(
            command: .windowInColumn(windowIndex: 2),
            arguments: [.integer(2)]
        ),
        Fixture(command: .windowTop),
        Fixture(command: .windowBottom),
        Fixture(command: .windowDownOrTop),
        Fixture(command: .windowUpOrBottom),
        Fixture(command: .windowOrWorkspaceDown),
        Fixture(command: .windowOrWorkspaceUp),
        Fixture(
            command: .column(columnIndex: 2),
            arguments: [.integer(2)]
        ),
        Fixture(command: .columnFirst),
        Fixture(command: .columnLast),
        Fixture(command: .centerVisibleColumns),
        Fixture(command: .alignColumnLeft),
        Fixture(command: .alignColumnCenter),
        Fixture(command: .alignColumnRight)
    ]
}
