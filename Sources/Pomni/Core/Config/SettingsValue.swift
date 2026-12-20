// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Yams

enum SettingsValue: Hashable, Codable, Sendable {
    case record([String: Self])
    case list([Self])
    case string(String)
    case integer(Int64)
    case number(Double)
    case boolean(Bool)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let fields = try? value.decode([String: Self].self) { self = .record(fields) }
        else if let rows = try? value.decode([Self].self) { self = .list(rows) }
        else if let bool = try? value.decode(Bool.self) { self = .boolean(bool) }
        else if let text = try? value.decode(String.self) { self = .string(text) }
        else if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else { self = try .number(value.decode(Double.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .record(fields): try container.encode(fields)
        case let .list(rows): try container.encode(rows)
        case let .string(text): try container.encode(text)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .boolean(value): try container.encode(value)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.record(left), .record(right)): left == right
        case let (.list(left), .list(right)): left == right
        case let (.string(left), .string(right)): left == right
        case let (.integer(left), .integer(right)): left == right
        case let (.number(left), .number(right)): left == right || left.bitPattern == right.bitPattern
        case let (.boolean(left), .boolean(right)): left == right
        default: false
        }
    }

    subscript(key: String) -> Self? {
        guard case let .record(values) = self else { return nil }
        return values[key]
    }

    static func fields(of export: SettingsExport) throws -> Self {
        let active = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        KeySymbolMapper.setHyperKeyModifiers(export.hyperKeyModifiers)
        defer { KeySymbolMapper.setHyperKeyModifiers(active) }
        return try encoding(SettingsFileModel(export: export))
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: ".inf", negativeInfinity: "-.inf", nan: ".nan"
        )
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}

extension SettingsValue {
    init(yaml node: Node, at path: [String] = [], lines: inout [[String]: Int]) throws {
        guard path.count < 64, lines.count < 100_000 else {
            throw SettingsFileError(
                line: node.mark?.line,
                message: "Settings are nested too deeply or contain too many entries."
            )
        }
        if let mark = node.mark { lines[path] = mark.line }
        switch node {
        case let .mapping(mapping):
            var fields: [String: Self] = [:]
            var seen = Set<String>()
            for (key, value) in mapping {
                guard let name = key.string, key.scalar != nil else {
                    throw SettingsFileError(line: key.mark?.line, message: "Setting names must be plain text.")
                }
                guard seen.insert(name).inserted else {
                    throw SettingsFileError(line: key.mark?.line, message: "\(name) is set twice.")
                }
                fields[name] = value.tag == Tag(.null) ? .null : try Self(yaml: value, at: path + [name], lines: &lines)
            }
            self = .record(fields)
        case let .sequence(sequence):
            self = try .list(sequence.enumerated().map { index, element in
                try Self(yaml: element, at: path + [String(index)], lines: &lines)
            })
        case .scalar:
            try self.init(scalar: node, path: path)
        case .alias:
            throw SettingsFileError(line: node.mark?.line, message: "Unresolved alias.")
        }
    }

    private init(scalar node: Node, path: [String]) throws {
        let tag = node.tag
        if tag == Tag(.bool), let value = node.bool { self = .boolean(value) }
        else if tag == Tag(.int), let value = node.int { self = .integer(Int64(value)) }
        else if tag == Tag(.float), let value = node.float {
            guard value.isFinite else {
                throw SettingsFileError(
                    line: node.mark?.line,
                    message: "\(path.joined(separator: ".")): numbers must be finite."
                )
            }
            self = .number(value)
        } else if tag == Tag(.null) {
            throw SettingsFileError(line: node.mark?.line, message: "Lists cannot contain empty values.")
        } else { self = .string(node.string ?? "") }
    }

    var yaml: Node {
        switch self {
        case let .record(fields):
            return Node(fields.sorted { $0.key < $1.key }.map { (Node($0.key), $0.value.yaml) })
        case .null: return Node("null")
        case let .list(rows): return Node(rows.map(\.yaml))
        case let .boolean(value): return Node(value ? "true" : "false")
        case let .integer(value): return Node(String(value))
        case let .number(value):
            if value.isNaN { return Node(".nan") }
            if value.isInfinite { return Node(value < 0 ? "-.inf" : ".inf") }
            return Node(String(value))
        case let .string(text):
            let plain = Node(text)
            return plain.tag == Tag(.str) ? plain : Node(text, Tag(.str), .doubleQuoted)
        }
    }
}

extension SettingsValue {
    static func encoding(_ value: some Encodable) throws -> Self {
        try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    func decode<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try Value(from: SettingsDecoder(value: self, validatesSettings: false))
    }
}
