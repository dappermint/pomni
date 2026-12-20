// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon

extension OverviewView: NSTextFieldDelegate {
    func configureSearchField() {
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.usesSingleLineMode = true
        searchField.lineBreakMode = .byClipping
        searchField.appearance = NSAppearance(named: .darkAqua)
        searchField.textColor = .white
        searchField.placeholderString = OverviewLayerRenderer.searchPlaceholder
        searchField.setAccessibilityLabel("Search windows")
        searchField.setAccessibilitySubrole(.searchField)
        searchField.delegate = self
        searchField.isHidden = true
        addSubview(searchField)
        clearButton.isBordered = false
        clearButton.title = ""
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear search")
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .white
        clearButton.target = self
        clearButton.action = #selector(clearSearch)
        clearButton.isHidden = true
        addSubview(clearButton)
    }

    func updateSearchField() {
        // The layer carries the text during the opening and closing transitions.
        let text = layerRenderer.searchText
        let visible = isInteractive && text.frame.width > 0
        OverviewRenderer.withoutAnimation {
            text.isHidden = visible
            layerRenderer.searchClear.opacity = visible ? 0 : 1
        }
        searchField.isHidden = !visible
        clearButton.isHidden = !visible || layerRenderer.searchClear.isHidden
        clearButton.frame = layout.searchClearFrame
        guard visible else { return }
        if searchField.font?.pointSize != text.fontSize {
            searchField.font = .systemFont(ofSize: text.fontSize)
        }
        let height = searchField.intrinsicContentSize.height
        let frame = CGRect(
            x: layout.searchBarFrame.minX + text.frame.minX - 2,
            y: layout.searchBarFrame.midY - height / 2,
            width: text.frame.width + 4, height: height
        )
        if searchField.frame != frame { searchField.frame = frame }
        if editor?.hasMarkedText() != true, searchField.stringValue != searchQuery {
            searchField.stringValue = searchQuery
        }
        searchField.setAccessibilityHelp(layout.searchFeedback(query: searchQuery))
    }

    func focusSearch(at point: CGPoint) -> Bool {
        guard layout.searchBarFrame.contains(point) else { return false }
        if !clearButton.isHidden, clearButton.frame.contains(point) { clearSearch() }
        window?.makeFirstResponder(searchField)
        return true
    }

    @objc func clearSearch() {
        editor?.unmarkText()
        searchField.stringValue = ""
        onSearchChanged?("")
    }

    func controlTextDidChange(_ notification: Notification) {
        guard isInteractive, editor?.hasMarkedText() != true, searchQuery != searchField.stringValue else { return }
        onSearchChanged?(searchField.stringValue)
    }

    private var editor: NSTextView? {
        searchField.currentEditor() as? NSTextView
    }

    func handleSearchKey(_ event: NSEvent, action: OverviewInputHandler.KeyAction) -> Bool {
        guard !searchField.isHidden else { return false }
        if let editor, editor.hasMarkedText() {
            // The input method owns Return, Escape and arrows until composition ends.
            editor.keyDown(with: event)
            return true
        }
        switch action {
        case .editSearch:
            break
        case .consume:
            if event.isARepeat, [kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
                return true
            }
        case .navigate(.left),
             .navigate(.right):
            guard editor != nil else { return false }
        default:
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let paste = modifiers == .command && key == "v"
        if editor == nil {
            guard action == .editSearch || paste, window?.makeFirstResponder(searchField) == true else { return false }
            editor?.moveToEndOfLine(nil)
        }
        guard let editor else { return false }
        if modifiers.contains(.command) {
            switch key {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "x": editor.cut(nil)
            case "z":
                if modifiers.contains(.shift) { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
            default:
                guard [kVK_LeftArrow, kVK_RightArrow, kVK_Delete].contains(Int(event.keyCode)) else { return false }
                editor.keyDown(with: event)
            }
        } else {
            editor.keyDown(with: event)
        }
        return true
    }
}
