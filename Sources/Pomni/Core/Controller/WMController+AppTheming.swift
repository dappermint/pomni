// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor @Observable
final class AppThemingHost {
    var service: AppThemeService?
    @ObservationIgnored lazy var engine: AppThemeEngine = .live
    @ObservationIgnored var makeService: @MainActor (AppThemingSettings, AppThemeEngine, Bool)
        -> AppThemeService = { settings, engine, reloadsEnabledApps in
            AppThemeService(settings: settings, engine: engine, reloadsEnabledApps: reloadsEnabledApps)
        }

    @ObservationIgnored var pendingApprovals: [AppThemeChange] = []
}

extension WMController {
    var appThemeService: AppThemeService? {
        get { appTheming.service }
        set { appTheming.service = newValue }
    }

    var appThemeEngine: AppThemeEngine {
        get { appTheming.engine }
        set { appTheming.engine = newValue }
    }

    var makeAppThemeService: @MainActor (AppThemingSettings, AppThemeEngine, Bool) -> AppThemeService {
        get { appTheming.makeService }
        set { appTheming.makeService = newValue }
    }

    private var pendingAppThemeApprovals: [AppThemeChange] {
        get { appTheming.pendingApprovals }
        set { appTheming.pendingApprovals = newValue }
    }

    func configureAppTheming() {
        settings.appTheming.onValuesChange = { [weak self] in
            self?.appThemingSettingsDidChange()
        }
    }

    func startAppTheming() {
        updateAppThemeService(reloadsEnabledApps: false)
    }

    func appThemingSettingsDidChange() {
        if let appThemeService, settings.appTheming.values.anyEnabled {
            appThemeService.settingsDidChange()
        } else {
            updateAppThemeService(reloadsEnabledApps: true)
        }
    }

    private func updateAppThemeService(reloadsEnabledApps: Bool) {
        guard settings.appTheming.values.anyEnabled else {
            appThemeService?.stop()
            appThemeService = nil
            pendingAppThemeApprovals = []
            return
        }
        guard appThemeService == nil else { return }
        let service = makeAppThemeService(settings.appTheming, appThemeEngine, reloadsEnabledApps)
        service.onGhosttyThemesChanged = { [weak self] in
            self?.reloadQuakeTerminalThemes()
        }
        service.approve(pendingAppThemeApprovals)
        pendingAppThemeApprovals = []
        service.setTheme(appTheme)
        appThemeService = service
        service.start()
        service.settingsDidChange()
    }

    var appThemePreview: AppThemePreview {
        if let appThemeService { return appThemeService.preview }
        let values = settings.appTheming.values
        return AppThemePreview(
            engine: appThemeEngine,
            dark: AppThemeService.liveSystemIsDark()
        ) { [weak self] in
            self.map { AppThemePalette(theme: $0.appTheme, terminalColors: values.terminalColors) }
        }
    }

    func turnOnAppTheme(_ app: AppThemeBuiltIn, approving changes: [AppThemeChange]) {
        if let appThemeService {
            appThemeService.confirm(changes, enabling: app)
            return
        }
        pendingAppThemeApprovals = changes
        settings.appTheming.values.setEnabled(app, true)
    }

    func appThemePaletteDidChange(_ theme: Theme) {
        appThemeService?.paletteDidChange(theme)
    }

    var appTheme: Theme {
        let bar = settings.workspaceBar
        let palette = bar.activeLayout?.palette ?? [:]
        var problems: [String] = []
        var theme = Theme(light: palette, dark: palette, name: "workspaceBar", problems: &problems)
        for (role, value) in [(ThemeRole.accent, bar.accentColor), (.foreground, bar.textColor)] {
            guard let value else { continue }
            let color = NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: value.alpha)
            theme.light[role.rawValue] = color
            theme.dark[role.rawValue] = color
        }
        return theme
    }

    private func reloadQuakeTerminalThemes() {
        guard appliedQuakeTerminalSelection == .ghostty else { return }
        quakeTerminalController.reloadOpacityConfig()
    }
}
