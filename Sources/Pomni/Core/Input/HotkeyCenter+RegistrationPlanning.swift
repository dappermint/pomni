// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
import Carbon
import Foundation
import IOKit.hidsystem

extension HotkeyCenter {
    nonisolated static func inputMonitoringAccessGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    nonisolated static func requestInputMonitoringAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    nonisolated static func registrationPlan(for bindings: [HotkeyBinding]) -> HotkeyRegistrationPlan {
        let candidates = bindings.filter { !$0.command.isPresentationLocal && !$0.binding.isUnassigned }

        var failures: [HotkeyCommand: HotkeyRegistrationFailureReason] = [:]
        for index in candidates.indices {
            let overlaps = candidates.indices.contains { other in
                other != index && candidates[index].binding.conflicts(with: candidates[other].binding)
            }
            if overlaps {
                failures[candidates[index].command] = .duplicateBinding
            }
        }

        var registrations: [HotkeyPlannedRegistration] = []
        var sideSpecific: [HotkeyPlannedRegistration] = []
        var mouseButtons: [MouseButtonBinding: HotkeyCommand] = [:]
        for candidate in candidates where failures[candidate.command] == nil {
            switch candidate.binding {
            case let .chord(binding):
                let registration = HotkeyPlannedRegistration(
                    binding: binding, command: candidate.command,
                    repeatWhileHeld: candidate.repeatWhileHeld, onRelease: candidate.onRelease
                )
                if binding.sidedModifiers.isEmpty {
                    registrations.append(registration)
                } else {
                    sideSpecific.append(registration)
                }
            case let .mouseButton(binding):
                mouseButtons[binding] = candidate.command
            case .unassigned,
                 .presentationDefault:
                break
            }
        }

        return HotkeyRegistrationPlan(
            registrations: registrations,
            sideSpecificRegistrations: sideSpecific,
            mouseButtonRegistrations: mouseButtons,
            failures: failures
        )
    }
}
