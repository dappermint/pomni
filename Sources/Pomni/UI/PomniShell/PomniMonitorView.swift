// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

@MainActor
struct PomniMonitorView: View {
    enum Presentation {
        case popover
        case inDrawer(() -> Void)
        case detail
    }

    let widget: PomniWidget
    let layout: WorkspaceBarLayout
    let height: CGFloat
    var presentation: Presentation = .popover
    @Environment(PomniShellRuntime.self) private var runtime: PomniShellRuntime?
    @State private var expanded = false

    private var history: [PomniReadings] {
        runtime?.history ?? []
    }

    private var metrics: [PomniWidget.Metric] {
        widget.metrics ?? PomniWidget.Metric.allCases
    }

    static func rate(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        var amount = value
        var units = ["B", "K", "M", "G", "T"]
        while amount >= 1000, units.count > 1 {
            amount /= 1000
            units.removeFirst()
        }
        let digits = amount < 10 && amount > 0 && units[0] != "B" ? 1 : 0
        return amount.formatted(.number.precision(.fractionLength(digits))) + units[0]
    }

    private func value(_ metric: PomniWidget.Metric) -> String {
        let sample = history.last
        switch metric {
        case .cpu,
             .memory:
            let ratio = metric == .cpu ? sample?.cpu : sample?.memory
            return ratio.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
        case .network:
            return "↓" + Self.rate(sample?.down) + " ↑" + Self.rate(sample?.up)
        }
    }

    private func title(_ metric: PomniWidget.Metric) -> String {
        switch metric {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .network: "Network"
        }
    }

    var body: some View {
        switch presentation {
        case .popover:
            button { expanded.toggle() }
                .onChange(of: layout) { expanded = false }
                .pomniPopover(isPresented: $expanded) { detail.foregroundStyle(.primary).padding(16) }
        case let .inDrawer(showDetail):
            button(action: showDetail)
        case .detail:
            detail.foregroundStyle(layout.color("foreground") ?? .primary)
        }
    }

    static func width(for metric: PomniWidget.Metric, look: PomniWidget.Look?) -> CGFloat {
        if metric == .network { return 96 }
        return look == .text ? 48 : 37
    }

    private func button(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ForEach(metrics, id: \.self) { metric in
                    let width = Self.width(for: metric, look: widget.look)
                    if widget.look == .text || metric == .network {
                        HStack(spacing: 2) {
                            if metric != .network {
                                Image(systemName: metric == .cpu ? "cpu" : "memorychip")
                            }
                            Text(verbatim: value(metric)).monospacedDigit()
                        }
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: width)
                    } else {
                        trace(metric).frame(width: width, height: min(height - 2, 18))
                    }
                }
            }
            .lineLimit(1)
            .frame(minHeight: max(20, height))
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceBarButtonStyle())
        .accessibilityLabel(Text(verbatim: metrics.map { title($0) + " " + value($0) }.joined(separator: ", ")))
        .help("System monitor")
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(metrics, id: \.self) { metric in
                HStack {
                    Text(verbatim: title(metric))
                    Spacer()
                    Text(verbatim: value(metric) + (metric == .network ? " /s" : "")).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                trace(metric).frame(height: 34).accessibilityHidden(true)
            }
        }
        .font(.body)
        .frame(width: 224)
    }

    private func trace(_ metric: PomniWidget.Metric) -> some View {
        let readings = history
        let colors = [layout.color("cyan") ?? .cyan, layout.color("accent") ?? .accentColor]
        return Canvas { context, size in
            let values: [Double?] = readings.map { sample in
                switch metric {
                case .cpu: sample.cpu
                case .memory: sample.memory
                case .network: sample.down.map { $0 + (sample.up ?? 0) }
                }
            }
            let maximum = metric == .network ? max(1, values.compactMap(\.self).max() ?? 0) : 1
            let color = colors[metric == .memory ? 1 : 0]
            let background = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3)
            context.fill(background, with: .color(color.opacity(0.13)))
            var line = Path()
            var joined = false
            for (index, value) in values.enumerated() {
                guard let value else {
                    joined = false
                    continue
                }
                let x = size.width * CGFloat(32 - values.count + index) / 31
                let y = 1 + (size.height - 2) * (1 - min(1, max(0, value / maximum)))
                if joined { line.addLine(to: CGPoint(x: x, y: y)) }
                else { line.move(to: CGPoint(x: x, y: y)) }
                joined = true
            }
            context.stroke(line, with: .color(color), lineWidth: 1.5)
        }
    }
}
