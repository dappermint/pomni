// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Cocoa

@MainActor
protocol QuakeTerminalTabBarDelegate: AnyObject {
    func tabBarDidSelectTab(at index: Int)
    func tabBarDidRequestNewTab()
    func tabBarDidRequestCloseTab(at index: Int)
}

@MainActor
final class QuakeTerminalTabBar: NSView {
    private struct Tab {
        let id: UUID
        let select: NSButton
        let close: NSButton
    }

    static let barHeight: CGFloat = 28
    private static let minWidth: CGFloat = 100
    private static let maxWidth: CGFloat = 200

    weak var delegate: QuakeTerminalTabBarDelegate?

    private var tabs: [Tab] = []
    private var selectedIndex = 0
    private var firstVisible = 0
    private let add = NSButton()
    private let overflow = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        configure(add, image: "plus", label: "New Tab", action: #selector(newTab))
        configure(overflow, image: "chevron.down", label: "Show All Tabs", action: #selector(showTabs))
        overflow.isHidden = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    private func configure(_ button: NSButton, image: String, label: String, action: Selector) {
        button.image = NSImage(systemSymbolName: image, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.isBordered = false
        _ = button.sendAction(on: .leftMouseUp)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        addSubview(button)
    }

    func update(tabs models: [QuakeTerminalTab], selectedIndex: Int) {
        if tabs.map(\.id) != models.map(\.id) {
            for tab in tabs {
                tab.select.removeFromSuperview()
                tab.close.removeFromSuperview()
            }
            tabs = models.map { model in
                let select = NSButton(title: "", target: self, action: #selector(selectTab))
                select.isBordered = false
                select.lineBreakMode = .byTruncatingTail
                select.setAccessibilityRole(.radioButton)
                addSubview(select)
                let close = NSButton()
                configure(close, image: "xmark", label: "Close Tab", action: #selector(closeTab))
                return Tab(id: model.id, select: select, close: close)
            }
        }
        self.selectedIndex = selectedIndex
        for (index, tab) in tabs.enumerated() {
            let selected = index == selectedIndex
            let label = "Tab \(index + 1), \(models[index].title)"
            tab.select.title = "\(index + 1)  \(models[index].title)"
            tab.select.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
            tab.select.toolTip = label
            tab.select.setAccessibilityLabel(label)
            tab.select.setAccessibilityValue(selected)
            tab.close.setAccessibilityLabel("Close \(label)")
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let control = Self.barHeight
        add.frame = NSRect(x: bounds.maxX - control, y: 0, width: control, height: control)
        let fits = CGFloat(tabs.count) * Self.minWidth <= bounds.width - control
        overflow.isHidden = fits
        overflow.frame = NSRect(x: add.frame.minX - control, y: 0, width: control, height: control)
        let available = max(0, fits ? add.frame.minX : overflow.frame.minX)
        let count = fits ? tabs.count : max(1, Int(available / Self.minWidth))
        firstVisible = max(0, selectedIndex + 1 - count, min(firstVisible, selectedIndex, tabs.count - count))
        let width = min(Self.maxWidth, floor(available / CGFloat(max(1, count))))
        for (index, tab) in tabs.enumerated() {
            let visible = index >= firstVisible && index < firstVisible + count && width >= control + 20
            tab.select.isHidden = !visible
            tab.close.isHidden = !visible
            guard visible else { continue }
            let x = CGFloat(index - firstVisible) * width
            tab.select.frame = NSRect(x: x, y: 0, width: width - control, height: control)
            tab.close.frame = NSRect(x: x + width - control, y: 0, width: control, height: control)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard tabs.indices.contains(selectedIndex), !tabs[selectedIndex].select.isHidden else { return }
        let selected = tabs[selectedIndex]
        let frame = selected.select.frame.union(selected.close.frame)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        frame.fill()
        NSColor.controlAccentColor.setFill()
        NSRect(x: frame.minX, y: 0, width: frame.width, height: 2).fill()
    }

    @objc private func selectTab(_ sender: NSButton) {
        guard !sender.isHiddenOrHasHiddenAncestor,
              let index = tabs.firstIndex(where: { $0.select === sender }) else { return }
        delegate?.tabBarDidSelectTab(at: index)
    }

    @objc private func closeTab(_ sender: NSButton) {
        guard !sender.isHiddenOrHasHiddenAncestor,
              let index = tabs.firstIndex(where: { $0.close === sender }) else { return }
        delegate?.tabBarDidRequestCloseTab(at: index)
    }

    @objc private func newTab() {
        guard !add.isHiddenOrHasHiddenAncestor else { return }
        delegate?.tabBarDidRequestNewTab()
    }

    @objc private func showTabs() {
        guard !overflow.isHiddenOrHasHiddenAncestor else { return }
        let menu = NSMenu()
        for (index, tab) in tabs.enumerated() {
            let item = menu.addItem(withTitle: tab.select.title, action: #selector(pickTab), keyEquivalent: "")
            item.target = self
            item.representedObject = tab.id
            item.state = index == selectedIndex ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: overflow.frame.minX, y: bounds.minY), in: self)
    }

    @objc private func pickTab(_ sender: NSMenuItem) {
        guard !isHiddenOrHasHiddenAncestor, let id = sender.representedObject as? UUID,
              let index = tabs.firstIndex(where: { $0.id == id })
        else { return }
        delegate?.tabBarDidSelectTab(at: index)
    }
}
