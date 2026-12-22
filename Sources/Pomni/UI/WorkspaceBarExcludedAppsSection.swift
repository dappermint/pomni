// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import SwiftUI

private struct ExcludedAppCandidate: Identifiable {
    var bundleID: String
    var name: String?
    var icon: NSImage?
    var isManaged: Bool

    var id: String {
        bundleID.lowercased()
    }
}

private func normalizedBundleID(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

@MainActor
enum WorkspaceBarExcludedAppsEdits {
    @discardableResult
    static func setExcluded(
        _ excluded: Bool,
        bundleID: String,
        settings: SettingsStore,
        refresh: () -> Void
    ) -> Bool {
        let changed = excluded
            ? settings.workspaceBar.addExcludedBundleID(bundleID)
            : settings.workspaceBar.removeExcludedBundleID(bundleID)
        guard changed else { return false }
        refresh()
        return true
    }
}

struct WorkspaceBarExcludedAppsSection: View {
    @Bindable var settings: SettingsStore
    let controller: WMController

    @State private var newBundleID = ""

    private var candidates: [ExcludedAppCandidate] {
        var byID: [String: ExcludedAppCandidate] = [:]
        for entry in controller.workspaceManager.allEntries() {
            let appInfo = controller.appInfoCache.info(for: entry.pid)
            guard let bundleID = normalizedBundleID(entry.managedReplacementMetadata?.bundleId ?? appInfo?.bundleId)
            else { continue }
            let key = bundleID.lowercased()
            if var existing = byID[key] {
                existing.name = existing.name ?? appInfo?.name
                existing.icon = existing.icon ?? appInfo?.icon
                existing.isManaged = true
                byID[key] = existing
            } else {
                byID[key] = ExcludedAppCandidate(
                    bundleID: bundleID,
                    name: appInfo?.name,
                    icon: appInfo?.icon,
                    isManaged: true
                )
            }
        }
        for configured in settings.workspaceBar.excludedBundleIDs {
            guard let bundleID = normalizedBundleID(configured) else { continue }
            let key = bundleID.lowercased()
            if var existing = byID[key] {
                existing.bundleID = bundleID
                byID[key] = existing
            } else {
                byID[key] = ExcludedAppCandidate(bundleID: bundleID, name: nil, icon: nil, isManaged: false)
            }
        }
        return byID.values.sorted { lhs, rhs in
            let order = (lhs.name ?? lhs.bundleID).localizedCaseInsensitiveCompare(rhs.name ?? rhs.bundleID)
            if order != .orderedSame { return order == .orderedAscending }
            let idOrder = lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID)
            return idOrder == .orderedSame ? lhs.bundleID < rhs.bundleID : idOrder == .orderedAscending
        }
    }

    var body: some View {
        Section("Excluded Apps — All Displays") {
            SettingsCaption("Shared by all styles")
            SettingsCaption(
                "Pomni still manages these apps but hides them from the Workspace Bar on every display."
            )

            if candidates.isEmpty {
                SettingsCaption("No managed apps with bundle IDs are currently available.")
            } else {
                ForEach(candidates) { candidate in
                    Toggle(isOn: exclusionBinding(for: candidate.bundleID)) {
                        WorkspaceBarExcludedAppRow(candidate: candidate)
                    }
                }
            }

            HStack {
                TextField("Bundle ID", text: $newBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addBundleID)

                Button("Add", action: addBundleID)
                    .disabled(!canAddBundleID)
            }
        }
    }

    private var canAddBundleID: Bool {
        guard let bundleID = normalizedBundleID(newBundleID) else {
            return false
        }
        return !settings.workspaceBar.excludedBundleIDs.contains {
            $0.caseInsensitiveCompare(bundleID) == .orderedSame
        }
    }

    private func exclusionBinding(for bundleID: String) -> Binding<Bool> {
        Binding(
            get: {
                settings.workspaceBar.excludedBundleIDs.contains {
                    $0.caseInsensitiveCompare(bundleID) == .orderedSame
                }
            },
            set: { excluded in
                WorkspaceBarExcludedAppsEdits.setExcluded(
                    excluded,
                    bundleID: bundleID,
                    settings: settings,
                    refresh: controller.requestWorkspaceBarRefresh
                )
            }
        )
    }

    private func addBundleID() {
        guard canAddBundleID,
              let bundleID = normalizedBundleID(newBundleID),
              WorkspaceBarExcludedAppsEdits.setExcluded(
                  true,
                  bundleID: bundleID,
                  settings: settings,
                  refresh: controller.requestWorkspaceBarRefresh
              )
        else {
            return
        }
        newBundleID = ""
    }
}

private struct WorkspaceBarExcludedAppRow: View {
    let candidate: ExcludedAppCandidate

    var body: some View {
        HStack(spacing: 8) {
            if let icon = candidate.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "app.dashed")
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.name ?? candidate.bundleID)
                if candidate.name != nil {
                    Text(candidate.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !candidate.isManaged {
                    Text("Not currently managed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
