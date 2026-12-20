// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

@MainActor @Observable
final class AppRulesEditorState {
    enum Decision { case save, discard, cancel }

    struct Edit {
        let draft: AppRuleDraft
        let adding: Bool
    }

    var edit: Edit?
    var requestedDraft: AppRuleDraft?
    var sidebarWidth = AppRulesSidebarSizing.standard

    var isDirty: Bool {
        edit != nil
    }

    func canSave(in settings: SettingsStore) -> Bool {
        guard let edit, edit.draft.isValid, !settings.settingsFileIsManaged else { return false }
        return settings.appRules.contains { $0.id == edit.draft.id } != edit.adding
    }

    func confirmClosing(controller: WMController) -> Bool {
        guard isDirty else { return true }
        let alert = Self.closeAlert(canSave: canSave(in: controller.settings))
        let decision: Decision = switch alert.runModal() {
        case .alertFirstButtonReturn: .save
        case .alertThirdButtonReturn: .discard
        default: .cancel
        }
        return resolve(decision, controller: controller)
    }

    static func closeAlert(canSave: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Save changes to this app rule?"
        alert.informativeText = canSave
            ? "Your changes will be lost if you don’t save them."
            : "This rule can’t be saved. Cancel to check the rule and your settings file."
        let save = alert.addButton(withTitle: "Save")
        let cancel = alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: "Discard")
        save.isEnabled = canSave
        save.keyEquivalent = canSave ? "\r" : ""
        cancel.keyEquivalent = "\u{1b}"
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        return alert
    }

    func resolve(
        _ decision: Decision, controller: WMController,
        presentError: (Error) -> Void = { _ = NSAlert(error: $0).runModal() }
    ) -> Bool {
        switch decision {
        case .cancel: return false
        case .discard: break
        case .save:
            let settings = controller.settings
            guard let edit, canSave(in: settings) else { return false }
            var export = settings.toExport()
            let rule = edit.draft.makeRule()
            if edit.adding {
                export.appRules.append(rule)
            } else {
                guard let index = export.appRules.firstIndex(where: { $0.id == rule.id }) else { return false }
                export.appRules[index] = rule
            }
            do {
                try settings.commitSettingsDraft(export)
            } catch {
                presentError(error)
                return false
            }
        }
        edit = nil
        return true
    }
}

extension View {
    func confirmRuleChanges(
        isPresented: Binding<Bool>, state: AppRulesEditorState, controller: WMController,
        onCancel: @escaping () -> Void, proceed: @escaping () -> Void
    ) -> some View {
        confirmationDialog("Save changes to this app rule?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Save") {
                if state.resolve(.save, controller: controller) { proceed() } else { onCancel() }
            }
            .disabled(!state.canSave(in: controller.settings))
            .keyboardShortcut(.defaultAction)
            Button("Discard", role: .destructive) {
                if state.resolve(.discard, controller: controller) { proceed() }
            }
            Button("Cancel", role: .cancel, action: onCancel)
        } message: {
            Text("Your changes will be lost if you don’t save them.")
        }
    }
}
