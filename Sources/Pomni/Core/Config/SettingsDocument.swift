// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import Yams

struct SettingsFileError: LocalizedError {
    var line: Int?
    let message: String
    var errorDescription: String? {
        line.map { "\(SettingsFilePersistence.fileName):\($0): \(message)" } ?? message
    }
}

struct SettingsDocument {
    static let header = "# Pomni settings. Keys left out use their defaults.\n"

    let value: SettingsValue
    let export: SettingsExport
    private let inherited: SettingsValue?

    init(_ data: Data, inherited: SettingsValue? = nil) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw SettingsFileError(message: "\(SettingsFilePersistence.fileName) is not UTF-8 text.")
        }
        var lines: [[String]: Int] = [:]
        let root: Node?
        do { root = try Yams.compose(yaml: text) } catch {
            throw SettingsFileError(message: "\(SettingsFilePersistence.fileName): \(error)")
        }
        let value = try root.map { try SettingsValue(yaml: $0, lines: &lines) } ?? .record([:])
        try self.init(value, lines: lines, inherited: inherited)
    }

    init(_ value: SettingsValue, lines: [[String]: Int] = [:], inherited: SettingsValue? = nil) throws {
        self.value = value
        self.inherited = inherited
        export = try Self.decode(Self.overlay(value, on: inherited), lines: lines)
    }

    // A local sequence replaces the whole sequence. Only mapping keys are merged.
    private static func overlay(_ value: SettingsValue, on base: SettingsValue?) -> SettingsValue {
        guard case let .record(local) = value, case let .record(defaults)? = base else { return value }
        return .record(defaults.merging(local) { overlay($1, on: $0) })
    }

    struct KeySources {
        var local: [String] = []
        var inherited: [String] = []
    }

    // Inspect only the keys from accepted files. Lists and explicit nulls replace their inherited value.
    var keySources: KeySources {
        var sources = KeySources()
        func collect(_ merged: SettingsValue, local: SettingsValue?, path: String) {
            if case let .record(fields) = merged {
                for key in fields.keys.sorted() where !(path.isEmpty && key == "appTheming") {
                    guard let field = fields[key] else { continue }
                    collect(field, local: local?[key], path: path.isEmpty ? key : "\(path).\(key)")
                }
            } else if local != nil {
                sources.local.append(path)
            } else {
                sources.inherited.append(path)
            }
        }
        collect(Self.overlay(value, on: inherited), local: value, path: "")
        return sources
    }

    var data: Data {
        get throws {
            let body = try Yams.serialize(node: value.yaml, indent: 2, width: -1, allowUnicode: true)
            return Data((Self.header + body).utf8)
        }
    }

    func updating(from old: SettingsExport, to new: SettingsExport) throws -> SettingsDocument {
        let local = try Self.patch(value, from: .fields(of: old), to: .fields(of: new), inherited: inherited)
        return try SettingsDocument(local, inherited: inherited)
    }

    private static func patch(
        _ file: SettingsValue?, from old: SettingsValue?, to new: SettingsValue, inherited: SettingsValue?
    ) -> SettingsValue {
        guard case let .record(newFields) = new, case let .record(oldFields)? = old else { return new }
        var fields: [String: SettingsValue] = if case let .record(existing)? = file { existing } else { [:] }
        for (key, value) in newFields where oldFields[key] != value {
            fields[key] = patch(fields[key], from: oldFields[key], to: value, inherited: inherited?[key])
        }
        for key in oldFields.keys where newFields[key] == nil {
            fields[key] = inherited?[key] == nil ? nil : .null
        }
        return .record(fields)
    }

    static func decode(_ tree: SettingsValue, lines: [[String]: Int] = [:]) throws -> SettingsExport {
        do {
            return try decodeExport(tree)
        } catch {
            var path = SettingsFileError.codingPath(of: error).map(\.stringValue)
            while !path.isEmpty, lines[path] == nil { path.removeLast() }
            throw SettingsFileError(line: lines[path], message: SettingsFileError.diagnosticDescription(for: error))
        }
    }

    private static let defaultFields = Result { try SettingsValue.fields(of: .defaults()) }

    static func decodeExport(
        _ tree: SettingsValue, reportUnknown: (([any CodingKey]) -> Void)? = nil
    ) throws -> SettingsExport {
        let active = HyperKeyModifiers(carbonMask: KeySymbolMapper.hyperModifiers) ?? .default
        defer { KeySymbolMapper.setHyperKeyModifiers(active) }
        let defaults = try defaultFields.get()
        return try SettingsFileModel(from: SettingsDecoder(
            value: tree, defaults: defaults, reportUnknown: reportUnknown
        )).toSettingsExport()
    }
}

extension SettingsFileError {
    static func codingPath(of error: Error) -> [any CodingKey] {
        switch error {
        case let DecodingError.keyNotFound(key, context): context.codingPath + [key]
        case let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context),
             let DecodingError.dataCorrupted(context): context.codingPath
        default: []
        }
    }

    static func diagnosticDescription(
        for error: Error, root: String = SettingsFilePersistence.fileName,
        displayPath: (([any CodingKey]) -> String)? = nil
    ) -> String {
        let message: String
        switch error {
        case let DecodingError.keyNotFound(_, context),
             let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context),
             let DecodingError.dataCorrupted(context):
            message = context.debugDescription
        default:
            return error.localizedDescription
        }
        let path = codingPath(of: error)
        let location = path.isEmpty ? root : (displayPath?(path) ?? diagnosticPath(path, root: root))
        return "\(location): \(message)"
    }

    private static func diagnosticPath(_ codingPath: [CodingKey], root: String) -> String {
        var result = ""
        for key in codingPath {
            if let index = key.intValue {
                result += "[\(index)]"
            } else {
                result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
            }
        }
        return result.isEmpty ? root : result
    }
}
