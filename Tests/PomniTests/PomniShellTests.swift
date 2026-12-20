// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import Pomni
import SwiftUI
import XCTest

@MainActor
final class PomniShellTests: XCTestCase {
    private let source = """
    workspaceBar:
      layout: {leading: [pomni]}
    pomniShell:
      palettes:
        night: {background: "#18191B", foreground: "#ABCDEF"}
      profiles:
        default:
          theme: night
          palette: {foreground: "#FFFFFF"}
          leading: [workspaces, load]
          center: [caption]
          trailing: [more, clock]
          widgets:
            load: {type: monitor, metrics: [cpu, network]}
            caption: {type: label, text: "{workspace} · {app}"}
            more: {type: drawer, symbol: ellipsis, items: [clock, battery, prefs]}
            prefs: {type: button, text: Settings, action: settings}
          island: {items: [focus], expanded: [prefs, load]}
        simple: {leading: [clock]}
    """

    private func shell() throws -> PomniShell {
        try XCTUnwrap(SettingsDocument(Data(source.utf8)).export.pomniShell)
    }

    func testProfileSelectionDoesNotMutatePalettesOrDiscardFallback() throws {
        let original = try SettingsDocument(Data(source.utf8))
        var export = original.export
        let layout = try XCTUnwrap(export.pomniShell?.activeLayout)
        XCTAssertEqual(layout.palette, ["foreground": "#FFFFFF", "background": "#18191B"])
        XCTAssertEqual(layout.leading.map(\.rawValue), ["workspaces", "load"])
        XCTAssertEqual(layout.widget("more")?.items, ["clock", "battery", "prefs"])
        export.pomniShell?.select("absent")
        XCTAssertEqual(export.pomniShell?.profile, "default")
        export.pomniShell?.select("simple")
        let saved = try original.updating(from: original.export, to: export)
        let decoded = try SettingsDocument(saved.data)
        XCTAssertEqual(decoded.export.pomniShell, export.pomniShell)
        XCTAssertEqual(decoded.export.workspaceBar.layout?.items, [.pomni])
        XCTAssertEqual(decoded.export.pomniShell?.activeLayout?.leading.first?.rawValue, "clock")
        XCTAssertEqual(decoded.value["pomniShell"]?["profiles"], original.value["pomniShell"]?["profiles"])
        let encoded = try SettingsValue.fields(of: decoded.export)
        XCTAssertEqual(try SettingsDocument(encoded).export.pomniShell, export.pomniShell)
    }

    func testSwitchingInheritedProfileOnlyWritesSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        try Data(source.utf8).write(to: persistence.defaultsURL)
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false),
            autosaveEnabled: true
        )
        XCTAssertEqual(settings.workspaceBar.activeLayout?.theme, "night")
        settings.workspaceBar.pomniShell?.select("simple")
        settings.flushNow()
        let local = try SettingsDocument(
            Data(contentsOf: persistence.fileURL),
            inherited: SettingsDocument(Data(source.utf8)).value
        ).value
        XCTAssertEqual(local["pomniShell"], .record(["profile": .string("simple")]))
        XCTAssertEqual(try Data(contentsOf: persistence.defaultsURL), Data(source.utf8))
        XCTAssertEqual(persistence.loadOutcome().export?.pomniShell?.profile, "simple")
        settings.workspaceBar.pomniShell = nil
        XCTAssertEqual(settings.workspaceBar.activeLayout?.leading, [.pomni])
    }

    func testBrokenReloadKeepsTheLastProfileUntilACompleteFixArrives() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false)
        let settings = SettingsStore(
            persistence: persistence,
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false),
            autosaveEnabled: false
        )
        func reload(_ yaml: String) throws {
            try Data(yaml.utf8).write(to: persistence.fileURL, options: .atomic)
            persistence.handlePossibleSettingsFileChange()
        }
        try reload(source)
        let lastGood = try XCTUnwrap(settings.workspaceBar.activeLayout)
        var changes = 0
        settings.onExternalSettingsReloaded = { changes += 1 }
        let selected = source.replacingOccurrences(of: "pomniShell:", with: "pomniShell:\n  profile: simple")
        try reload(selected.replacingOccurrences(of: "prefs, load", with: "prefs, missing"))
        XCTAssertEqual(settings.workspaceBar.activeLayout, lastGood)
        XCTAssertNotNil(settings.configNotice)
        XCTAssertEqual(changes, 0)
        try reload(selected)
        XCTAssertEqual(settings.workspaceBar.activeLayout?.leading.map(\.rawValue), ["clock"])
        XCTAssertNil(settings.configNotice)
        XCTAssertEqual(changes, 1)
    }

    func testValidationAlsoCoversInactiveProfilesAndNestedReferences() {
        let invalid = [
            "leading: [unknown]",
            "theme: missing, leading: [clock]",
            "leading: [monitor, monitor]",
            "leading: [clock], spacing: -2",
            "leading: [clock], widgets: {clock: {type: clock, timeZone: Somewhere/Fake}}",
            "leading: [clock], widgets: {clock: {type: clock, command: ls}}",
            "leading: [clock], widgets: {clock: {type: clock, look: trace}}",
            "leading: [monitor], widgets: {monitor: {type: monitor, metrics: []}}",
            "leading: [x], widgets: {x: {type: button, action: overview, text: X, app: com.app}}",
            "leading: [x], widgets: {x: {type: button, text: X, app: /bin/app}}",
            "leading: [x], widgets: {x: {type: drawer, text: X, items: [x]}}",
            "leading: [x], widgets: {x: {type: drawer, text: X, items: [missing]}}",
            "leading: [clock], island: {items: []}",
            "leading: [clock], island: {items: [focus], expanded: [unknown]}",
            "leading: [workspaces], widgets: {workspaces: {type: clock}}"
        ]
        for fields in invalid {
            let yaml = "pomniShell: {profiles: {default: {leading: [workspaces]}, other: {\(fields)}}}"
            XCTAssertThrowsError(try SettingsDocument(Data(yaml.utf8)), fields)
        }
        XCTAssertThrowsError(try SettingsDocument(Data("pomniShell: {profiles: {}}".utf8)))
        let orphanTheme = "workspaceBar: {layout: {theme: absent, leading: [clock]}}"
        XCTAssertThrowsError(try SettingsDocument(Data(orphanTheme.utf8)))
    }

    func testMetricsDemandIgnoresClosedDrawersAndInactiveProfiles() throws {
        var configuration = try shell()
        let layout = try XCTUnwrap(configuration.activeLayout)
        let demand = PomniReadings.Demand(layouts: [layout, layout])
        XCTAssertFalse(demand.battery)
        XCTAssertEqual(demand.metrics, [.cpu, .network])
        configuration.select("simple")
        let quiet = try XCTUnwrap(configuration.activeLayout)
        XCTAssertFalse(PomniReadings.Demand(layouts: [quiet]).active)
        XCTAssertFalse(PomniReadings.Demand(layouts: []).active)
    }

    func testOnlyOpenPopupsSampleExtraMetricsAcrossDisplays() throws {
        let yaml = """
        workspaceBar:
          layout:
            leading: [tools]
            widgets:
              tools: {type: drawer, text: Tools, items: [battery]}
            island: {items: [clock], expanded: [monitor]}
        """
        let layout = try XCTUnwrap(SettingsDocument(Data(yaml.utf8)).export.workspaceBar.layout)
        let runtime = PomniShellRuntime()
        let first = Monitor.ID(displayId: 1)
        let second = Monitor.ID(displayId: 2)
        let drawer = UUID()
        let island = UUID()
        runtime.configure(.init(layouts: [layout, layout]))
        XCTAssertFalse(runtime.demand.active)
        let items = try XCTUnwrap(layout.widget("tools")?.items)
        runtime.setPopup(drawer, on: first, readings: .init(items: items, layout: layout))
        XCTAssertTrue(runtime.demand.battery)
        XCTAssertTrue(runtime.demand.metrics.isEmpty)
        let expanded = try XCTUnwrap(layout.island?.expanded)
        runtime.setPopup(island, on: second, readings: .init(items: expanded, layout: layout))
        XCTAssertEqual(runtime.demand.metrics, Set(PomniWidget.Metric.allCases))
        runtime.removePopups(on: second)
        XCTAssertTrue(runtime.demand.battery)
        XCTAssertTrue(runtime.demand.metrics.isEmpty)
        runtime.setPopup(drawer, on: nil)
        XCTAssertFalse(runtime.demand.active)
        XCTAssertTrue(runtime.history.isEmpty)
    }

    func testPopupsPinOnlyTheirOwnDisplayUntilTheLastOneCloses() {
        let runtime = PomniShellRuntime()
        let first = Monitor.ID(displayId: 1)
        let second = Monitor.ID(displayId: 2)
        let drawer = UUID()
        let monitor = UUID()
        var updates = 0
        runtime.onPopupChange = { updates += 1 }
        runtime.setPopup(drawer, on: first)
        runtime.setPopup(monitor, on: first)
        runtime.setPopup(drawer, on: nil)
        XCTAssertTrue(runtime.hasPopup(on: first))
        XCTAssertFalse(runtime.hasPopup(on: second))
        runtime.setPopup(monitor, on: nil)
        XCTAssertFalse(runtime.hasPopup(on: first))
        XCTAssertEqual(updates, 4)
        runtime.setPopup(drawer, on: second)
        runtime.removePopups(on: second)
        XCTAssertFalse(runtime.hasPopup(on: second))
    }

    func testNativeSamplerPublishesOnlyRequestedMetricsAndClearsWhenHidden() async throws {
        let layout = try XCTUnwrap(SettingsDocument(Data(
            "pomniShell: {profiles: {default: {leading: [monitor]}}}".utf8
        )).export.pomniShell?.activeLayout)
        let runtime = PomniShellRuntime()
        runtime.configure(.init(layouts: [layout]))
        for _ in 0 ..< 100 where runtime.history.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let sample = try XCTUnwrap(runtime.history.first)
        let memory = try XCTUnwrap(sample.memory)
        XCTAssertTrue((0 ... 1).contains(memory))
        XCTAssertNil(sample.down)
        XCTAssertNil(sample.battery)
        let drawer = UUID()
        runtime.setPopup(drawer, on: Monitor.ID(displayId: 1), readings: .init(items: ["battery"], layout: layout))
        XCTAssertTrue(runtime.demand.battery)
        runtime.setPopup(drawer, on: nil)
        XCTAssertFalse(runtime.demand.battery)
        XCTAssertEqual(runtime.history.first, sample)
        runtime.configure(.init(layouts: []))
        XCTAssertTrue(runtime.history.isEmpty)
        var sampler = PomniReadings.Sampler()
        XCTAssertEqual(sampler.sample(.init(layouts: [])), PomniReadings())
    }

    func testIslandHasAnIntrinsicSizeBeforePresentation() throws {
        _ = NSApplication.shared
        let layout = try XCTUnwrap(shell().activeLayout)
        let island = try XCTUnwrap(layout.island)
        let view = NSHostingView(rootView: PomniIslandView(
            island: island, layout: layout,
            focus: PomniFocus(projection: .init(items: [], scratchpads: [])),
            runtime: PomniShellRuntime(), monitor: Monitor.ID(displayId: 1)
        ))
        XCTAssertGreaterThan(view.fittingSize.width, 124)
        XCTAssertGreaterThanOrEqual(view.fittingSize.height, 30)
    }

    func testClocksOnlyTickEverySecondForVisibleSeconds() {
        XCTAssertEqual(PomniClock.interval(for: nil), 60)
        XCTAssertEqual(PomniClock.interval(for: "'Sam''s time' HH:mm"), 60)
        XCTAssertEqual(PomniClock.interval(for: "HH:mm:ss"), 1)
        XCTAssertEqual(PomniClock.interval(for: "HH:mm:ss.SSS"), 1)
        XCTAssertEqual(PomniClock.interval(for: "A"), 1)
    }

    func testTrafficIgnoresNewDisappearingAndResetInterfaces() throws {
        typealias Traffic = PomniReadings.Traffic
        let last: [String: Traffic] = ["en0": .init(received: 30, sent: 40), "en1": .init(received: 8, sent: 6)]
        let now: [String: Traffic] = [
            "en0": .init(received: 530, sent: 84),
            "en1": .init(received: 0, sent: 2),
            "en2": .init(received: 10000, sent: 8000)
        ]
        let rates = try XCTUnwrap(Traffic.rates(from: last, to: now, elapsed: 2))
        XCTAssertEqual(rates.down, 250)
        XCTAssertEqual(rates.up, 22)
        XCTAssertNil(Traffic.rates(from: [:], to: now, elapsed: 2))
        XCTAssertNil(Traffic.rates(from: last, to: [:], elapsed: 2))
        XCTAssertNil(Traffic.rates(from: last, to: now, elapsed: 0))
    }

    func testFocusIsIndependentOfWorkspaceChipsAndUsesLiteralDisplayData() throws {
        let yaml = "pomniShell: {profiles: {default: {leading: [focus]}}}"
        let layout = try XCTUnwrap(SettingsDocument(Data(yaml.utf8)).export.pomniShell?.activeLayout)
        let item = WorkspaceBarItem(
            id: UUID(),
            name: "{app}",
            rawName: "1",
            isFocused: true,
            tiledWindows: [],
            floatingWindows: []
        )
        let snapshot = WorkspaceBarSnapshot(
            projection: .init(items: [item], scratchpads: []), showLabels: true, layout: layout,
            showSystemStatsButton: false, backgroundOpacity: 0.8, barHeight: 24, accentColor: nil, textColor: nil
        )
        XCTAssertTrue(snapshot.items.isEmpty)
        XCTAssertEqual(snapshot.focus.render("Now {workspace} {title}"), "Now {app} ")
        XCTAssertEqual(snapshot.replacingScratchpads([]).focus, snapshot.focus)
    }

    func testIslandAvoidsTopBarAndStaysInsideSecondaryDisplay() {
        let visible = CGRect(x: -1000, y: 100, width: 1000, height: 700)
        let frame = PomniIslandHost.frame(size: CGSize(width: 1500, height: 30), visible: visible, topBarBottom: 752)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.midX, visible.midX)
        XCTAssertEqual(frame.maxY, 746)
    }

    func testIconArtworkLeavesRoomForFocusWithoutShrinkingClickTargets() {
        XCTAssertEqual(WorkspaceBarIconMetrics(itemHeight: 20).window, 14)
        let tall = WorkspaceBarIconMetrics(itemHeight: 36)
        XCTAssertEqual(tall.window, 22)
        XCTAssertEqual(tall.windowTarget, 34)
        XCTAssertEqual(tall.menu, 24)
        XCTAssertEqual(tall.symbol, 20)
        for height in 16 ... 64 {
            let icons = WorkspaceBarIconMetrics(itemHeight: CGFloat(height))
            XCTAssertLessThanOrEqual(icons.window * 1.1, icons.windowTarget)
            XCTAssertLessThanOrEqual(icons.menu, CGFloat(height))
            XCTAssertLessThanOrEqual(icons.symbol, icons.menu)
            XCTAssertGreaterThanOrEqual(icons.windowTarget, max(20, CGFloat(height - 2)))
        }
    }

    func testNativeMenuAndLauncherButtonsKeepTheirFullFrame() {
        _ = NSApplication.shared
        for height: CGFloat in [16, 20, 28, 36, 44] {
            for item: WorkspaceBarLayout.Item in [.appleMenu, .appMenu, .launcher] {
                let button = WorkspaceBarActionButton(
                    item: item, itemHeight: height, textColor: nil, bundleID: nil, onLaunch: {}
                )
                let view = NSHostingView(rootView: button)
                XCTAssertEqual(view.fittingSize, CGSize(width: height, height: height), item.rawValue)
            }
        }
    }

    func testMonitorControlUsesAvailableHeightEvenWithCompactGraphs() throws {
        _ = NSApplication.shared
        let layout = try XCTUnwrap(shell().activeLayout)
        let widget = try XCTUnwrap(layout.widget("load"))
        for height: CGFloat in [16, 20, 36] {
            let view = NSHostingView(rootView: PomniMonitorView(widget: widget, layout: layout, height: height))
            XCTAssertGreaterThanOrEqual(view.fittingSize.height, max(height, 20))
        }
    }

    func testHorizontalAndVerticalBarsMeasureWithoutStartingServices() throws {
        _ = NSApplication.shared
        let layout = try XCTUnwrap(shell().activeLayout)
        for orientation: WorkspaceBarOrientation in [.horizontal, .vertical] {
            let snapshot = WorkspaceBarSnapshot(
                projection: .init(items: [], scratchpads: []), showLabels: true, layout: layout,
                showSystemStatsButton: false, backgroundOpacity: 0.8, barHeight: 26,
                accentColor: nil, textColor: nil, orientation: orientation
            )
            let view = NSHostingView(rootView: WorkspaceBarMeasurementView(snapshot: snapshot))
            let size = view.fittingSize
            XCTAssertGreaterThan(orientation.isVertical ? size.height : size.width, 200)
            XCTAssertEqual(orientation.isVertical ? size.width : size.height, 26, accuracy: 1)
        }
    }
}
