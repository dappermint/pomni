// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

extension HiddenBarController {
    static func live(
        settings: SettingsStore,
        menuBarHold: MenuBarAutohideHold,
        stateDirectory: URL
    ) -> HiddenBarController {
        HiddenBarController(
            settings: settings,
            hider: .live(in: stateDirectory),
            setMenuAccess: { menuBarHold.setMenuAccess($0) },
            menuBarHiddenByBar: { menuBarHold.hidesMenuBar }
        )
    }

    func temporarilyReveal(_ bundleID: String, ownerPID: pid_t, withMenuAccess: Bool = false) -> Bool {
        guard settings.effectiveHiddenBarEnabled, hider.available else { return false }
        let hidden = Set(settings.hiddenBar.hiddenBundleIDs)
        let snapshot = HiddenBarRunningAppsSnapshot.current()
        guard hidden.contains(bundleID),
              snapshot.candidates.contains(where: { $0.bundleID == bundleID && $0.pid == ownerPID })
        else { return false }

        guard takeMenuAccessForReveal(required: withMenuAccess) else { return false }
        temporarilyRevealed.insert(bundleID)
        capture.reconcile(
            snapshot: snapshot,
            captureBundleIDs: []
        )
        guard hider.isRevealed(bundleID) else {
            temporarilyRevealed.remove(bundleID)
            return false
        }
        return true
    }

    func resolveRevealedItems(
        for bundleID: String,
        owner: HiddenBarActivationOwner,
        clicking key: MenuBarItemKey? = nil
    ) async -> [ResolvedMenuBarItem]? {
        let items = await resolveItems(for: bundleID, owner: owner)
        guard !holdsMenuAccess, Self.needsMenuAccess(for: items, clicking: key, covers: coversPoint) else {
            return items
        }
        guard !Task.isCancelled, temporarilyRevealed.contains(bundleID), acquireMenuAccess() else { return nil }
        return await resolveItems(for: bundleID, owner: owner)
    }

    nonisolated static func needsMenuAccess(
        for items: [ResolvedMenuBarItem]?,
        clicking key: MenuBarItemKey?,
        covers: (CGPoint) -> Bool
    ) -> Bool {
        guard let items, !items.isEmpty else { return true }
        guard let key else { return false }
        guard let target = items.first(where: { $0.key == key }) else { return true }
        return !covers(CGPoint(x: target.bounds.midX, y: target.bounds.midY))
    }

    func retryingWithMenuAccess(
        _ key: MenuBarItemKey,
        onOpen: @escaping (HiddenBarMenuSession.OpenResult) -> Void
    ) -> (HiddenBarMenuSession.OpenResult) -> Void {
        { [weak self] result in
            guard let self, Self.retriesMenuWithAccess(
                readFailed: menuSession.lastOpenFailedReading || result == .missingChildren,
                readHeldAccess: menuReadHeldAccess,
                menuBarHiddenByBar: menuBarHiddenByBar()
            ) else { return onOpen(result) }
            openMenu(key, withMenuAccess: true, onOpen: onOpen)
        }
    }

    nonisolated static func retriesMenuWithAccess(
        readFailed: Bool,
        readHeldAccess: Bool,
        menuBarHiddenByBar: Bool
    ) -> Bool {
        readFailed && !readHeldAccess && menuBarHiddenByBar
    }

    func beginRevealLease(_ bundleID: String, ownerPID: pid_t) -> Bool {
        reconcealment.cancel(reason: .cancelled)
        guard temporarilyReveal(bundleID, ownerPID: ownerPID) else {
            if !temporarilyRevealed.isEmpty {
                reconcealment.schedule(intervalSeconds: settings.hiddenBar.rehideIntervalSeconds)
            }
            return false
        }
        return true
    }

    func endRevealLease(_ bundleID: String) {
        guard temporarilyRevealed.contains(bundleID) else { return }
        reconcealment.schedule(intervalSeconds: settings.hiddenBar.rehideIntervalSeconds)
    }

    func takeMenuAccessForReveal(required: Bool = false) -> Bool {
        (!required && menuBarHiddenByBar()) || acquireMenuAccess()
    }

    private func acquireMenuAccess() -> Bool {
        if !holdsMenuAccess {
            holdsMenuAccess = setMenuAccess(true)
        }
        return holdsMenuAccess
    }

    private func resolveItems(
        for bundleID: String,
        owner: HiddenBarActivationOwner
    ) async -> [ResolvedMenuBarItem]? {
        if let resolveOverride {
            return await resolveOverride(bundleID, owner)
        }
        let snapshot = HiddenBarRunningAppsSnapshot.current()
        let candidates = snapshot.candidates.filter { $0.bundleID == bundleID && $0.pid == owner.pid }
        guard !candidates.isEmpty else { return nil }
        let resolution = await itemService.resolveItems(
            candidates: candidates,
            bundleIDs: [bundleID],
            allowEmptyBundleIDs: owner.allowsAuthoritativeEmpty ? [bundleID] : []
        )
        guard !Task.isCancelled, temporarilyRevealed.contains(bundleID),
              let items = resolution.itemsByBundleID[bundleID]
        else { return nil }
        return items
    }

    func resolveRevealedItemsForTests(
        _ bundleID: String,
        pid: pid_t,
        clicking key: MenuBarItemKey?
    ) async -> [ResolvedMenuBarItem]? {
        await resolveRevealedItems(
            for: bundleID,
            owner: HiddenBarActivationOwner(pid: pid, allowsAuthoritativeEmpty: false),
            clicking: key
        )
    }
}
