// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import SwiftUI

struct HotkeySettingsView: View {
    @Bindable var settings: SettingsStore
    @Bindable var controller: WMController
    @Environment(SettingsNavigationModel.self) private var navigation
    @State private var recordingTarget: HotkeyRecordingTarget?
    @State private var conflictAlert: ConflictAlert?
    @State private var captureRejection: String?
    @State private var hyperTriggerError: String?
    @State private var searchText: String = ""
    @State private var confirmsResetToDefaults = false
    @State private var inputMonitoringStatus = HotkeyInputMonitoringStatus(
        granted: HotkeyCenter.inputMonitoringAccessGranted()
    )

    var body: some View {
        let globalBindings = controller.hotkeys.configuration.bindings
        let presentationShortcuts = controller.presentationShortcuts()
        let groups = HotkeySettingsDisplayModel.search(
            searchText, bindings: settings.hotkeyBindings, presentationShortcuts: presentationShortcuts
        )
        let shiftedCharacters = SecureInputShortcutRisk.currentLayoutShiftedCharacters()
        let hotkeyMouseButtons = OverviewInputSettingsValidation.hotkeyMouseButtons(settings.hotkeyBindings)
        let modeKeyFailures = KeyboardModeTable(
            bindings: settings.hotkeyBindings.filter { !$0.command.isPresentationLocal }
        ).failures
        let modeLeaderAssigned = Self.hasAssignedModeLeader(settings.hotkeyBindings)
        HotkeySettingsPage(
            subtitle: "Search commands, edit shortcuts, and resolve conflicts."
        ) {
            Section("Controls") {
                LabeledContent("System Hyper Trigger") {
                    Picker("System Hyper Trigger", selection: systemHyperTriggerBinding) {
                        Text("None").tag(SystemHyperTrigger.none)
                        ForEach(SystemHyperTrigger.selectableKeyCodes, id: \.self) { code in
                            Text(KeySymbolMapper.keyName(code)).tag(SystemHyperTrigger.key(code))
                        }
                        ForEach(SystemHyperTrigger.selectableMouseButtons, id: \.self) { button in
                            Text("Mouse Button \(button)").tag(SystemHyperTrigger.mouseButton(button))
                                .disabled(
                                    settings.overview.mouseButton == button || hotkeyMouseButtons.contains(button)
                                )
                        }
                    }
                    .id("System Hyper Trigger")
                    .labelsHidden()
                    .frame(minWidth: 160)
                    .onChange(of: settings.systemHyperTrigger) { _, _ in
                        controller.updateHotkeyBindings(settings.hotkeyBindings, force: true)
                    }
                    .accessibilityLabel("System Hyper trigger")
                    .accessibilityValue(settings.systemHyperTrigger.humanReadableString)
                }
                if let hyperTriggerError {
                    SettingsCaption(hyperTriggerError)
                }
                if let triggerFailure = controller.systemHyperTriggerFailure {
                    SettingsCaption(systemHyperTriggerFailureMessage(triggerFailure))
                }
                SettingsCaption(
                    "Hold this key or button for \(settings.hyperKeyModifiers.symbolsString) (Hyper). Choose None if another app provides Hyper."
                )

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        Text("Hyper Key Modifiers").fixedSize()
                        Spacer(minLength: 16)
                        hyperModifierToggles
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Hyper Key Modifiers")
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                            GridRow {
                                hyperModifierToggle("⌃ Control", flag: UInt32(controlKey))
                                hyperModifierToggle("⌥ Option", flag: UInt32(optionKey))
                            }
                            GridRow {
                                hyperModifierToggle("⇧ Shift", flag: UInt32(shiftKey))
                                hyperModifierToggle("⌘ Command", flag: UInt32(cmdKey))
                            }
                        }
                    }
                }
                .id("Hyper Key Modifiers")
                .onChange(of: settings.hyperKeyModifiers) { _, _ in
                    controller.updateHotkeyBindings(settings.hotkeyBindings, force: true)
                }
                SettingsCaption("Unchecked modifiers can be combined with Hyper in shortcuts.")

                LabeledContent("Input Monitoring") {
                    HStack(spacing: 10) {
                        Text(inputMonitoringStatus.displayText)
                            .foregroundStyle(inputMonitoringStatus == .granted ? Color.secondary : Color.orange)
                        if inputMonitoringStatus != .granted {
                            Button("Request Permission") {
                                refreshInputMonitoringStatus(requestIfNeeded: true)
                            }
                        } else if let url = LaunchPermissionKind.inputMonitoring.settingsURL {
                            Link("Open System Settings", destination: url)
                        }
                    }
                }
                .id("Input Monitoring")

                Toggle("Pause Palette Paste During Secure Input", isOn: $settings.pausePalettePasteDuringSecureInput)
                    .id("Pause Palette Paste During Secure Input")
                SettingsCaption(
                    "While macOS Secure Input is on, the command palette doesn’t paste clipboard entries. Turn off if an app holds Secure Input in the background. Keyboard modes and shortcuts marked “Paused during Secure Input” stay paused either way."
                )

                Toggle("Automatically Show Secure Input Explanation", isOn: $settings.showSecureInputExplanation)
                    .id("Automatically Show Secure Input Explanation")

                LabeledContent("Defaults") {
                    Button("Reset to Defaults", role: .destructive) {
                        confirmsResetToDefaults = true
                    }
                    .id("Reset to Defaults")
                }
            }
            .id("Controls")

            keyboardModesSection

            Section("Shortcuts") {
                LabeledContent("Search") {
                    HStack(spacing: 8) {
                        TextField("Command, shortcut, or scope", text: $searchText)
                            .id("Command, shortcut, or scope")
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Search hotkeys")

                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Label("Clear search", systemImage: "xmark.circle.fill")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .help("Clear search")
                            .accessibilityLabel("Clear hotkey search")
                        }
                    }
                }

                SettingsCaption(
                    "Click a shortcut, then press keys or an extra mouse button. Buttons used by System Hyper or Overview must be unassigned there first."
                )
                SettingsCaption(HotkeyBindingRow.secureInputTip)

                if groups.isEmpty {
                    Text("No matching hotkeys.")
                        .foregroundStyle(.secondary)
                }
            }
            .id("Shortcuts")
        } results: {
            ForEach(groups) { group in
                Section(group.category.localizedDisplayName) {
                    ForEach(group.bindings) { binding in
                        let isLocal = binding.command.isPresentationLocal
                        HotkeyBindingRow(
                            binding: binding,
                            recordingTarget: $recordingTarget,
                            failureReason: controller.hotkeyRegistrationFailures[binding.command],
                            modeKeyFailure: modeKeyFailures[binding.command],
                            showsModeKey: !isLocal && KeyboardModeTable
                                .isEligible(binding.command) && (modeLeaderAssigned || binding.modeKey != nil),
                            pausedDuringSecureInput: !isLocal && SecureInputShortcutRisk.isPaused(
                                binding.binding,
                                hyperTriggerConfigured: settings.systemHyperTrigger != .none,
                                hyperModifiers: settings.hyperKeyModifiers.carbonMask,
                                shiftedCharacters: shiftedCharacters
                            ),
                            resolvedDefaultLabel: binding.binding == .presentationDefault
                                ? presentationShortcuts.label(for: binding.command) : nil,
                            shortcutNotes: presentationShortcuts.notes(for: binding, globalBindings: globalBindings),
                            isHyperActive: {
                                controller.isHyperTriggerActive
                            },
                            onStartChordRecording: startChordRecording,
                            onChordCaptured: handleChordCaptured,
                            onCancelRecording: cancelRecording,
                            onClearBinding: clearBinding,
                            onResetBindings: resetBindings,
                            onSetSide: setSide,
                            onModeKeyCaptured: handleModeKeyCaptured,
                            onClearModeKey: clearModeKey
                        )
                    }
                }
            }
        }
        .onChange(of: navigation.route, initial: true) { _, route in
            guard route.section == .hotkeys, let id = route.itemID else { return }
            if let binding = settings.hotkeyBindings.first(where: { $0.id == id }) {
                searchText = binding.command.displayName
            } else if let spec = ActionCatalog.spec(for: id) {
                searchText = spec.title
            }
        }
        .onAppear {
            inputMonitoringStatus = HotkeyInputMonitoringStatus(
                granted: HotkeyCenter.inputMonitoringAccessGranted()
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let granted = HotkeyCenter.inputMonitoringAccessGranted()
            if granted != (inputMonitoringStatus == .granted) {
                inputMonitoringStatus = HotkeyInputMonitoringStatus(granted: granted)
                controller.updateHotkeyBindings(settings.hotkeyBindings, force: true)
            }
        }
        .onChange(of: recordingTarget) { _, _ in
            syncHotkeyRecordingState()
        }
        .onDisappear {
            guard isRecordingOrDrafting else { return }
            cancelRecording()
            controller.setHotkeysEnabled(settings.hotkeysEnabled)
        }
        .modifier(HotkeyConflictAlerts(
            conflictAlert: $conflictAlert,
            captureRejection: $captureRejection,
            settings: settings,
            onReplaced: {
                controller.updateHotkeyBindings(settings.hotkeyBindings)
                cancelRecording()
            },
            onCancelled: cancelRecording
        ))
        .confirmationDialog("Reset all hotkeys?", isPresented: $confirmsResetToDefaults) {
            Button("Reset Hotkeys", role: .destructive) {
                settings.resetHotkeysToDefaults()
                controller.updateHotkeyBindings(settings.hotkeyBindings)
                cancelRecording()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All hotkey bindings will be restored to Pomni defaults.")
        }
    }

    private var isRecordingOrDrafting: Bool {
        recordingTarget != nil
    }
}

extension HotkeySettingsView {
    private func startChordRecording(for actionId: String) {
        recordingTarget = .chord(actionId)
    }

    private func systemHyperTriggerFailureMessage(_ failure: SystemHyperTriggerFailure) -> String {
        switch failure {
        case .eventTapUnavailable:
            "System Hyper could not capture input. If this continues, open Troubleshooting to retry."
        case .capsLockRemapUnavailable:
            "System Hyper trigger is unavailable: Caps Lock remapping failed."
        }
    }

    private func handleChordCaptured(actionId: String, newTrigger: HotkeyTrigger) {
        handleTriggerCaptured(
            actionId: actionId,
            newTrigger: HotkeyBindingEditor.triggerKeepingSide(newTrigger, for: actionId, settings: settings)
        )
    }

    private func handleTriggerCaptured(actionId: String, newTrigger: HotkeyTrigger) {
        switch HotkeyBindingEditor.capture(newTrigger, for: actionId, settings: settings) {
        case .applied:
            controller.updateHotkeyBindings(settings.hotkeyBindings)
            cancelRecording()
        case let .conflict(alert):
            conflictAlert = alert
            cancelRecording()
        case let .rejected(message):
            captureRejection = message
            cancelRecording()
        }
    }

    private func clearBinding(actionId: String) {
        settings.clearBinding(for: actionId)
        controller.updateHotkeyBindings(settings.hotkeyBindings)
        cancelRecording()
    }

    private func resetBindings(actionId: String) {
        settings.resetBindings(for: actionId)
        controller.updateHotkeyBindings(settings.hotkeyBindings)
        cancelRecording()
    }

    private func setSide(actionId: String, side: ModifierSide) {
        guard let trigger = HotkeyBindingEditor.trigger(for: actionId, side: side, settings: settings) else { return }
        handleTriggerCaptured(actionId: actionId, newTrigger: trigger)
    }

    private func cancelRecording() {
        recordingTarget = nil
        syncHotkeyRecordingState()
    }

    @discardableResult
    private func refreshInputMonitoringStatus(requestIfNeeded: Bool) -> Bool {
        let preflightGranted = HotkeyCenter.inputMonitoringAccessGranted()
        let requestGranted: Bool
        if preflightGranted || !requestIfNeeded {
            requestGranted = false
        } else {
            requestGranted = HotkeyCenter.requestInputMonitoringAccess()
        }
        let status = HotkeySettingsDisplayModel.inputMonitoringStatus(
            preflightGranted: preflightGranted,
            requestIfNeeded: requestIfNeeded,
            requestGranted: requestGranted
        )
        inputMonitoringStatus = status
        controller.updateHotkeyBindings(settings.hotkeyBindings, force: true)
        return status == .granted
    }

    private func syncHotkeyRecordingState() {
        controller.setHotkeyRecordingActive(isRecordingOrDrafting)
    }

    private var systemHyperTriggerBinding: Binding<SystemHyperTrigger> {
        Binding(
            get: { settings.systemHyperTrigger },
            set: { trigger in
                do {
                    try settings.setSystemHyperTrigger(trigger)
                    hyperTriggerError = nil
                } catch {
                    hyperTriggerError = error.localizedDescription
                }
            }
        )
    }
}

extension HotkeySettingsView {
    private static let defaultPauseTimeoutChoices: [Double] = [60, 300, 900, 1800, 3600]

    static func pauseTimeoutSelection(_ seconds: Double?) -> Double? {
        SettingsExport.KeyboardModes(pauseTimeoutSeconds: seconds).pauseTimeout == nil ? nil : seconds
    }

    static func pauseTimeoutChoices(including seconds: Double?) -> [Double] {
        guard let current = pauseTimeoutSelection(seconds), !defaultPauseTimeoutChoices.contains(current) else {
            return defaultPauseTimeoutChoices
        }
        return (defaultPauseTimeoutChoices + [current]).sorted()
    }

    static func hasAssignedModeLeader(_ configured: [HotkeyBinding]) -> Bool {
        configured.contains {
            ($0.command == .keyboardMode(.beginPrefix) || $0.command == .keyboardMode(.toggleWindowMode))
                && !$0.binding.isUnassigned
        }
    }

    private var keyboardModesSection: some View {
        Section("Keyboard Modes") {
            LabeledContent("Pause Timeout") {
                Picker("Pause Timeout", selection: pauseTimeoutBinding) {
                    Text("Until Resumed").tag(Double?.none)
                    ForEach(
                        Self.pauseTimeoutChoices(including: settings.keyboardModes.pauseTimeoutSeconds),
                        id: \.self
                    ) { seconds in
                        Text(Duration.seconds(seconds).formatted(.units(
                            allowed: [.hours, .minutes, .seconds],
                            width: .wide
                        )))
                        .tag(Double?.some(seconds))
                    }
                }
                .labelsHidden()
                .frame(minWidth: 160)
            }
            .id("Pause Timeout")
            SettingsCaption(
                "While paused, only Pause or Resume Shortcuts and Leave Keyboard Mode keep working."
            )
            SettingsCaption(
                "In Prefix and Window mode, single keys run commands. After you give Begin Prefix or Enter or Leave Window Mode a shortcut, set mode keys beside the commands below. Needs Input Monitoring permission."
            )
        }
    }

    private var hyperModifierToggles: some View {
        HStack(spacing: 16) {
            hyperModifierToggle("⌃ Control", flag: UInt32(controlKey))
            hyperModifierToggle("⌥ Option", flag: UInt32(optionKey))
            hyperModifierToggle("⇧ Shift", flag: UInt32(shiftKey))
            hyperModifierToggle("⌘ Command", flag: UInt32(cmdKey))
        }
        .fixedSize()
    }

    private func hyperModifierToggle(_ title: String, flag: UInt32) -> some View {
        Toggle(title, isOn: Binding(
            get: { settings.hyperKeyModifiers.contains(flag) },
            set: { included in
                guard let updated = settings.hyperKeyModifiers.setting(flag, included: included) else { return }
                settings.hyperKeyModifiers = updated
            }
        ))
        .toggleStyle(.checkbox)
        .fixedSize()
        .disabled(
            settings.hyperKeyModifiers.contains(flag)
                && settings.hyperKeyModifiers.modifierCount <= HyperKeyModifiers.minimumModifierCount
        )
        .accessibilityLabel("Hyper includes \(title)")
    }

    private func handleModeKeyCaptured(actionId: String, trigger: HotkeyTrigger) {
        switch HotkeyBindingEditor.captureModeKey(trigger, for: actionId, settings: settings) {
        case .applied:
            controller.updateHotkeyBindings(settings.hotkeyBindings)
        case let .rejected(message):
            captureRejection = message
        case .conflict:
            break
        }
        cancelRecording()
    }

    private func clearModeKey(actionId: String) {
        settings.updateModeKey(for: actionId, newModeKey: nil)
        controller.updateHotkeyBindings(settings.hotkeyBindings)
        cancelRecording()
    }

    private var pauseTimeoutBinding: Binding<Double?> {
        Binding(
            get: { Self.pauseTimeoutSelection(settings.keyboardModes.pauseTimeoutSeconds) },
            set: { seconds in
                settings.keyboardModes.pauseTimeoutSeconds = seconds
                controller.updateKeyboardModeSettings()
            }
        )
    }
}
