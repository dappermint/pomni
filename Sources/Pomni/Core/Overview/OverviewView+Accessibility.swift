// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

final class OverviewAccessibilityElement: NSAccessibilityElement {
    private weak var view: OverviewView?
    let target: OverviewSelection

    private let readLabel: () -> String?
    private let readSelection: () -> Bool
    private let readFrame: () -> NSRect
    private let press: () -> Bool

    @MainActor
    init(view: OverviewView, target: OverviewSelection) {
        self.view = view
        self.target = target
        readLabel = { [weak view] in
            guard let view, view.isInteractive else { return nil }
            return view.label(for: target)
        }
        readSelection = { [weak view] in view?.selection == target }
        readFrame = { [weak view] in view?.screenFrame(for: target) ?? .zero }
        press = { [weak view] in
            guard let view, view.isInteractive, view.label(for: target) != nil else { return false }
            switch target {
            case let .window(handle): view.onWindowSelected?(handle)
            case let .workspace(id): view.onWorkspaceSelected?(id)
            case .newWorkspace: view.onNewWorkspace?()
            }
            return true
        }
        super.init()
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .button
    }

    override func accessibilityParent() -> Any? {
        view
    }

    override func accessibilityLabel() -> String? {
        readLabel()
    }

    override func isAccessibilitySelected() -> Bool {
        readSelection()
    }

    override func isAccessibilityEnabled() -> Bool {
        readLabel() != nil
    }

    override func accessibilityFrame() -> NSRect {
        readFrame()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
    }
}

extension OverviewView {
    fileprivate func screenFrame(for target: OverviewSelection) -> NSRect {
        guard let window else { return .zero }
        let renderer = layerRenderer
        let frame: CGRect
        if let handle = target.windowHandle, let card = renderer.windowLayers[handle] {
            frame = card.root.convert(card.root.bounds, to: renderer.root)
        } else if case let .workspace(id) = target,
                  let section = layout.workspaceSections.first(where: { $0.workspaceId == id })
        {
            frame = renderer.content.convert(
                section.isEmpty ? section.visibleFrame : section.labelFrame,
                to: renderer.root
            )
        } else if let rect = target.frame(in: layout) {
            frame = renderer.content.convert(rect, to: renderer.root)
        } else {
            return .zero
        }
        return window.convertToScreen(convert(frame, to: nil))
    }

    fileprivate func label(for target: OverviewSelection) -> String? {
        switch target {
        case let .window(handle):
            guard let item = layout.window(for: handle), item.isDisplayed, item.matchesSearch,
                  let section = layout.workspaceSections.first(where: { $0.workspaceId == item.workspaceId }),
                  let index = section.windows.firstIndex(where: { $0.handle === handle }) else { return nil }
            let title = item.title.isEmpty ? "Untitled" : item.title
            return "\(item.appName), \(title), workspace \(section.name), window \(index + 1) of \(section.windows.count)"
        case let .workspace(id):
            guard let section = layout.workspaceSections.first(where: { $0.workspaceId == id }) else { return nil }
            return section.isActive ? "Workspace \(section.name), current" : "Workspace \(section.name)"
        case let .newWorkspace(id):
            return layout.newWorkspaceTarget?.monitorId == id ? "New workspace" : nil
        }
    }

    func accessibilityCard(for target: OverviewSelection) -> OverviewAccessibilityElement {
        if let card = accessibilityCards[target] { return card }
        let card = OverviewAccessibilityElement(view: self, target: target)
        accessibilityCards[target] = card
        return card
    }

    func updateAccessibility(previousSelection: OverviewSelection?) {
        guard isInteractive else {
            accessibilityCards.removeAll()
            return
        }
        if !accessibilityCards.isEmpty {
            accessibilityCards = accessibilityCards.filter { target, _ in
                if let handle = target.windowHandle { return layout.window(for: handle) != nil }
                return label(for: target) != nil
            }
        }
        guard previousSelection != selection, window?.isVisible == true else { return }
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        guard let selection, let name = label(for: selection) else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: name, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }

    override func accessibilityChildren() -> [Any]? {
        guard isInteractive else { return [] }
        var children: [Any] = []
        if !searchField.isHidden { children.append(searchField) }
        if !clearButton.isHidden { children.append(clearButton) }
        for section in layout.workspaceSections {
            children.append(accessibilityCard(for: .workspace(section.workspaceId)))
            for item in section.windows where item.isDisplayed && item.matchesSearch {
                children.append(accessibilityCard(for: .window(item.handle)))
            }
        }
        if let target = layout.newWorkspaceTarget {
            children.append(accessibilityCard(for: .newWorkspace(target.monitorId)))
        }
        return children
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        guard isInteractive, let selection, label(for: selection) != nil else { return [] }
        return [accessibilityCard(for: selection)]
    }
}
