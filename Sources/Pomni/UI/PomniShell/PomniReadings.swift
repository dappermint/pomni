// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Darwin
import Foundation
import IOKit.ps
import Observation

struct PomniReadings: Equatable, Sendable {
    struct Traffic: Equatable, Sendable {
        var received: UInt64
        var sent: UInt64

        static func rates(
            from previous: [String: Self], to current: [String: Self], elapsed: TimeInterval
        ) -> (down: Double, up: Double)? {
            guard elapsed > 0, elapsed.isFinite else { return nil }
            var down = 0.0
            var up = 0.0
            var matched = false
            for (name, next) in current {
                guard let last = previous[name], next.received >= last.received,
                      next.sent >= last.sent else { continue }
                down += Double(next.received - last.received)
                up += Double(next.sent - last.sent)
                matched = true
            }
            return matched ? (down / elapsed, up / elapsed) : nil
        }
    }

    var cpu: Double?
    var memory: Double?
    var down: Double?
    var up: Double?
    var battery: Int?

    struct Demand: Equatable, Sendable {
        var metrics: Set<PomniWidget.Metric> = []
        var battery = false

        init(layouts: [WorkspaceBarLayout] = []) {
            for layout in layouts {
                for item in layout.items { include(layout.widget(item.rawValue)) }
                for name in layout.island?.items ?? [] { include(layout.widget(name)) }
            }
        }

        init(items: [String], layout: WorkspaceBarLayout) {
            for name in items { include(layout.widget(name)) }
        }

        private mutating func include(_ widget: PomniWidget?) {
            guard let widget else { return }
            if widget.type == .monitor { metrics.formUnion(widget.metrics ?? PomniWidget.Metric.allCases) }
            if widget.type == .battery { battery = true }
        }

        var active: Bool {
            battery || !metrics.isEmpty
        }
    }

    struct Sampler: Sendable {
        private var ticks: CPUTicks?
        private var traffic: [String: Traffic] = [:]
        private var lastTime: TimeInterval = 0
        private var batteryLevel: Int?
        private var nextBatteryRead: TimeInterval = 0

        mutating func sample(_ demand: Demand) -> PomniReadings {
            let now = ProcessInfo.processInfo.systemUptime
            var result = PomniReadings()
            if demand.metrics.contains(.cpu) {
                let current = SystemStatsSampler.currentCPUTicks()
                result.cpu = SystemStatsSampler.cpuUsage(previous: ticks, current: current)
                ticks = current
            } else {
                ticks = nil
            }
            if demand.metrics.contains(.memory) {
                let memory = SystemStatsSampler.memorySample()
                if memory.total > 0 { result.memory = min(1, Double(memory.used) / Double(memory.total)) }
            }
            if demand.metrics.contains(.network) {
                let current = Self.interfaces()
                let rates = Traffic.rates(from: traffic, to: current, elapsed: now - lastTime)
                result.down = rates?.down
                result.up = rates?.up
                traffic = current
            } else {
                traffic = [:]
            }
            if demand.battery {
                if now >= nextBatteryRead {
                    nextBatteryRead = now + 30
                    batteryLevel = Self.battery()
                }
                result.battery = batteryLevel
            }
            lastTime = now
            return result
        }

        private static func interfaces() -> [String: Traffic] {
            var first: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&first) == 0, let first else { return [:] }
            defer { freeifaddrs(first) }
            var result: [String: Traffic] = [:]
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let interface = cursor?.pointee {
                cursor = interface.ifa_next
                guard interface.ifa_addr?.pointee.sa_family == sa_family_t(AF_LINK),
                      interface.ifa_flags & UInt32(IFF_UP) != 0,
                      let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
                let name = String(cString: interface.ifa_name)
                // Hardware interfaces only. Counting VPNs and bridges too doubles traffic.
                guard name.hasPrefix("en") else { continue }
                result[name] = Traffic(received: UInt64(data.ifi_ibytes), sent: UInt64(data.ifi_obytes))
            }
            return result
        }

        private static func battery() -> Int? {
            guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
            for source in sources {
                guard let details = IOPSGetPowerSourceDescription(info, source)?
                    .takeUnretainedValue() as? [String: Any],
                    details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                    let capacity = details[kIOPSCurrentCapacityKey] as? Int,
                    let maximum = details[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
                return min(100, max(0, Int((Double(capacity) * 100 / Double(maximum)).rounded())))
            }
            return nil
        }
    }
}

@MainActor @Observable
final class PomniShellRuntime {
    @ObservationIgnored weak var controller: WMController?
    @ObservationIgnored var onPopupChange: (() -> Void)?
    private struct Popup: Equatable {
        let monitor: Monitor.ID
        let readings: PomniReadings.Demand
    }

    @ObservationIgnored private var popups: [UUID: Popup] = [:]
    @ObservationIgnored private var barDemand = PomniReadings.Demand()
    @ObservationIgnored private var sampler = PomniReadings.Sampler()
    private(set) var history: [PomniReadings] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private(set) var demand = PomniReadings.Demand()

    deinit { task?.cancel() }

    func configure(_ next: PomniReadings.Demand) {
        guard barDemand != next else { return }
        barDemand = next
        updateSampling()
    }

    private func updateSampling() {
        var next = barDemand
        for popup in popups.values {
            next.metrics.formUnion(popup.readings.metrics)
            next.battery = next.battery || popup.readings.battery
        }
        guard demand != next else { return }
        task?.cancel()
        task = nil
        if demand.metrics.isDisjoint(with: next.metrics) {
            history = []
            sampler = PomniReadings.Sampler()
        }
        demand = next
        guard next.active else { return }
        // Preserve the visible graphs and their baselines when a drawer requests another reading.
        task = Task.detached(priority: .utility) { [weak self, sampler] in
            var sampler = sampler
            while !Task.isCancelled {
                let reading = sampler.sample(next)
                await self?.receive(reading, sampler: sampler)
                do {
                    try await Task.sleep(for: .seconds(next.metrics.isEmpty ? 30 : 1), tolerance: .milliseconds(150))
                } catch { return }
            }
        }
    }

    private func receive(_ reading: PomniReadings, sampler: PomniReadings.Sampler) {
        guard !Task.isCancelled else { return }
        self.sampler = sampler
        if history.count == 32 { history.removeFirst() }
        history.append(reading)
    }

    func hasPopup(on monitor: Monitor.ID) -> Bool {
        popups.values.contains { $0.monitor == monitor }
    }

    func setPopup(_ id: UUID, on monitor: Monitor.ID?, readings: PomniReadings.Demand = .init()) {
        let popup = monitor.map { Popup(monitor: $0, readings: readings) }
        guard popups[id] != popup else { return }
        popups[id] = popup
        updateSampling()
        onPopupChange?()
    }

    func removePopups(on monitor: Monitor.ID) {
        guard hasPopup(on: monitor) else { return }
        popups = popups.filter { $0.value.monitor != monitor }
        updateSampling()
    }

    func activate(_ widget: PomniWidget) {
        switch widget.action {
        case .overview: controller?.toggleOverview()
        case .settings: controller?.openSettings()
        case .palette: controller?.openCommandPalette()
        case .launcher: controller?.openCommandPalette(mode: .applications)
        case nil:
            guard let app = widget.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app),
                  NSWorkspace.shared.open(url)
            else {
                controller?.openCommandPalette(mode: .applications)
                return
            }
        }
    }
}
