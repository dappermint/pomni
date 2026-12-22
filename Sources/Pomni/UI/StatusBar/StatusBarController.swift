// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    static let statusIconPointSize: CGFloat = 18
    static let maxStatusBarAppNameLength = 15

    enum StatusItemClickRoute: Equatable {
        case hiddenIconsBar
        case menu
    }

    let menu = NSMenu()
    let cliManager: AppCLIManager?
    private var statusItem: NSStatusItem?
    private var menuBarAppearanceObservation: NSKeyValueObservation?
    private var displayedWorkspace: WMController.StatusBarWorkspaceSummary?

    private let hiddenBarController: HiddenBarController
    private let settings: SettingsStore
    private let statusItemDefaults: UserDefaults
    private weak var controller: WMController?
    private var isSetUp = false

    var statusButton: NSStatusBarButton? {
        statusItem?.button
    }

    var ipcMenuEnabled: Bool {
        cliManager != nil
    }

    init(
        settings: SettingsStore,
        controller: WMController,
        hiddenBarController: HiddenBarController,
        cliManager: AppCLIManager? = nil,
        statusItemDefaults: UserDefaults = .standard
    ) {
        self.hiddenBarController = hiddenBarController
        self.settings = settings
        self.cliManager = cliManager
        self.statusItemDefaults = statusItemDefaults
        self.controller = controller
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    nonisolated static func clickRoute(isRightClick: Bool, optionHeld: Bool) -> StatusItemClickRoute {
        isRightClick || optionHeld ? .hiddenIconsBar : .menu
    }

    nonisolated static func labeledImagePosition(
        showIcon: Bool,
        hasStateIcon: Bool,
        showLayout: Bool = false
    ) -> NSControl.ImagePosition {
        showIcon || hasStateIcon || showLayout ? .imageLeft : .noImage
    }

    static func truncatedStatusBarAppName(_ appName: String) -> String {
        guard appName.count > maxStatusBarAppNameLength else { return appName }
        return String(appName.prefix(maxStatusBarAppNameLength)) + "\u{2026}"
    }

    func setup() {
        guard !isSetUp else { return }
        isSetUp = true
        hiddenBarController.setup()
        if settings.statusBar.enabled {
            installStatusItem()
        }
        updateMenuBarAppearance()
    }

    func cleanup() {
        dismissPanel()
        isSetUp = false
        hiddenBarController.cleanup()
        removeStatusItem()
    }

    func dismissPanel() {
        menu.cancelTracking()
    }

    func applyStatusItemVisibility() {
        guard isSetUp, settings.statusBar.enabled != (statusItem != nil) else { return }
        if settings.statusBar.enabled {
            installStatusItem()
        } else {
            removeStatusItem()
        }
        updateMenuBarAppearance()
    }

    func updateMenuBarAppearance() {
        guard let manager = controller?.workspaceBarManager else { return }
        manager.menuBarIsDark = statusButton.map { WorkspaceBarManager.isDark($0.effectiveAppearance) }
            ?? WMController.effectiveAppearanceUsesDarkAqua
        manager.refreshMenuBarAppearance()
    }

    func refreshWorkspaces(onlyIfWorkspaceChanged: Bool = false) {
        guard let button = statusButton else { return }
        let summary = settings.statusBar.showWorkspaceName || settings.statusBar.showLayout
            ? controller?.activeStatusBarWorkspaceSummary()
            : nil
        if onlyIfWorkspaceChanged, displayedWorkspace == summary {
            return
        }
        displayedWorkspace = summary

        let hasStateIcon = controller?.isSecureInputIndicated == true
            || controller?.inputTapIssue != nil
        button.image = PomniBrandMark.statusItemImage(pointSize: Self.statusIconPointSize)
        button.toolTip = statusToolTip()
        button.setAccessibilityLabel("Pomni")
        button.setAccessibilityValue(
            Self.statusButtonAccessibilityValue(
                workspaceLabel: settings.statusBar.showWorkspaceName ? summary.map(workspaceLabel(for:)) : nil,
                focusedAppName: summary?.focusedAppName,
                isSecureInputActive: controller?.isSecureInputIndicated == true,
                inputUnavailable: controller?.inputTapIssue != nil
            )
        )
        button.setAccessibilityHelp("Press to open Pomni menu.")

        guard let summary else {
            button.title = ""
            button.imagePosition = .imageOnly
            return
        }

        let label = settings.statusBar.showWorkspaceName ? workspaceLabel(for: summary) : nil
        var title = label.map { " \($0)" } ?? ""
        if let appName = summary.focusedAppName, !appName.isEmpty {
            title += " \u{2013} \(Self.truncatedStatusBarAppName(appName))"
        }
        button.title = title
        button.imagePosition = title.isEmpty
            ? .imageOnly
            : Self.labeledImagePosition(
                showIcon: settings.statusBar.showIcon,
                hasStateIcon: hasStateIcon,
                showLayout: settings.statusBar.showLayout
            )
    }

    func routeClick(
        event: NSEvent?,
        anchor: NSView,
        edge: PopupAttachment.Edge = .below,
        monitorId: Monitor.ID? = nil
    ) {
        guard let window = anchor.window else { return }
        let route = Self.clickRoute(
            isRightClick: event?.type == .rightMouseUp,
            optionHeld: event?.modifierFlags.contains(.option) == true
        )
        let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        switch route {
        case .hiddenIconsBar:
            controller?.toggleHiddenBarPanel(
                on: monitorId,
                attachment: PopupAttachment(sourceFrame: anchorFrame, edge: edge)
            )
        case .menu:
            hiddenBarController.dismissPanel()
            menuNeedsUpdate(menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
        }
    }

    func openSettings(section: SettingsSection? = nil, anchor: String? = nil) {
        guard let controller else { return }
        SettingsWindowController.shared.show(
            settings: settings,
            controller: controller,
            section: section,
            anchor: anchor
        )
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let headerTitle: String = if let summary = controller?.activeStatusBarWorkspaceSummary() {
            "Workspace: \(workspaceLabel(for: summary))"
        } else {
            "Pomni"
        }
        let header = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        menu.addItem(makeItem(title: "Open Settings…", action: #selector(openSettingsAction), keyEquivalent: ","))
        menu.addItem(makeItem(title: "Toggle Overview", action: #selector(toggleOverviewAction)))
        menu.addItem(makeItem(title: "Reload Config", action: #selector(reloadConfigAction)))
        menu.addItem(.separator())

        let preventSleep = makeItem(title: "Prevent Sleep", action: #selector(togglePreventSleepAction))
        preventSleep.state = SleepPreventionManager.shared.awake.on ? .on : .off
        menu.addItem(preventSleep)

        if controller?.isHiddenBarHidingAvailable == true {
            let hiddenBar = makeItem(title: "Hidden Bar", action: #selector(toggleHiddenBarAction))
            hiddenBar.state = settings.hiddenBar.enabled ? .on : .off
            menu.addItem(hiddenBar)
        }

        menu.addItem(.separator())
        menu.addItem(makeItem(title: "Quit Pomni", action: #selector(quitAction), keyEquivalent: "q"))
    }

    // MARK: - Menu Actions

    @objc private func handleClick(_ button: NSStatusBarButton) {
        routeClick(event: NSApp.currentEvent, anchor: button)
    }

    @objc private func openSettingsAction() {
        openSettings()
    }

    @objc private func toggleOverviewAction() {
        controller?.toggleOverview()
    }

    @objc private func reloadConfigAction() {
        settings.reloadConfigFromDisk()
    }

    @objc private func togglePreventSleepAction() {
        let next = !SleepPreventionManager.shared.awake.on
        controller?.performKeepAwake(next ? .on : .off)
    }

    @objc private func toggleHiddenBarAction() {
        settings.hiddenBar.enabled.toggle()
    }

    @objc private func quitAction() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Helpers

    private func makeItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.isEnabled = true
        return item
    }

    private func workspaceLabel(for summary: WMController.StatusBarWorkspaceSummary) -> String {
        settings.statusBar.useWorkspaceId ? summary.workspaceRawName : summary.workspaceLabel
    }

    private func statusToolTip() -> String? {
        if controller?.inputTapIssue != nil { return "Some input features are unavailable." }
        if controller?.isSecureInputIndicated == true { return "Secure Input is on: Option shortcuts are paused" }
        return nil
    }

    nonisolated static func statusButtonAccessibilityValue(
        workspaceLabel: String?,
        focusedAppName: String?,
        isSecureInputActive: Bool,
        inputUnavailable: Bool = false
    ) -> String {
        var components: [String] = []
        if inputUnavailable { components.append("Some input features are unavailable") }
        if isSecureInputActive { components.append("Secure Input is on") }
        if let workspaceLabel, !workspaceLabel.isEmpty { components.append("Workspace \(workspaceLabel)") }
        if let focusedAppName, !focusedAppName.isEmpty { components.append("Focused app \(focusedAppName)") }
        let filtered = components.filter { !$0.isEmpty }
        return filtered.isEmpty ? "Window manager controls" : filtered.joined(separator: ", ")
    }

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "Pomni.StatusItem"
        statusItem = item
        guard let button = statusButton else { return }
        button.image = PomniBrandMark.statusItemImage(pointSize: Self.statusIconPointSize)
        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityElement(true)
        menuBarAppearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateMenuBarAppearance() }
        }
        hiddenBarController.statusItems.bind(omniButton: button)
        refreshWorkspaces()
    }

    private func removeStatusItem() {
        menuBarAppearanceObservation = nil
        displayedWorkspace = nil
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }
}
