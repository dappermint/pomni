// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

struct NiriFirstPair {
    let existing: WindowToken
    let opened: WindowToken
    let ratio: Double
}

struct NiriInitialPlacement {
    let workspaceId: WorkspaceDescriptor.ID
    let action: ConfigPlacementPolicy.NiriPolicy?
    let anchor: WindowToken?
    let firstPair: NiriFirstPair?
}

struct NiriInsertionTarget {
    let workspaceId: WorkspaceDescriptor.ID
    let selectedNodeId: NodeId?
    let focusedToken: WindowToken?
}

extension NiriLayoutEngine {
    func noteInitialPlacement(_ placement: NiriInitialPlacement, for token: WindowToken) {
        initialPlacements[token] = placement
    }

    func hasInitialPlacement(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        guard !initialPlacements.isEmpty else { return false }
        for placement in initialPlacements.values where placement.workspaceId == workspaceId { return true }
        return false
    }

    func discardInitialPlacement(for token: WindowToken, keeping workspaceId: WorkspaceDescriptor.ID? = nil) {
        if !initialPlacements.isEmpty, let placement = initialPlacements[token], placement.workspaceId != workspaceId {
            initialPlacements.removeValue(forKey: token)
        }
    }

    func syncWindowsWithInitialPlacement(
        _ tokens: [WindowToken],
        target: NiriInsertionTarget,
        unpositionedPlacements: [WindowToken: PersistedNiriPlacement]?,
        allowsInitialPlacement: Bool,
        sizing: (WindowToken) -> NiriContainerSizingState?
    ) {
        assertSanctionedMutation()
        let workspaceId = target.workspaceId
        let state = ensureState(for: workspaceId)
        _ = removeAbsentWindows(tokens, from: state, in: workspaceId)

        if allowsInitialPlacement, let unpositionedPlacements {
            for token in tokens where state.nodesByToken[token] == nil {
                guard let restore = unpositionedPlacements[token] else { continue }
                _ = addSyncedWindow(
                    token, target: target, sizing: sizing(token), restore: restore
                )
            }
        }

        var firstPair: NiriFirstPair?
        for token in tokens {
            let placement = initialPlacements.removeValue(forKey: token)
            guard state.nodesByToken[token] == nil else { continue }
            var tabbed = false
            if allowsInitialPlacement, let placement, placement.workspaceId == workspaceId,
               !isExcludedFromProjection(token, in: workspaceId)
            {
                let columnCount = state.nodesByToken.isEmpty ? 0 : state.root.children.count
                firstPair = placement.firstPair ?? firstPair
                switch placement.action?.action(columnCount: columnCount) ?? .default {
                case .default: break
                case let .ownColumn(isTabbed): tabbed = isTabbed
                case .focusedTab:
                    if insertInitialTab(for: token, after: placement.anchor, in: workspaceId, state: state) {
                        _ = takeOpeningWindow(token)
                        continue
                    }
                }
            }

            let window = addSyncedWindow(
                token, target: target, sizing: sizing(token), restore: unpositionedPlacements?[token]
            )
            if tabbed, let column = window.parent as? NiriContainer {
                column.displayMode = .tabbed
                updateTabbedColumnVisibility(column: column)
            }
        }
        if let firstPair {
            applyFirstPair(firstPair, in: workspaceId)
        }
    }

    private func applyFirstPair(_ pair: NiriFirstPair, in workspaceId: WorkspaceDescriptor.ID) {
        guard let existing = findNode(for: pair.existing, in: workspaceId), !existing.isFullscreen,
              !isExcludedFromProjection(pair.existing, in: workspaceId),
              let opened = findNode(for: pair.opened, in: workspaceId),
              let first = existing.parent as? NiriContainer,
              let second = opened.parent as? NiriContainer, first !== second else { return }

        let orientation = monitorForWorkspace(workspaceId)?.orientation ?? .horizontal
        for (column, ratio) in [(first, pair.ratio), (second, 1 - pair.ratio)] {
            beginManualPrimarySpanResize(column, in: workspaceId, orientation: orientation)
            column.invalidateCachedPrimarySpan(orientation: orientation)
            switch orientation {
            case .horizontal:
                column.width = .proportion(ratio)
                column.presetWidthIdx = nil
                column.isFullWidth = false
                column.savedWidth = nil
                column.hasManualSingleWindowWidthOverride = false
            case .vertical:
                column.height = .proportion(ratio)
                column.isFullHeight = false
                column.savedHeight = nil
                column.hasManualSingleWindowHeightOverride = false
            }
        }
    }

    private func insertInitialTab(
        for token: WindowToken,
        after anchor: WindowToken?,
        in workspaceId: WorkspaceDescriptor.ID,
        state: NiriWorkspaceState
    ) -> Bool {
        guard let anchor, let window = state.nodesByToken[anchor], !window.isFullscreen,
              !isExcludedFromProjection(anchor, in: workspaceId),
              let column = window.parent as? NiriContainer, column.parent === state.root
        else { return false }

        let tab = NiriWindow(token: token)
        column.appendChild(tab)
        state.index(tab)
        column.displayMode = .tabbed
        column.setActiveTileIdx(column.children.count - 1)
        updateTabbedColumnVisibility(column: column)
        return true
    }
}
