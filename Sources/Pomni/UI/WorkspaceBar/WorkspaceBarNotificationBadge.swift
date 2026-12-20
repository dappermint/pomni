// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

@MainActor
struct WorkspaceBarNotificationBadge: View {
    let bundleId: String?
    let iconSize: CGFloat

    @Environment(WorkspaceBarBadgeService.self) private var badges: WorkspaceBarBadgeService?

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    static func canDisplayText(_ label: String, iconSize: CGFloat) -> Bool {
        guard iconSize >= 18, !label.contains(where: \.isNewline) else { return false }
        let width = (label as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        return width + 4 <= iconSize - 6
    }

    var body: some View {
        if let badges, badges.mode != .off, let label = badges.label(for: bundleId), !label.isEmpty {
            Group {
                if badges.mode != .dot, Self.canDisplayText(label, iconSize: iconSize) {
                    Text(verbatim: label)
                        .font(Font(Self.font))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 2)
                        .background(Color(nsColor: .systemRed), in: Capsule())
                } else {
                    Circle()
                        .fill(Color(nsColor: .systemRed))
                        .frame(width: max(6, iconSize * 0.35), height: max(6, iconSize * 0.35))
                }
            }
            .fixedSize()
            .offset(x: -4, y: -max(2, iconSize * 0.12))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

@MainActor
struct WorkspaceBarBadgeAccessibility: ViewModifier {
    let windows: ArraySlice<WorkspaceBarWindowItem>
    let value: String
    let help: String

    @Environment(WorkspaceBarBadgeService.self) private var badges: WorkspaceBarBadgeService?

    func body(content: Content) -> some View {
        let labels = badgeLabels
        content
            .accessibilityValue(([value] + labels).filter { !$0.isEmpty }.joined(separator: ", "))
            .help(([help] + labels).joined(separator: ", "))
    }

    private var badgeLabels: [String] {
        guard let badges, badges.mode != .off else { return [] }
        return windows.compactMap { window in
            guard let label = badges.label(for: window.bundleId), !label.isEmpty else { return nil }
            return String(localized: "\(window.appName) notification badge: \(label)")
        }
    }
}
