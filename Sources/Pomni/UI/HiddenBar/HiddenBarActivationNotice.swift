// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Accessibility
import AppKit
import SwiftUI

@MainActor
final class HiddenBarActivationNotice {
    enum Failure: Equatable {
        case access, missingItem, activation

        var message: String {
            switch self {
            case .access: "Check Full Disk Access for Pomni in System Settings, then reopen Pomni."
            case .missingItem: "The menu bar item is unavailable. Check that its app is running and try again."
            case .activation: "Couldn’t open the menu bar item. Check Accessibility access for Pomni and try again."
            }
        }
    }

    private let surfaceID = "hidden-bar-activation-notice"
    private var dismissal: Task<Void, Never>?
    private(set) var panel: NoticePanel?

    isolated deinit {
        dismiss()
    }

    func show(_ failure: Failure) {
        let message = failure.message
        if panel?.title != message {
            AccessibilityNotification.Announcement(message).post()
        }
        guard let screen = NSScreen.screen(containing: NSEvent.mouseLocation) ?? NSScreen.main else { return }
        let panel = panel ?? NoticePanel(contentRect: .zero, registry: .shared, surfaceID: surfaceID, passive: true)
        self.panel = panel
        panel.title = message
        let host = NSHostingView(
            rootView: Label(message, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .frame(width: min(screen.visibleFrame.width, 350))
                .omniGlassEffect(in: RoundedRectangle(cornerRadius: 12))
        )
        panel.contentView = host
        panel.setFrame(Self.panelFrame(
            size: host.fittingSize, visibleFrame: screen.visibleFrame
        ), display: true)
        panel.orderFrontRegardless()
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        guard let panel else { return }
        OwnedWindowRegistry.shared.unregister(surfaceId: surfaceID)
        panel.close()
        self.panel = nil
    }

    private static func panelFrame(size: CGSize, visibleFrame: CGRect) -> CGRect {
        let inset: CGFloat = 16
        return CGRect(
            x: visibleFrame.maxX - size.width - inset,
            y: visibleFrame.maxY - size.height - inset,
            width: size.width,
            height: size.height
        )
    }
}
