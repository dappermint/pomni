// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class NativeFullscreenSurfaceState {
    private var nativeFullscreenDescriptorsByOriginalToken: [WindowToken: NativeFullscreenPlaceholderUpdate] = [:]
    private var nativeFullscreenSlotsByWorkspace: [WorkspaceDescriptor.ID: AcceptedNativeFullscreenSlotProjection] = [:]

    var projectedWorkspaceIds: Set<WorkspaceDescriptor.ID> {
        Set(nativeFullscreenSlotsByWorkspace.keys)
    }

    func descriptor(for originalToken: WindowToken) -> NativeFullscreenPlaceholderUpdate? {
        nativeFullscreenDescriptorsByOriginalToken[originalToken]
    }

    func replaceDescriptors(_ descriptors: [NativeFullscreenPlaceholderUpdate]) {
        nativeFullscreenDescriptorsByOriginalToken.removeAll(keepingCapacity: true)
        for descriptor in descriptors {
            nativeFullscreenDescriptorsByOriginalToken[descriptor.originalToken] = descriptor
        }
    }

    func cleanup() {
        nativeFullscreenDescriptorsByOriginalToken.removeAll()
        nativeFullscreenSlotsByWorkspace.removeAll()
    }

    func accept(_ update: NativeFullscreenSurfaceProjectionUpdate, controller: WMController) -> Bool {
        let slots = update.slots
        let workspaceId = update.workspaceId
        let displayId = update.displayId
        let displayContext = update.displayContext
        guard controller.hasStartedServices else {
            nativeFullscreenSlotsByWorkspace.removeValue(forKey: workspaceId)
            return false
        }
        guard controller.workspaceManager.descriptor(for: workspaceId) != nil else {
            nativeFullscreenSlotsByWorkspace.removeValue(forKey: workspaceId)
            return false
        }
        guard controller.workspaceManager.monitor(for: workspaceId)?.displayId == displayId else {
            return false
        }
        if slots.isEmpty, !controller.workspaceManager.hasNativeFullscreenLifecycleContext {
            nativeFullscreenSlotsByWorkspace.removeValue(forKey: workspaceId)
            return false
        }

        nativeFullscreenSlotsByWorkspace[workspaceId] = AcceptedNativeFullscreenSlotProjection(
            displayId: displayId,
            displayContext: displayContext,
            slots: slots
        )

        return true
    }

    func prepareForReconcile(servicesStarted: Bool, workspaceManager: WorkspaceManager) {
        if !servicesStarted {
            nativeFullscreenSlotsByWorkspace.removeAll(keepingCapacity: true)
        } else {
            let staleWorkspaceIds = nativeFullscreenSlotsByWorkspace.keys.filter {
                workspaceManager.descriptor(for: $0) == nil
            }
            for workspaceId in staleWorkspaceIds {
                nativeFullscreenSlotsByWorkspace.removeValue(forKey: workspaceId)
            }
        }
    }

    func resolvedNativeFullscreenPlaceholder(
        _ descriptor: NativeFullscreenPlaceholderUpdate,
        previous: NativeFullscreenPlaceholderUpdate?,
        controller: WMController
    ) -> NativeFullscreenPlaceholderResolution {
        let workspaceManager = controller.workspaceManager
        guard let record = workspaceManager.nativeFullscreenRecord(originalToken: descriptor.originalToken) else {
            return NativeFullscreenPlaceholderResolution(
                update: NativeFullscreenPlaceholderResolver.hidden(
                    descriptor,
                    currentToken: descriptor.currentToken,
                    selected: descriptor.selected,
                    previous: previous
                )
            )
        }
        guard record.workspaceId == descriptor.workspaceId else {
            return NativeFullscreenPlaceholderResolution(
                update: NativeFullscreenPlaceholderResolver.hidden(
                    descriptor,
                    currentToken: record.currentToken,
                    selected: descriptor.selected,
                    previous: previous
                )
            )
        }

        let currentToken = record.currentToken
        let resolver = NativeFullscreenPlaceholderResolver(
            descriptor: descriptor,
            previous: previous,
            currentToken: currentToken,
            selected: workspaceManager.selectedManagedToken == currentToken
                || workspaceManager.pendingFocusedToken == currentToken
        )
        if let resolution = resolver.resolveLifecycle(record: record, workspaceManager: workspaceManager) {
            return resolution
        }
        return resolver.resolveProjection(
            nativeFullscreenSlotsByWorkspace[descriptor.workspaceId],
            workspaceManager: workspaceManager
        )
    }
}

struct AcceptedNativeFullscreenSlotProjection {
    let displayId: CGDirectDisplayID
    let displayContext: NativeFullscreenDisplayContext
    let slots: [WindowToken: NativeFullscreenSlotProjection]
}

struct NativeFullscreenPlaceholderResolution {
    let update: NativeFullscreenPlaceholderUpdate
}

struct NativeFullscreenSurfaceProjectionUpdate {
    let slots: [WindowToken: NativeFullscreenSlotProjection]
    let workspaceId: WorkspaceDescriptor.ID
    let displayId: CGDirectDisplayID
    let displayContext: NativeFullscreenDisplayContext
}

@MainActor
struct NativeFullscreenPlaceholderResolver {
    let descriptor: NativeFullscreenPlaceholderUpdate
    let previous: NativeFullscreenPlaceholderUpdate?
    let currentToken: WindowToken
    let selected: Bool

    func resolveLifecycle(
        record: WorkspaceNativeFullscreenRecord,
        workspaceManager: WorkspaceManager
    ) -> NativeFullscreenPlaceholderResolution? {
        guard record.transition == .suspended else {
            return hidden(reason: "transitionPending")
        }
        guard workspaceManager.layoutReason(for: currentToken) == .nativeFullscreen else {
            return hidden(reason: "layoutNotNativeFullscreen")
        }
        let descriptorIsCurrent = descriptor.currentToken == currentToken
        let lifecycleVisible = if descriptorIsCurrent {
            descriptor.visible
        } else {
            previous?.visible == true
        }

        guard lifecycleVisible else {
            return hidden(reason: descriptorIsCurrent ? "descriptorHidden" : "descriptorStale")
        }

        return nil
    }

    func resolveProjection(
        _ projection: AcceptedNativeFullscreenSlotProjection?,
        workspaceManager: WorkspaceManager
    ) -> NativeFullscreenPlaceholderResolution {
        guard let projection else {
            return retained(reason: previous?.visible == true ? "projectionMissingRetained" : "projectionMissingHidden")
        }
        guard workspaceManager.monitor(for: descriptor.workspaceId)?.displayId == projection.displayId else {
            return hidden(reason: "displayMismatch")
        }
        guard let slot = projection.slots[descriptor.originalToken] else {
            return hidden(reason: "slotMissing")
        }
        guard slot.currentToken == currentToken else {
            return retained(reason: previous?.visible == true ? "slotTokenMismatchRetained" : "slotTokenMismatchHidden")
        }

        return NativeFullscreenPlaceholderResolution(
            update: NativeFullscreenPlaceholderUpdate(
                originalToken: descriptor.originalToken,
                currentToken: currentToken,
                workspaceId: descriptor.workspaceId,
                windowTitle: descriptor.windowTitle,
                frame: slot.frame,
                displayContext: projection.displayContext,
                selected: selected,
                visible: slot.visible
            )
        )
    }

    private func hidden(reason: String) -> NativeFullscreenPlaceholderResolution {
        _ = reason
        return NativeFullscreenPlaceholderResolution(
            update: Self.hidden(descriptor, currentToken: currentToken, selected: selected, previous: previous)
        )
    }

    private func retained(reason: String) -> NativeFullscreenPlaceholderResolution {
        _ = reason
        return NativeFullscreenPlaceholderResolution(
            update: Self.retained(descriptor, currentToken: currentToken, selected: selected, previous: previous)
        )
    }

    static func retained(
        _ descriptor: NativeFullscreenPlaceholderUpdate,
        currentToken: WindowToken,
        selected: Bool,
        previous: NativeFullscreenPlaceholderUpdate?
    ) -> NativeFullscreenPlaceholderUpdate {
        guard let previous, previous.visible else {
            return hidden(
                descriptor,
                currentToken: currentToken,
                selected: selected,
                previous: previous
            )
        }
        return NativeFullscreenPlaceholderUpdate(
            originalToken: descriptor.originalToken,
            currentToken: currentToken,
            workspaceId: descriptor.workspaceId,
            windowTitle: descriptor.windowTitle,
            frame: previous.frame,
            displayContext: previous.displayContext,
            selected: selected,
            visible: true
        )
    }

    static func hidden(
        _ descriptor: NativeFullscreenPlaceholderUpdate,
        currentToken: WindowToken,
        selected: Bool,
        previous: NativeFullscreenPlaceholderUpdate?
    ) -> NativeFullscreenPlaceholderUpdate {
        NativeFullscreenPlaceholderUpdate(
            originalToken: descriptor.originalToken,
            currentToken: currentToken,
            workspaceId: descriptor.workspaceId,
            windowTitle: descriptor.windowTitle,
            frame: previous?.frame ?? .zero,
            displayContext: previous?.displayContext,
            selected: selected,
            visible: false
        )
    }
}
