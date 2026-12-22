// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

struct WorkspaceBarButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.plain)
            .onKeyPress(keys: [.space, .return], phases: .down) { press in
                guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else {
                    return .ignored
                }
                configuration.trigger()
                return .handled
            }
    }
}

struct WorkspaceBarActionButton: View {
    let item: WorkspaceBarLayout.Item
    let itemHeight: CGFloat
    let textColor: Color?
    let bundleID: String?
    let onLaunch: () -> Void

    @State private var isHovered = false

    private var icons: WorkspaceBarIconMetrics {
        WorkspaceBarIconMetrics(itemHeight: itemHeight)
    }

    var body: some View {
        Button(action: activate) {
            icon
                .frame(width: itemHeight, height: itemHeight)
                .contentShape(Rectangle())
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: 6)
                            .fill((textColor ?? .primary).opacity(0.12))
                    }
                }
        }
        .buttonStyle(WorkspaceBarButtonStyle())
        .foregroundStyle(textColor ?? .primary)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }

    @ViewBuilder private var icon: some View {
        if item == .appMenu {
            FrontmostAppIcon()
                .frame(width: icons.menu, height: icons.menu)
        } else {
            Image(systemName: item == .appleMenu ? "apple.logo" : "magnifyingglass")
                .resizable()
                .scaledToFit()
                .fontWeight(.medium)
                .frame(width: icons.symbol, height: icons.symbol)
        }
    }

    private var label: LocalizedStringKey {
        switch item {
        case .appleMenu: "Apple menu"
        case .appMenu: "Application menu"
        default: "Launcher"
        }
    }

    private func activate() {
        let workspace = NSWorkspace.shared
        if item == .launcher {
            if let bundleID, let url = workspace.urlForApplication(withBundleIdentifier: bundleID),
               workspace.open(url) { return }
            onLaunch()
            return
        }
        guard let app = workspace.frontmostApplication else { return }
        BarNativeMenuPresenter.shared.show(for: app, content: item == .appleMenu ? .apple : .application)
    }
}

@MainActor
private final class BarNativeMenuPresenter: NSObject, NSMenuDelegate {
    static let shared = BarNativeMenuPresenter()
    private let extractor = MenuExtractor()
    private var activeMenu: NSMenu?

    func show(for app: NSRunningApplication, content: MenuContent) {
        guard activeMenu == nil, let menuBar = extractor.getMenuBar(for: app.processIdentifier),
              let items = try? extractor.buildMenu(
                  from: menuBar, content: content, target: self, action: #selector(menuAction(_:))
              )
        else { return }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        activeMenu = menu
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        activeMenu = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu !== activeMenu, menu.items.isEmpty, let root = menu.axRootElement else { return }
        menu.autoenablesItems = false
        let isApple = menu.identifier == NSMenu.appleSubmenuIdentifier
        guard let items = try? extractor.buildSubmenu(
            from: root, target: self, action: #selector(menuAction(_:)), isAppleMenu: isApple
        ) else { return }
        items.forEach(menu.addItem)
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let element = sender.representedObject.flatMap({ AXUIElement.from($0 as CFTypeRef) }) else { return }
        performAXAction(element, "AXPress" as CFString, noteKey: "performPressFailed")
    }
}

@MainActor
private struct FrontmostAppIcon: View {
    @State private var icon: NSImage?

    var body: some View {
        AppIconImage(icon: icon)
            .onAppear { icon = NSWorkspace.shared.frontmostApplication?.icon }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didActivateApplicationNotification
            )) { notification in
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                icon = (application ?? NSWorkspace.shared.frontmostApplication)?.icon
            }
    }
}
