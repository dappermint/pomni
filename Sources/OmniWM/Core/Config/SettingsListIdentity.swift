// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CryptoKit
import Foundation

enum SettingsListIdentity {
    static func sourceRows(path: [String], rows: [SettingsValue]) -> [SettingsValue] {
        let namespace: UInt8
        switch path {
        case ["appRules"]: namespace = 1
        case ["launcher", "entries"]: namespace = 2
        case ["appTheming", "custom"]: namespace = 3
        default: return rows
        }
        guard rows.contains(where: { $0["id"] == nil }) else { return rows }
        var occupied = Set(rows.compactMap { row -> UUID? in
            guard case let .string(text) = row["id"] else { return nil }
            return UUID(uuidString: text)
        })
        var occurrences: [SettingsValue: Int] = [:]
        return rows.map { row in
            guard case var .record(fields) = row, fields["id"] == nil else { return row }
            var occurrence = occurrences[row, default: 0]
            var id: UUID
            repeat {
                id = implicitID(namespace: namespace, row: row, occurrence: occurrence)
                occurrence += 1
            } while !occupied.insert(id).inserted
            occurrences[row] = occurrence
            fields["id"] = .string(id.uuidString)
            return .record(fields)
        }
    }

    private static func implicitID(namespace: UInt8, row: SettingsValue, occurrence: Int) -> UUID {
        let digest = SHA256.hash(data: Data("\(occurrence):\(row.text)".utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (
            namespace, bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
            bytes[6] & 0x0F | 0x80, bytes[7], bytes[8] & 0x3F | 0x80, bytes[9], bytes[10],
            bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
