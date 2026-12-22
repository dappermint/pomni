// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
struct LaunchConflictChecker {
    struct Instance: Equatable {
        let pid: pid_t
        let isTerminated: Bool
    }

    struct Environment {
        var bundleIdentifier: @MainActor () -> String?
        var currentPID: @MainActor () -> pid_t
        var runningInstances: @MainActor (String) -> [Instance]

        @MainActor
        static var live: Environment {
            Environment(
                bundleIdentifier: { Bundle.main.bundleIdentifier },
                currentPID: { ProcessInfo.processInfo.processIdentifier },
                runningInstances: { bundleID in
                    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map {
                        Instance(pid: $0.processIdentifier, isTerminated: $0.isTerminated)
                    }
                }
            )
        }
    }

    private let environment: Environment

    init(environment: Environment = .live) {
        self.environment = environment
    }

    func otherRunningInstancePID() -> pid_t? {
        guard let bundleID = environment.bundleIdentifier(), !bundleID.isEmpty else { return nil }
        let currentPID = environment.currentPID()
        return environment.runningInstances(bundleID)
            .first { $0.pid != currentPID && !$0.isTerminated }?
            .pid
    }
}
