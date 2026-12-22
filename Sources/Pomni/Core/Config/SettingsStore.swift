// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import PomniIPC

@MainActor @Observable
final class SettingsStore {
    nonisolated static let defaultExport = SettingsExport.defaults()
    let focus = FocusSettings()
    let pointer = PointerSettings()
    let monitors = MonitorConfigurationSettings()
    let gaps = GapSettings()
    let niri = NiriSettings()
    let gestures = GestureSettings()
    let workspaceBar = WorkspaceBarSettings()
    let workspaces = WorkspaceSettings()

    private let persistence: SettingsFilePersistence
    let runtimeState: RuntimeStateStore
    private let autosaveEnabled: Bool
    private(set) var isApplyingExport = false
    @ObservationIgnored private var lastEffectiveTrackpadAvailability: Bool?
    @ObservationIgnored private(set) var layoutConfigurationRevision: UInt64 = 0

    var onIPCEnabledChanged: (@MainActor (Bool) -> Void)?
    var onSlideWorkspaceSwitchesChanged: (@MainActor () -> Void)?
    var onShowSecureInputExplanationChanged: (@MainActor (Bool) -> Void)?
    var onExternalSettingsReloaded: (@MainActor () -> Void)?
    var onConfirmedSettingsEdit: (@MainActor () -> Void)?
    var onConfigNoticeChanged: (@MainActor () -> Void)?
    var onTrackpadGestureAvailabilityChanged: (@MainActor (Bool) -> Void)?
    var onPointerSettingsChanged: (@MainActor () -> Void)?
    var onDynamicHotkeysChanged: (@MainActor () -> Void)?
    var liveWorkspaceNamesForHotkeys: (@MainActor () -> [String])?
    @ObservationIgnored var lastDynamicHotkeys: (inputs: DynamicHotkeyInputs, result: [HotkeyBinding])?
    private(set) var configNotice: SettingsConfigNotice?
    private(set) var settingsFileIsManaged = false

    var hotkeysEnabled = SettingsStore.defaultExport.hotkeysEnabled {
        didSet { scheduleSave() }
    }

    let overview = OverviewSettings()
    var hotkeyBindings = SettingsStore.defaultExport.hotkeyBindings {
        didSet { scheduleSave() }
    }

    private var hyperKeyModifiersStorage = SettingsStore.defaultExport.hyperKeyModifiers

    var hyperKeyModifiers: HyperKeyModifiers {
        get { hyperKeyModifiersStorage }
        set { applyHyperKeyModifiers(newValue) }
    }

    private func applyHyperKeyModifiers(_ newValue: HyperKeyModifiers) {
        guard newValue != hyperKeyModifiersStorage else { return }
        let retargeted = HotkeyBindingRegistry.retargetingHyperChords(hotkeyBindings, to: newValue)
        hyperKeyModifiersStorage = newValue
        hotkeyBindings = retargeted
        scheduleSave()
    }

    private static let defaultRuleSet = EffectiveAppRules(configured: SettingsStore.defaultExport.appRules)
    @ObservationIgnored private(set) var ruleSet = SettingsStore.defaultRuleSet

    var appRules = SettingsStore.defaultExport.appRules {
        didSet {
            if appRules != oldValue { ruleSet.setConfiguredRules(appRules) }
            scheduleSave()
        }
    }

    var preventSleepEnabled = SettingsStore.defaultExport.preventSleepEnabled {
        didSet { scheduleSave() }
    }

    var tileSettingsWindow = SettingsStore.defaultExport.tileSettingsWindow {
        didSet { scheduleSave() }
    }

    var ipcEnabled = SettingsStore.defaultExport.ipcEnabled {
        didSet { saveChange(\.ipcEnabled, from: oldValue) { onIPCEnabledChanged?($0) } }
    }

    let statusBar = StatusBarSettings()

    let hiddenBar = HiddenBarSettings()

    var animationsEnabled = SettingsStore.defaultExport.animationsEnabled {
        didSet { scheduleSave() }
    }

    var animationSpeed = SettingsStore.defaultExport.animationSpeed {
        didSet {
            let normalized = AnimationSpeed.normalized(animationSpeed)
            guard animationSpeed == normalized else {
                animationSpeed = normalized
                return
            }
            scheduleSave()
        }
    }

    var slideWorkspaceSwitches = SettingsStore.defaultExport.slideWorkspaceSwitches {
        didSet { saveChange(\.slideWorkspaceSwitches, from: oldValue) { _ in onSlideWorkspaceSwitchesChanged?() } }
    }

    var slideWorkspaceSwitchesUntracked: Bool {
        _slideWorkspaceSwitches
    }

    var workspaceSlideDirection = SettingsStore.defaultExport.workspaceSlideDirection {
        didSet { scheduleSave() }
    }

    var showSecureInputExplanation = SettingsStore.defaultExport.showSecureInputExplanation {
        didSet {
            saveChange(\.showSecureInputExplanation, from: oldValue) { onShowSecureInputExplanationChanged?($0) }
        }
    }

    var tabRailAppIcons = SettingsStore.defaultExport.tabRailAppIcons {
        didSet { scheduleSave() }
    }

    var tabRailMode = SettingsStore.defaultExport.tabRailMode {
        didSet { scheduleSave() }
    }

    var tabRailModeUntracked: TabRailMode {
        _tabRailMode
    }

    init(
        persistence: SettingsFilePersistence = SettingsFilePersistence(),
        runtimeState: RuntimeStateStore = RuntimeStateStore(),
        autosaveEnabled: Bool = true
    ) {
        self.persistence = persistence
        self.runtimeState = runtimeState
        self.autosaveEnabled = autosaveEnabled

        focus.onChange = { [weak self] in self?.scheduleSave() }
        pointer.onChange = { [weak self] in self?.pointerSettingsDidChange() }
        monitors.onChange = { [weak self] in self?.scheduleSave() }
        gaps.onChange = { [weak self] in self?.layoutConfigurationDidChange() }
        niri.onChange = { [weak self] in self?.scheduleSave() }
        gestures.onChange = { [weak self] in
            self?.pointerSettingsDidChange()
            self?.notifyTrackpadAvailabilityIfChanged()
        }
        workspaceBar.onChange = { [weak self] in self?.layoutConfigurationDidChange() }
        workspaces.onChange = { [weak self] in self?.workspacesDidChange(configuredNamesChanged: $0) }
        overview.onChange = { [weak self] in
            self?.scheduleSave()
            self?.notifyTrackpadAvailabilityIfChanged()
        }
        scheduleSaveOnPlainTableChanges()
        lastEffectiveTrackpadAvailability = effectiveTrackpadGesturesEnabled

        let outcome = persistence.loadOutcome()
        transitionConfigNotice(to: outcome.notice)
        applyExport(outcome.export ?? SettingsExport.defaults())
        persistence.recordAppliedExport(toExport())
        settingsFileIsManaged = persistence.isManaged
        persistence.setExternalChangeHandler { [weak self] outcome in
            self?.handleExternalReload(outcome)
        }
        persistence.setSaveNoticeHandler { [weak self] notice in
            self?.transitionConfigNotice(to: notice)
        }
    }

    var settingsFileURL: URL {
        persistence.fileURL
    }

    var settingKeySources: SettingsDocument.KeySources? {
        persistence.keySources
    }

    var settingsWritesBlocked: Bool {
        persistence.settingsWritesBlocked
    }
}

extension SettingsStore {
    func permitsCenterFocusedColumnEdit() -> Bool {
        !settingsWritesBlocked
    }

    func recordFailedIPCStart() {
        persistence.retainFailedIPCState()
        ipcEnabled = false
    }

    func ensureSettingsFileAvailable() throws {
        if let outcome = try persistence.createSettingsFileIfMissing() {
            handleExternalReload(outcome)
        }
    }

    func reloadConfigFromDisk() {
        guard let outcome = persistence.reloadOutcomeIfChanged() else { return }
        handleExternalReload(outcome)
    }

    func commitSettingsDraft(_ draft: SettingsExport, verifyUnchanged: Bool = false) throws {
        let changesSettings = draft != toExport()
        guard changesSettings || verifyUnchanged else { return }
        try persistence.saveImmediately(draft, staged: true)
        guard changesSettings else { return }
        transitionConfigNotice(to: nil)
        applyExport(draft)
        persistence.recordAppliedExport(toExport())
        onConfirmedSettingsEdit?()
    }

    func flushNow() {
        if autosaveEnabled {
            persistence.flushNow()
        } else {
            persistence.save(toExport())
        }
        runtimeState.flushNow()
    }

    private func handleExternalReload(_ outcome: SettingsFileLoadOutcome) {
        transitionConfigNotice(to: outcome.notice)
        settingsFileIsManaged = persistence.isManaged
        guard let export = outcome.export else { return }
        applyExport(export)
        persistence.recordAppliedExport(toExport())
        onExternalSettingsReloaded?()
    }

    private func transitionConfigNotice(to notice: SettingsConfigNotice?) {
        guard notice != configNotice else { return }
        configNotice = notice
        onConfigNoticeChanged?()
    }

    private func saveChange(_ setting: KeyPath<SettingsStore, Bool>, from oldValue: Bool, _ onChange: (Bool) -> Void) {
        let enabled = self[keyPath: setting]
        guard oldValue != enabled else { return }
        scheduleSave()
        if self[keyPath: setting] == enabled { onChange(enabled) }
    }

    func scheduleSave() {
        guard autosaveEnabled, !isApplyingExport else { return }
        persistence.scheduleSave(toExport())
    }
}

extension SettingsStore {
    private func layoutConfigurationDidChange() {
        layoutConfigurationRevision &+= 1
        scheduleSave()
    }

    func applyExport(_ export: SettingsExport) {
        let trackpadGesturesWereAvailable = effectiveTrackpadGesturesEnabled
        isApplyingExport = true
        defer {
            isApplyingExport = false
            let trackpadGesturesAreAvailable = effectiveTrackpadGesturesEnabled
            lastEffectiveTrackpadAvailability = trackpadGesturesAreAvailable
            if trackpadGesturesWereAvailable != trackpadGesturesAreAvailable {
                onTrackpadGestureAvailabilityChanged?(trackpadGesturesAreAvailable)
            }
        }

        hotkeysEnabled = export.hotkeysEnabled
        focus.apply(export.focus)
        pointer.apply(export.mouseWarp)
        monitors.routingMode = export.routing.mode
        monitors.arrangements = export.routing.arrangements
        monitors.ranking = MonitorRanking.normalized(export.monitorRanking)
        gaps.apply(export.gaps)

        niri.apply(export.niri, baseline: SettingsStore.defaultExport.niri)

        workspaces.configurations = WorkspaceSettings.normalizedConfigurations(export.workspaceConfigurations)
        workspaces.applyBehavior(from: export)

        overview.apply(export.overview, baseline: SettingsStore.defaultExport.overview)

        hyperKeyModifiersStorage = export.hyperKeyModifiers
        KeySymbolMapper.setHyperKeyModifiers(export.hyperKeyModifiers)
        hotkeyBindings = withDynamicHotkeys(export.hotkeyBindings)

        workspaceBar.pomniShell = export.pomniShell
        workspaceBar.applyIdentity(export.workspaceBar)
        workspaceBar.applyAppearance(export.workspaceBar, monitorOverrides: export.monitorBarSettings)

        appRules = export.appRules
        niri.monitorOverrides = export.monitorNiriSettings
        gaps.monitorOverrides = export.monitorGapSettings.filter(\.hasOverrides)

        applyServiceSettings(export)
    }

    private func pointerSettingsDidChange() {
        scheduleSave()
        onPointerSettingsChanged?()
    }

    private func notifyTrackpadAvailabilityIfChanged() {
        guard !isApplyingExport else { return }
        let available = effectiveTrackpadGesturesEnabled
        guard available != lastEffectiveTrackpadAvailability else { return }
        lastEffectiveTrackpadAvailability = available
        onTrackpadGestureAvailabilityChanged?(available)
    }
}

extension SettingsStore {
    func scheduleSaveOnPlainTableChanges() {
        statusBar.onChange = { [weak self] in self?.scheduleSave() }
        hiddenBar.onChange = { [weak self] in self?.scheduleSave() }
    }
}

extension SettingsStore {
    var appRulesRevision: UInt64 {
        ruleSet.revision
    }

    var effectiveAppRules: [AppRule] {
        ruleSet.effective
    }
}

extension SettingsStore {
    var runtimeStateDirectory: URL {
        runtimeState.directoryURL
    }

    func loadPersistedWindowRestoreCatalog() -> PersistedWindowRestoreCatalog {
        runtimeState.windowRestoreCatalog ?? .empty
    }

    func savePersistedWindowRestoreCatalog(_ catalog: PersistedWindowRestoreCatalog) {
        runtimeState.windowRestoreCatalog = catalog.entries.isEmpty ? nil : catalog
    }
}

extension SettingsStore {
    func toExport() -> SettingsExport {
        var export = SettingsExport(
            hotkeysEnabled: hotkeysEnabled,
            focus: focus.export(),
            mouseWarp: pointer.export(),
            routing: monitors.export(),
            monitorRanking: monitors.ranking,
            gaps: gaps.export(),
            niri: niri.export(),
            workspaceConfigurations: workspaces.configurations,
            overview: overview.export(),
            hotkeyBindings: hotkeyBindings,
            hyperKeyModifiers: hyperKeyModifiers,
            workspaceBar: workspaceBar.export(),
            pomniShell: workspaceBar.pomniShell,
            monitorBarSettings: workspaceBar.monitorOverrides,
            appRules: appRules,
            monitorNiriSettings: niri.monitorOverrides,
            monitorGapSettings: gaps.monitorOverrides.filter(\.hasOverrides),
            preventSleepEnabled: preventSleepEnabled,
            ipcEnabled: ipcEnabled,
            gestures: gestures.export(),
            statusBar: statusBar.export(),
            hiddenBar: hiddenBar.export(),
            animationsEnabled: animationsEnabled,
            animationSpeed: animationSpeed,
            slideWorkspaceSwitches: slideWorkspaceSwitches,
            showSecureInputExplanation: showSecureInputExplanation
        )
        workspaces.exportBehavior(into: &export)
        exportWindowBehavior(into: &export)
        return export
    }

    private func exportWindowBehavior(into export: inout SettingsExport) {
        export.tabRailAppIcons = tabRailAppIcons
        export.tabRailMode = tabRailMode
        export.tileSettingsWindow = tileSettingsWindow
        export.workspaceSlideDirection = workspaceSlideDirection
    }

    func applyServiceSettings(_ export: SettingsExport) {
        preventSleepEnabled = export.preventSleepEnabled
        tileSettingsWindow = export.tileSettingsWindow
        ipcEnabled = export.ipcEnabled
        gestures.apply(export.gestures)
        statusBar.apply(export.statusBar)
        hiddenBar.apply(export.hiddenBar)
        animationsEnabled = export.animationsEnabled
        animationSpeed = export.animationSpeed
        slideWorkspaceSwitches = export.slideWorkspaceSwitches
        workspaceSlideDirection = export.workspaceSlideDirection
        showSecureInputExplanation = export.showSecureInputExplanation

        tabRailAppIcons = export.tabRailAppIcons
        tabRailMode = export.tabRailMode
    }
}

extension SettingsStore {
    var effectiveTrackpadGesturesEnabled: Bool {
        gestures.scrollEnabled || gestures.workspaceSwipeEnabled ||
            (gestures.overviewGestureEnabled && overview.enabled) ||
            gestures.windowMoveEnabled || gestures.windowResizeEnabled
    }

    func updateGestureSettings(
        _ candidate: SettingsExport.Gestures,
        monitors: [Monitor]
    ) -> TrackpadGestureConflict? {
        var disabledCandidate = gestures.export()
        disabledCandidate.scrollEnabled = disabledCandidate.scrollEnabled && candidate.scrollEnabled
        disabledCandidate.workspaceSwipeEnabled = disabledCandidate.workspaceSwipeEnabled && candidate
            .workspaceSwipeEnabled
        disabledCandidate.overviewGestureEnabled =
            (disabledCandidate.overviewGestureEnabled ?? false) && (candidate.overviewGestureEnabled ?? false)
        disabledCandidate.windowMoveEnabled =
            (disabledCandidate.windowMoveEnabled ?? false) && (candidate.windowMoveEnabled ?? false)
        disabledCandidate.windowResizeEnabled =
            (disabledCandidate.windowResizeEnabled ?? false) && (candidate.windowResizeEnabled ?? false)
        if candidate != disabledCandidate,
           let conflict = GestureSettingsValidation.conflict(
               gestures: candidate,
               monitors: monitors
           )
        {
            return conflict
        }
        gestures.apply(candidate)
        return nil
    }
}

extension SettingsStore {
    func isCommandFeatureEnabled(_ command: HotkeyCommand) -> Bool {
        switch command {
        case .presentation(.overview): overview.enabled
        default: true
        }
    }

    func updateBinding(for commandId: String, newBinding: KeyBinding) {
        updateTrigger(for: commandId, newTrigger: newBinding.isUnassigned ? .unassigned : .chord(newBinding))
    }

    func updateTrigger(for commandId: String, newTrigger: HotkeyTrigger) {
        guard let index = hotkeyBindings.firstIndex(where: { $0.id == commandId }) else { return }
        hotkeyBindings[index] = HotkeyBinding(
            id: hotkeyBindings[index].id,
            command: hotkeyBindings[index].command,
            trigger: newTrigger,
            modeKey: hotkeyBindings[index].modeKey
        )
    }

    func updateModeKey(for commandId: String, newModeKey: KeyBinding?) {
        guard let index = hotkeyBindings.firstIndex(where: { $0.id == commandId }) else { return }
        guard !hotkeyBindings[index].command.isPresentationLocal else { return }
        hotkeyBindings[index].modeKey = HotkeyBindingRegistry.canonicalizeModeKey(newModeKey)
    }

    func clearBinding(for commandId: String) {
        updateBinding(for: commandId, newBinding: .unassigned)
    }

    func resetBindings(for commandId: String) {
        guard let defaultBinding = HotkeyBindingRegistry.defaultBinding(for: commandId),
              let index = hotkeyBindings.firstIndex(where: { $0.id == commandId })
        else { return }
        hotkeyBindings[index] = defaultBinding
    }

    func findConflicts(for trigger: HotkeyTrigger, excluding commandId: String) -> [HotkeyBinding] {
        if let command = HotkeyBindingRegistry.command(for: commandId), command.isPresentationLocal {
            return PresentationShortcuts.overlappingLocals(for: trigger, command: command, in: hotkeyBindings)
        }
        return hotkeyBindings.filter { row in
            row.id != commandId && !row.command.isPresentationLocal && row.binding.conflicts(with: trigger)
        }
    }
}

struct DynamicHotkeyInputs: Equatable {
    let bindings: [HotkeyBinding]
    let workspaceNames: Set<String>
    let bundleIDs: Set<String>
}

extension SettingsStore {
    func resetHotkeysToDefaults() {
        hyperKeyModifiers = SettingsStore.defaultExport.hyperKeyModifiers
        hotkeyBindings = withDynamicHotkeys(HotkeyBindingRegistry.defaults())
    }

    func withDynamicHotkeys(_ bindings: [HotkeyBinding]) -> [HotkeyBinding] {
        let workspaceNames = workspaces.configuredNames() + (liveWorkspaceNamesForHotkeys?() ?? [])
        let bundleIDs: [String] = []
        let inputs = DynamicHotkeyInputs(
            bindings: bindings,
            workspaceNames: Set(workspaceNames),
            bundleIDs: Set(bundleIDs)
        )
        if let lastDynamicHotkeys, lastDynamicHotkeys.inputs == inputs { return lastDynamicHotkeys.result }
        let result = HotkeyBindingRegistry.reconcilingOpenAppBindings(
            HotkeyBindingRegistry.reconcilingWorkspaceNumberBindings(bindings, workspaceNames: workspaceNames),
            bundleIDs: bundleIDs
        )
        lastDynamicHotkeys = (inputs, result)
        return result
    }

    func workspacesDidChange(configuredNamesChanged: Bool) {
        if configuredNamesChanged { reconcileDynamicHotkeys() }
        scheduleSave()
    }

    func reconcileDynamicHotkeys() {
        let reconciled = withDynamicHotkeys(hotkeyBindings)
        if reconciled != hotkeyBindings {
            hotkeyBindings = reconciled
            if !isApplyingExport {
                onDynamicHotkeysChanged?()
            }
        }
    }
}
