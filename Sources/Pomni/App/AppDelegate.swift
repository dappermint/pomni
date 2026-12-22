// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Observation
import PomniIPC

@MainActor @Observable
public final class AppBootstrapState {
    var settings: SettingsStore?
    var controller: WMController?

    public init() {}

    public var isReady: Bool {
        settings != nil && controller != nil
    }

    public func focusWorkspaceBar() {
        if controller?.workspaceBarManager.focusBar() != true { NSSound.beep() }
    }

    public func showSettings() {
        guard let settings, let controller else { return }
        controller.settingsWindowController.show(
            settings: settings,
            controller: controller
        )
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public nonisolated(unsafe) weak static var sharedBootstrap: AppBootstrapState?

    override public init() {
        super.init()
    }

    private var statusBarController: StatusBarController?
    private var ipcServer: IPCServerLifecycle?
    private var cliManager: AppCLIManager?
    private var runtimeStateStore: RuntimeStateStore?
    private var settingsConfigNoticeController: SettingsConfigNoticeController?
    private var launchPermissionsWindowController: LaunchPermissionsWindowController?
    private var didFinishBootstrap = false
    private var terminationPending = false

    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        Self.sharedBootstrap?.showSettings()
        return false
    }

    public func applicationDidFinishLaunching(_: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        bootstrapApplication()
    }

    public func applicationWillTerminate(_: Notification) {
        settingsConfigNoticeController = nil
        statusBarController?.cleanup()
        if let controller = AppDelegate.sharedBootstrap?.controller {
            if !terminationPending { controller.serviceLifecycleManager.stop() }
            controller.workspaceManager.flushPersistedWindowRestoreCatalogNow()
        }
        AppDelegate.sharedBootstrap?.settings?.flushNow()
        stopIPCServer()
        runtimeStateStore?.flushNow()
    }

    func bootstrapApplication() {
        let checker = LaunchConflictChecker()
        if let otherPID = checker.otherRunningInstancePID() {
            presentSingleInstanceAlert(pid: otherPID)
            NSApplication.shared.terminate(nil)
            return
        }
        beginPermissionGate()
    }

    private func beginPermissionGate() {
        guard !didFinishBootstrap, launchPermissionsWindowController == nil else { return }

        let runtimeState = RuntimeStateStore(directory: PomniStoragePaths.live.stateDirectory)
        runtimeStateStore = runtimeState
        let windowController = LaunchPermissionsWindowController(runtimeState: runtimeState)
        guard windowController.needsPrompt else {
            finishBootstrap(runtimeState: runtimeState)
            return
        }

        launchPermissionsWindowController = windowController
        NSApplication.shared.setActivationPolicy(.regular)
        windowController.show(
            onStart: { [weak self] in
                self?.endPermissionGate()
                self?.finishBootstrap(runtimeState: runtimeState)
            },
            onQuit: { [weak self] in
                self?.endPermissionGate()
                NSApplication.shared.terminate(nil)
            }
        )
    }

    private func endPermissionGate() {
        launchPermissionsWindowController = nil
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    func finishBootstrap(runtimeState: RuntimeStateStore) {
        guard !didFinishBootstrap else { return }
        didFinishBootstrap = true

        let storagePaths = PomniStoragePaths.live

        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: storagePaths.configDirectory),
            runtimeState: runtimeState
        )
        let menuBarHold = MenuBarAutohideHold(runtimeState: runtimeState)
        let hiddenBarController = HiddenBarController.live(
            settings: settings,
            menuBarHold: menuBarHold,
            stateDirectory: storagePaths.stateDirectory
        )
        let controller = WMController(
            settings: settings,
            hiddenBarController: hiddenBarController
        )
        controller.workspaceBarManager.menuBarHold = menuBarHold
        controller.applyPersistedSettings(settings)
        startSystemPreferenceObservation(controller)
        let cliManager = AppCLIManager()
        self.cliManager = cliManager

        AppDelegate.sharedBootstrap?.settings = settings
        AppDelegate.sharedBootstrap?.controller = controller

        FatalCapture.install(controllerProvider: { AppDelegate.sharedBootstrap?.controller })
        controller.pendingCrashReport = FatalCapture.consumePending()

        statusBarController = StatusBarController(
            settings: settings,
            controller: controller,
            hiddenBarController: hiddenBarController,
            cliManager: cliManager
        )
        controller.statusBarController = statusBarController
        settingsConfigNoticeController = SettingsConfigNoticeController(
            settings: settings,
            ownedWindowRegistry: controller.ownedWindowRegistry
        )
        observeSettings(settings, controller: controller)
        statusBarController?.setup()
        startIPC(settings: settings, controller: controller)
        settingsConfigNoticeController?.refresh()
    }

    private func startIPC(settings: SettingsStore, controller: WMController) {
        do {
            try setIPCEnabled(settings.ipcEnabled, controller: controller)
        } catch {
            presentInfoAlert(
                title: "IPC Failed to Start",
                message: error.localizedDescription
            )
            settings.recordFailedIPCStart()
        }
    }

    private func observeSettings(_ settings: SettingsStore, controller: WMController) {
        settings.onIPCEnabledChanged = { [weak self, weak controller] isEnabled in
            guard let self, let controller else { return }
            do {
                try self.setIPCEnabled(isEnabled, controller: controller)
            } catch {
                self.presentInfoAlert(
                    title: "IPC Failed to Start",
                    message: error.localizedDescription
                )
                if isEnabled {
                    settings.recordFailedIPCStart()
                }
            }
        }
        settings.onExternalSettingsReloaded = { [weak controller] in
            guard let controller else { return }
            controller.applyPersistedSettings(settings)
        }
        controller.observeConfirmedSettingsEdits()
        observeConfigNotices(settings, controller: controller)
    }

    func startIPCServer(controller: WMController) throws {
        if ipcServer != nil {
            stopIPCServer()
        }
        let server = IPCServer(controller: controller)
        try server.start()
        ipcServer = server
    }

    func setIPCEnabled(_ enabled: Bool, controller: WMController) throws {
        if enabled {
            try startIPCServer(controller: controller)
        } else {
            stopIPCServer()
        }
    }

    private func stopIPCServer() {
        ipcServer?.stop()
        ipcServer = nil
    }

    private func presentSingleInstanceAlert(pid: pid_t) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Pomni Is Already Running"
        alert.informativeText = "Another Pomni instance (process \(pid)) is already running."
        alert.addButton(withTitle: "Quit Pomni")
        NSApplication.shared.activate(ignoringOtherApps: true)
        _ = alert.runModal()
    }

    private func presentInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApplication.shared.activate(ignoringOtherApps: true)
        _ = alert.runModal()
    }

    private func observeConfigNotices(_ settings: SettingsStore, controller: WMController) {
        settings.onConfigNoticeChanged = { [weak self] in
            self?.refreshConfigNotice()
        }
    }

    private func refreshConfigNotice() {
        settingsConfigNoticeController?.refresh()
    }

    private func startSystemPreferenceObservation(_ controller: WMController) {
        controller.motionPolicy.systemReducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak controller] _ in
            Task { @MainActor [weak controller] in
                controller?.motionPolicy.systemReducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
    }

    public func applicationShouldTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = AppDelegate.sharedBootstrap?.controller else { return .terminateNow }
        return deferTermination(
            stop: { completion in
                Task { @MainActor in
                    guard self.prepareForQuit(
                        controller: controller,
                        confirmDiscard: { _ in true }
                    ) else {
                        self.terminationPending = false
                        application.reply(toApplicationShouldTerminate: false)
                        return
                    }
                    controller.serviceLifecycleManager.stopRestoringWindows(forQuit: true, completion: completion)
                }
            },
            reply: {
                controller.workspaceManager.flushPersistedWindowRestoreCatalogNow()
                application.reply(toApplicationShouldTerminate: true)
            }
        )
    }

    func deferTermination(
        stop: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void,
        reply: @escaping @MainActor @Sendable () -> Void
    ) -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        Task { @MainActor in stop(reply) }
        return .terminateLater
    }
}
