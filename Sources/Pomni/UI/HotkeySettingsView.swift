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
        HotkeySettingsPage(
            subtitle: "Search commands, edit shortcuts, and resolve conflicts."
        ) {
            Section("Controls") {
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
                            pausedDuringSecureInput: !isLocal && SecureInputShortcutRisk.isPaused(
                                binding.binding,
                                hyperTriggerConfigured: false,
                                hyperModifiers: settings.hyperKeyModifiers.carbonMask,
                                shiftedCharacters: shiftedCharacters
                            ),
                            resolvedDefaultLabel: binding.binding == .presentationDefault
                                ? presentationShortcuts.label(for: binding.command) : nil,
                            shortcutNotes: presentationShortcuts.notes(for: binding, globalBindings: globalBindings),
                            isHyperActive: {
                                false
                            },
                            onStartChordRecording: startChordRecording,
                            onChordCaptured: handleChordCaptured,
                            onCancelRecording: cancelRecording,
                            onClearBinding: clearBinding,
                            onResetBindings: resetBindings,
                            onSetSide: setSide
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
}

extension HotkeySettingsView {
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
}
