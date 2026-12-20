// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension WorkspaceBarLayout {
    func color(_ role: String) -> Color? {
        guard let value = palette?[role] ?? (role.hasPrefix("#") ? role : nil),
              let color = NSColor(hex: value) else { return nil }
        return Color(nsColor: color)
    }
}

@MainActor
struct PomniWidgetView: View {
    let widget: PomniWidget
    let layout: WorkspaceBarLayout
    let focus: PomniFocus
    let foreground: Color?
    let height: CGFloat

    @Environment(PomniShellRuntime.self) private var runtime: PomniShellRuntime?
    @Environment(\.workspaceBarOrientation) private var orientation
    @State private var open = false

    var body: some View {
        Group {
            if orientation.isVertical {
                content.frame(width: length, height: height).clipped().rotationEffect(.degrees(90))
                    .frame(width: height, height: length)
            } else {
                content
            }
        }
        .foregroundStyle(widget.color.flatMap(layout.color) ?? foreground ?? .primary)
        .font(.system(size: min(13, max(10, height * 0.64)), weight: .medium))
        .lineLimit(1)
        .onChange(of: layout) { open = false }
    }

    private var length: CGFloat {
        switch widget.type {
        case .monitor:
            let metrics = widget.metrics ?? PomniWidget.Metric.allCases
            return metrics.reduce(CGFloat.zero) { $0 + PomniMonitorView.width(for: $1, look: widget.look) }
                + CGFloat(max(0, metrics.count - 1)) * 5
        case .focus,
             .label: return CGFloat(widget.width ?? 124)
        case .clock: return CGFloat(widget.width ?? 56)
        case .battery: return 66
        case .drawer,
             .button: return widget.text == nil ? height : 104
        case .separator: return 2
        }
    }

    @ViewBuilder private var content: some View {
        switch widget.type {
        case .monitor:
            PomniMonitorView(widget: widget, layout: layout, height: height)
        case .clock:
            PomniClock(widget: widget).frame(width: length)
        case .battery:
            HStack(spacing: 3) {
                let level = runtime?.history.last?.battery
                Image(systemName: "battery.\((level ?? 0) / 25 * 25)percent")
                Text(verbatim: level.map { "\($0)%" } ?? "—").monospacedDigit()
            }
            .frame(width: length)
            .help("Battery charge")
        case .focus,
             .label:
            caption.frame(width: length, alignment: .leading)
        case .button:
            Button { runtime?.activate(widget) } label: { caption }
                .buttonStyle(WorkspaceBarButtonStyle())
                .accessibilityLabel(Text(verbatim: actionLabel))
                .help(actionLabel)
        case .drawer:
            Button { open.toggle() } label: { caption }
                .buttonStyle(WorkspaceBarButtonStyle())
                .accessibilityLabel(Text(verbatim: drawerLabel))
                .help(drawerLabel)
                .pomniPopover(isPresented: $open, readings: .init(items: widget.items ?? [], layout: layout)) {
                    PomniDrawer(items: widget.items ?? [], layout: layout, focus: focus)
                }
        case .separator:
            Rectangle().opacity(0.35).frame(width: 1, height: max(10, height - 6))
        }
    }

    private var actionLabel: String {
        if let text = widget.text { return focus.render(text) }
        if let app = widget.app { return String(localized: "Open \(app)") }
        return widget.action?.rawValue.capitalized ?? ""
    }

    private var drawerLabel: String {
        let name = widget.text.map(focus.render) ?? (widget.items ?? []).joined(separator: ", ")
        return String(localized: "Show \(name)")
    }

    private var caption: some View {
        HStack(spacing: 4) {
            if let symbol = widget.symbol {
                Image(systemName: symbol)
                    .font(.system(size: WorkspaceBarIconMetrics(itemHeight: height).symbol, weight: .medium))
            }
            if let text = widget.text {
                Text(verbatim: focus.render(text))
            } else if widget.type == .focus {
                Text(verbatim: focus.app.isEmpty ? focus.workspace : focus.app)
            }
        }
        .frame(minWidth: height, minHeight: height)
        .contentShape(Rectangle())
    }
}

@MainActor
struct PomniDrawer: View {
    let items: [String]
    let layout: WorkspaceBarLayout
    let focus: PomniFocus

    @State private var selectedMonitor: PomniWidget?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let selectedMonitor {
                Button {
                    self.selectedMonitor = nil
                } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .keyboardShortcut(.cancelAction)
                PomniMonitorView(widget: selectedMonitor, layout: layout, height: 24, presentation: .detail)
            } else {
                ForEach(items, id: \.self) { name in
                    if let widget = layout.widget(name) {
                        if widget.type == .monitor {
                            PomniMonitorView(
                                widget: widget, layout: layout, height: 24,
                                presentation: .inDrawer { selectedMonitor = widget }
                            )
                            .foregroundStyle(
                                widget.color.flatMap(layout.color) ?? layout
                                    .color("foreground") ?? .primary
                            )
                        } else {
                            PomniWidgetView(
                                widget: widget,
                                layout: layout,
                                focus: focus,
                                foreground: layout.color("foreground"),
                                height: 24
                            )
                        }
                    }
                }
            }
        }
        .environment(\.workspaceBarOrientation, .horizontal)
        .padding(14)
        .frame(minWidth: 160, alignment: .leading)
        .background(layout.color("background") ?? Color(nsColor: .windowBackgroundColor))
    }
}

struct PomniClock: View {
    let widget: PomniWidget

    var body: some View {
        let formatter = formatter
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: Self.interval(for: widget.format))) { time in
            Text(time.date, formatter: formatter)
                .monospacedDigit()
                .minimumScaleFactor(0.8)
        }
        .help(widget.timeZone ?? TimeZone.current.identifier)
    }

    static func interval(for format: String?) -> TimeInterval {
        // DateFormatter quotes literal text. A caption like "San Francisco" needs no second ticks.
        var quoted = false
        for character in format ?? "HH:mm" {
            if character == "'" { quoted.toggle() }
            if !quoted, "sSA".contains(character) { return 1 }
        }
        return 60
    }

    private var formatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.timeZone = widget.timeZone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
        formatter.dateFormat = widget.format ?? "HH:mm"
        return formatter
    }
}
