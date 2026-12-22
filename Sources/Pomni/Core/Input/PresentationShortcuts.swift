// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon

struct PresentationShortcuts: Equatable {
    private enum Context: Hashable {
        case overview

        static let all: [Self] = [.overview]

        func accepts(_ command: HotkeyCommand) -> Bool {
            if case .overviewShortcut = command { return true }
            return false
        }
    }

    static let defaults = Self(bindings: HotkeyBindingRegistry.defaults())

    private let byCommand: [HotkeyCommand: [KeyBinding]]
    private let maps: [Context: [KeyBinding: HotkeyCommand]]
    private let labels: [HotkeyCommand: String]
    private let ambiguousCommands: Set<HotkeyCommand>
    private let overviewToggleChords: [KeyBinding]
    let overviewChords: [KeyBinding]

    init(
        bindings: [HotkeyBinding],
        layout: [UInt16: UInt16] = [:],
        overviewToggleChords: [KeyBinding] = []
    ) {
        let layout = layout.mapValues(KeyboardLayoutKeyCode.lowercased)
        let rows = bindings.compactMap { row -> (HotkeyCommand, [KeyBinding])? in
            guard row.command.isPresentationLocal else { return nil }
            return (row.command, Self.resolvedChords(for: row, layout: layout))
        }
        byCommand = Dictionary(rows, uniquingKeysWith: { first, _ in first })
        self.overviewToggleChords = overviewToggleChords
        let defaultCommands = Set(bindings.lazy.filter { $0.binding == .presentationDefault }.map(\.command))

        var maps: [Context: [KeyBinding: HotkeyCommand]] = [:]
        var ambiguousCommands: Set<HotkeyCommand> = []
        var overview: Set<KeyBinding> = []
        for context in Context.all {
            let map = Self.activeMap(
                for: context, rows: rows,
                overviewToggleChords: overviewToggleChords, ambiguousCommands: &ambiguousCommands
            )
            maps[context] = map
            overview.formUnion(map.keys)
        }
        self.maps = maps
        self.ambiguousCommands = ambiguousCommands
        var configuredLabels: [HotkeyCommand: String] = [:]
        for (command, chords) in rows {
            let letter = defaultCommands.contains(command) ? Self.layoutLetter(for: command) : nil
            if let first = chords.first {
                configuredLabels[command] = Self.label(for: first, letter: letter)
            }
        }
        labels = configuredLabels
        overviewChords = rows.flatMap(\.1).filter { overview.remove($0) != nil }
    }

    private static func activeMap(
        for context: Context, rows: [(HotkeyCommand, [KeyBinding])],
        overviewToggleChords: [KeyBinding], ambiguousCommands: inout Set<HotkeyCommand>
    ) -> [KeyBinding: HotkeyCommand] {
        var map: [KeyBinding: HotkeyCommand] = [:]
        var ambiguous: Set<KeyBinding> = []
        for (command, chords) in rows where context.accepts(command) {
            for chord in chords {
                if context == .overview, overviewToggleChords.contains(where: chord.conflicts(with:)) { continue }
                if let other = map.updateValue(command, forKey: chord), other != command {
                    ambiguous.insert(chord)
                    ambiguousCommands.insert(other)
                    ambiguousCommands.insert(command)
                }
            }
        }
        for chord in ambiguous { map.removeValue(forKey: chord) }
        return map
    }

    func overviewAction(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> OverviewShortcut? {
        let chord = Self.eventChord(keyCode: keyCode, modifiers: modifiers)
        guard case let .overviewShortcut(action)? = maps[.overview]?[chord]
        else { return nil }
        return action
    }

    private static func eventChord(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyBinding {
        let mask = ModifierFlagMask.carbonModifiers(independent: UInt64(modifiers.rawValue))
        return KeyBinding(keyCode: UInt32(keyCode), modifiers: mask)
    }
}

extension PresentationShortcuts {
    func label(for command: HotkeyCommand) -> String {
        labels[command] ?? ""
    }

    private static func label(for chord: KeyBinding, letter: Unicode.Scalar?) -> String {
        guard let letter, ![UInt32(kVK_Return), UInt32(kVK_ANSI_KeypadEnter)].contains(chord.keyCode)
        else { return chord.displayString }
        return KeySymbolMapper.modifierSymbols(chord.modifiers) + String(letter).uppercased()
    }

    func chords(for command: HotkeyCommand) -> [KeyBinding] {
        byCommand[command] ?? []
    }

    static func overlappingLocals(
        for trigger: HotkeyTrigger, command: HotkeyCommand, in bindings: [HotkeyBinding],
        layout: [UInt16: UInt16]? = nil
    ) -> [HotkeyBinding] {
        guard let chord = trigger.chordBinding else { return [] }
        let keys = (layout ?? KeyboardLayoutKeyCode.charactersByKeyCode()).mapValues(KeyboardLayoutKeyCode.lowercased)
        return bindings.filter { row in
            row.command != command && row.command.isPresentationLocal
                && Context.all.contains { $0.accepts(command) && $0.accepts(row.command) }
                && resolvedChords(for: row, layout: keys).contains(where: chord.conflicts(with:))
        }
    }

    func notes(for binding: HotkeyBinding, globalBindings: [HotkeyBinding]) -> [String] {
        let command = binding.command
        guard command.isPresentationLocal else {
            guard let chord = binding.binding.chordBinding else { return [] }
            var notes: [String] = []
            if overviewChords.contains(where: chord.conflicts(with:)) {
                notes.append("Overview uses this shortcut while it is open.")
            }
            return notes
        }

        let assigned = chords(for: command)
        var notes: [String] = []
        if case .overviewShortcut = command,
           assigned.contains(where: { chord in overviewToggleChords.contains(where: chord.conflicts(with:)) })
        {
            notes.append("The Overview toggle takes priority over this shortcut.")
        }
        if ambiguousCommands.contains(command) {
            notes
                .append(
                    "Another shortcut in this view uses the same key. The shared key is inactive where both actions are available."
                )
        }
        let active = assigned.filter { chord in Context.all.contains { maps[$0]?[chord] == command } }
        if globalBindings.contains(where: { row in
            active.contains { chord in row.binding.chordBinding?.conflicts(with: chord) == true }
        }) {
            notes
                .append(
                    "This shortcut takes priority over the matching global shortcut while this view is open."
                )
        }
        return notes
    }

    static func isValidLocalTrigger(_ trigger: HotkeyTrigger, for command: HotkeyCommand) -> Bool {
        switch trigger {
        case .presentationDefault,
             .unassigned: return true
        case .mouseButton: return false
        case let .chord(chord):
            guard chord.sidedModifiers.isEmpty, chord.keyCode != UInt32(kVK_Escape) else { return false }
            if chord.modifiers != 0 || KeySymbolMapper.isFunctionKey(chord.keyCode) { return true }
            switch Int(chord.keyCode) {
            case kVK_Tab,
                 kVK_Home,
                 kVK_End,
                 kVK_PageUp,
                 kVK_PageDown:
                return true
            default: return false
            }
        }
    }

    private static func resolvedChords(for row: HotkeyBinding, layout: [UInt16: UInt16]) -> [KeyBinding] {
        guard row.binding == .presentationDefault else {
            guard let chord = row.binding.chordBinding, isValidLocalTrigger(row.binding, for: row.command)
            else { return [] }
            return [chord]
        }
        guard let spec = ActionCatalog.spec(for: row.command) else { return [] }
        let primary = spec.defaultBinding
        let fallback = UInt16(primary.keyCode)
        var keyCodes = [fallback]
        if let letter = layoutLetter(for: row.command) {
            keyCodes = letterKeyCodes(letter, fallback: fallback, layout: layout)
        }
        return keyCodes.map { KeyBinding(keyCode: UInt32($0), modifiers: primary.modifiers) }
    }

    private static func layoutLetter(for command: HotkeyCommand) -> Unicode.Scalar? {
        if case .overviewShortcut(.closeSelection) = command { return "w" }
        return nil
    }

    private static func letterKeyCodes(
        _ letter: Unicode.Scalar, fallback: UInt16, layout: [UInt16: UInt16]
    ) -> [UInt16] {
        let character = KeyboardLayoutKeyCode.letter(letter)
        var matches = layout.keys.filter { layout[$0] == character }.sorted()
        if layout[fallback].map({ $0 > 127 }) ?? true { matches.append(fallback) }
        return matches
    }
}
