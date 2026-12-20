// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

enum SettingsYAMLFixture {
    static func initialSource(_ export: SettingsExport = .defaults()) throws -> Data {
        try SettingsDocument(.fields(of: export)).data
    }

    static func fields(_ export: SettingsExport = .defaults()) throws -> [String: SettingsValue] {
        try record(SettingsValue.fields(of: export))
    }

    static func fields(in data: Data) throws -> [String: SettingsValue] {
        try record(SettingsDocument(data).value)
    }

    private static func record(_ value: SettingsValue) throws -> [String: SettingsValue] {
        guard case let .record(fields) = value else { throw SettingsFileError(message: "Expected a settings record") }
        return fields
    }

    static func source(_ fields: [String: SettingsValue]) -> Data {
        Data(SettingsValue.record(fields).text.utf8)
    }

    static func editing(_ source: Data, to desired: SettingsExport) throws -> Data {
        let document = try SettingsDocument(source)
        return try document.updating(from: document.export, to: desired).data
    }

    static func assertRequiredFields(
        _ keys: [String],
        in section: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let components = section.split(separator: ".").map(String.init)
        let defaults = try SettingsValue.fields(of: .defaults())
        let original = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        defer { KeySymbolMapper.setHyperKeyModifiers(original) }
        for key in keys {
            var values = defaults
            values.set(nil, at: (components + [key])[...])
            XCTAssertThrowsError(
                try SettingsFileModel(from: SettingsDecoder(value: values)),
                key,
                file: file,
                line: line
            ) { error in
                guard case let DecodingError.keyNotFound(missing, context) = error else {
                    return XCTFail(String(describing: error), file: file, line: line)
                }
                XCTAssertEqual(missing.stringValue, key, file: file, line: line)
                XCTAssertEqual(context.codingPath.map(\.stringValue), components, file: file, line: line)
            }
            XCTAssertEqual(
                try SettingsDocument.decode(values),
                .defaults(),
                key,
                file: file,
                line: line
            )
        }
    }

    static func number(_ value: Double) -> SettingsValue {
        Int64(exactly: value).map(SettingsValue.integer) ?? .number(value)
    }

    static func decode(_ data: Data) throws -> SettingsExport {
        try SettingsDocument(data).export
    }
}

extension SettingsValue {
    mutating func set(_ value: SettingsValue?, at path: ArraySlice<String>) {
        guard let first = path.first else { return XCTFail("Expected a field path") }
        switch self {
        case var .record(fields):
            if path.count == 1 {
                fields[first] = value
            } else if var child = fields[first] {
                child.set(value, at: path.dropFirst())
                fields[first] = child
            } else {
                return XCTFail("Missing field \(first)")
            }
            self = .record(fields)
        case var .list(rows):
            guard let index = Int(first), rows.indices.contains(index) else {
                return XCTFail("Invalid row \(first)")
            }
            rows[index].set(value, at: path.dropFirst())
            self = .list(rows)
        default:
            XCTFail("Cannot edit a field on a scalar")
        }
    }
}
