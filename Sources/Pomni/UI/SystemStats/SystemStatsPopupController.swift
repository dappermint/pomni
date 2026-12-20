// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor
final class SystemStatsPopupController {
    private static let surfaceId = "system-stats-popup"

    var isToggleSourceWindow: (@MainActor (NSWindow) -> Bool)?
    var onVisibilityChanged: (() -> Void)?

    private(set) var isVisible = false
    private(set) var panel: NonactivatingPanel?
    private(set) var anchoredMonitorId: Monitor.ID?
    private weak var previousKeyWindow: NSWindow?
    private weak var previousFirstResponder: NSResponder?
    private let dismissalMonitor = PanelDismissalMonitor()
    private let model = SystemStatsModel()
    private var refreshTask: Task<Void, Never>?

    isolated deinit {
        dismiss()
    }

    func toggle(attachment: PopupAttachment, monitorId: Monitor.ID, screenVisibleFrame: CGRect) {
        if isVisible {
            dismiss()
        } else {
            show(attachment: attachment, monitorId: monitorId, screenVisibleFrame: screenVisibleFrame)
        }
    }

    func dismiss() {
        guard isVisible else { return }
        isVisible = false
        anchoredMonitorId = nil
        refreshTask?.cancel()
        refreshTask = nil
        dismissalMonitor.stop()
        let restoreFocus = panel?.isKeyWindow == true
        OwnedWindowRegistry.shared.unregister(surfaceId: Self.surfaceId)
        panel?.orderOut(nil)
        if restoreFocus, let window = previousKeyWindow, window.isVisible {
            window.makeKey()
            if let previousFirstResponder {
                window.makeFirstResponder(previousFirstResponder)
            }
        }
        previousKeyWindow = nil
        previousFirstResponder = nil
        onVisibilityChanged?()
    }

    func dismissIfAnchored(to monitorId: Monitor.ID) {
        if anchoredMonitorId == monitorId {
            dismiss()
        }
    }

    static func targetMonitor(
        pointer: Monitor?,
        main: Monitor?,
        monitors: [Monitor],
        hasAnchor: (Monitor.ID) -> Bool
    ) -> Monitor? {
        ([pointer, main].compactMap { $0 } + monitors).first { hasAnchor($0.id) }
    }

    private func show(attachment: PopupAttachment, monitorId: Monitor.ID, screenVisibleFrame: CGRect) {
        let available = attachment.availableSize(in: screenVisibleFrame)
        let size = CGSize(
            width: min(SystemStatsView.preferredSize.width, available.width),
            height: min(SystemStatsView.preferredSize.height, available.height)
        )
        guard size.width > 0, size.height > 0 else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        previousKeyWindow = NSApp.keyWindow
        previousFirstResponder = previousKeyWindow?.firstResponder
        anchoredMonitorId = monitorId
        model.snapshot = nil
        panel.contentView = NSHostingView(rootView: SystemStatsView(model: model, size: size))
        panel.setFrame(
            attachment.frame(size: size, visibleFrame: screenVisibleFrame),
            display: true
        )
        OwnedWindowRegistry.shared.register(
            panel,
            surfaceId: Self.surfaceId,
            policy: SurfacePolicy(
                kind: .systemStats,
                hitTestPolicy: .interactive,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: true
            )
        )
        panel.makeKeyAndOrderFront(nil)
        isVisible = true
        startRefresh(displayResolutions: Self.displayResolutions())
        dismissalMonitor.start(
            panels: [panel],
            isExemptWindow: { [weak self] window in self?.isToggleSourceWindow?(window) == true },
            shouldHandleEscape: { [weak panel] in panel?.isKeyWindow == true },
            monitorGlobalEscape: false,
            onDismiss: { [weak self] in self?.dismiss() }
        )
        onVisibilityChanged?()
    }

    private func makePanel() -> NonactivatingPanel {
        let panel = NonactivatingPanel(
            contentRect: CGRect(origin: .zero, size: SystemStatsView.preferredSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        return panel
    }

    private func startRefresh(displayResolutions: [String]) {
        refreshTask?.cancel()
        let stream = SystemStatsRefreshStream.stream(displayResolutions: displayResolutions)
        refreshTask = Task { @MainActor [weak self] in
            for await snapshot in stream {
                guard let self, !Task.isCancelled, isVisible else { return }
                model.snapshot = snapshot
            }
        }
    }

    private static func displayResolutions() -> [String] {
        NSScreen.screens.map { screen in
            let scale = screen.backingScaleFactor
            let width = Int(screen.frame.width * scale)
            let height = Int(screen.frame.height * scale)
            return String(localized: "\(width)×\(height) @ \(screen.maximumFramesPerSecond) Hz")
        }
    }
}
