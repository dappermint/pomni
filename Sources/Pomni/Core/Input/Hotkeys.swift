// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@preconcurrency import AppKit
import Carbon
import Foundation
import IOKit.hidsystem

@MainActor
final class HotkeyCenter {
    var onCommand: ((HotkeyInvocation) -> Void)?
    var isMouseButtonCaptured: ((Int64) -> Bool)?
    var onWindowGestureEscape: (() -> Void)? {
        didSet {
            guard isRunning else { return }
            if onWindowGestureEscape != nil, hyperTriggerTap == nil {
                _ = setupHyperTriggerTapIfNeeded()
            }
            updateEventTapEnablement()
        }
    }

    let tapOverride: HotkeyTapOperations?
    let tapRecovery = InputTapRecovery()

    init(
        tapOverride: HotkeyTapOperations? = nil
    ) {
        self.tapOverride = tapOverride
    }

    let carbonRegistrations = CarbonHotkeyRegistration()
    private(set) var isRunning = false
    private(set) var commandHotkeysSuspended = false

    private(set) var configuration = HotkeyRuntimeConfiguration()
    private var registrationPlan = HotkeyRegistrationPlan(registrations: [], failures: [:])
    var commandRegistrationPlan: HotkeyRegistrationPlan {
        _read { yield registrationPlan }
    }

    var sideSpecificDispatch: [CommandHotkeyTapMatcher.Entry] = [] {
        didSet { retireRemovedSidedHolds() }
    }

    var heldTapKeys = HeldTapKeys()
    var mouseButtonDispatch: [MouseButtonBinding: HotkeyCommand] = [:]
    var overviewShortcutChords: [KeyBinding] = []
    var ruleShortcutChords: [KeyBinding] = []
    var hyperTriggerTap: CFMachPort?
    var hyperTriggerRunLoopSource: CFRunLoopSource?
    var externalWindowSwitcherTap: CFMachPort?
    var externalWindowSwitcherRunLoopSource: CFRunLoopSource?

    var registrationFailures: [HotkeyCommand: HotkeyRegistrationFailureReason] = [:]

    isolated deinit {
        carbonRegistrations.unregister()
        stopHyperTriggerTap()
        carbonRegistrations.removeEventHandler()
    }

    func handleCarbonHotkey(id: UInt32, kind: UInt32) {
        if let invocation = carbonRegistrations.invocation(id: id, kind: kind) {
            onCommand?(invocation)
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        carbonRegistrations.installEventHandler(center: self)

        refreshCommandHotkeyRegistrations()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tapRecovery.clear()
        carbonRegistrations.unregister()
        stopHyperTriggerTap()
        carbonRegistrations.removeEventHandler()
    }

    func setCommandHotkeysSuspended(_ suspended: Bool) {
        guard commandHotkeysSuspended != suspended else { return }
        commandHotkeysSuspended = suspended
        resetTransientInputState(keepHeldKeySuppression: true)
        if isRunning {
            refreshCommandHotkeyRegistrations()
        }
    }

    func updateBindings(
        _ newBindings: [HotkeyBinding],
        force: Bool = false,
        preservingRegistrations: Bool = false
    ) {
        let nextConfiguration = HotkeyRuntimeConfiguration(bindings: newBindings)
        let preserve = preservingRegistrations && !force
        let bindingsChanged = force || nextConfiguration != configuration
        if bindingsChanged {
            configuration = nextConfiguration
            registrationPlan = Self.registrationPlan(for: newBindings)
        }
        if isRunning, bindingsChanged {
            refreshCommandHotkeyRegistrations(preservingRegistrations: preserve)
        }
    }

    private func reconcileEventTap(needsSidedTap: Bool = false) -> Bool {
        tearDownHyperTriggerTap()

        guard needsSidedTap || keyboardTapRequired || heldTapKeys.hasSuppressedKeys else {
            return true
        }

        guard setupHyperTriggerTapIfNeeded() else {
            heldTapKeys.clear()
            return false
        }

        return true
    }

    func refreshCommandHotkeyRegistrations(preservingRegistrations: Bool = false) {
        var tapReady = true
        defer { updateTapRecovery(tapReady: tapReady) }
        let plan = commandRegistrationPlan
        registrationFailures = plan.failures
        if preservingRegistrations, !commandHotkeysSuspended {
            let bindings = Set(plan.registrations.lazy.filter {
                !self.yieldsCommandShortcut($0.binding)
            }.map(\.binding))
            carbonRegistrations.unregister { bindings.contains($0.binding) }
        } else {
            carbonRegistrations.unregister()
        }

        guard !commandHotkeysSuspended else {
            sideSpecificDispatch = []
            mouseButtonDispatch = [:]
            tapReady = reconcileEventTap()
            updateEventTapEnablement()
            return
        }

        carbonRegistrations.reserveCapacity(plan.registrations.count)
        for registration in plan.registrations where !yieldsCommandShortcut(registration.binding) {
            if preservingRegistrations, carbonRegistrations.keepRegistration(for: registration) { continue }
            carbonRegistrations.register(registration, failures: &registrationFailures)
        }

        sideSpecificDispatch = plan.sideSpecificRegistrations.compactMap { registration in
            yieldsCommandShortcut(registration.binding) ? nil : registration.tapEntry
        }
        mouseButtonDispatch = plan.mouseButtonRegistrations
        if !preservingRegistrations || hyperTriggerTap == nil {
            tapReady = reconcileEventTap(needsSidedTap: !plan.sideSpecificRegistrations.isEmpty)
        }
        if hyperTriggerTap == nil {
            for registration in plan.sideSpecificRegistrations {
                registrationFailures[registration.command] = .eventTapUnavailable
            }
            sideSpecificDispatch = []
        } else if !plan.sideSpecificRegistrations.isEmpty {
            sideSpecificDispatch.reserveCapacity(plan.sideSpecificRegistrations.count)
        }
        updateEventTapEnablement()
    }

    private func setupHyperTriggerTapIfNeeded() -> Bool {
        if hyperTriggerTap != nil { return true }
        let eventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userInfo).takeUnretainedValue()
            return MainActor.assumeIsolated {
                center.handleHyperTriggerEvent(type: type, event: event)
            }
        }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        hyperTriggerTap = if let tapOverride {
            tapOverride.create(CGEventMask(eventMask), callback, selfPtr)
        } else {
            CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(eventMask),
                callback: callback,
                userInfo: selfPtr
            )
        }
        guard let tap = hyperTriggerTap else {
            return false
        }
        hyperTriggerRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        guard let source = hyperTriggerRunLoopSource else {
            tearDownHyperTriggerTap()
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        setTap(tap, enabled: true)
        return true
    }

    func resetTransientInputState(reconcileTap: Bool = true, keepHeldKeySuppression: Bool = false) {
        if keepHeldKeySuppression {
            retireHeldBindings()
        } else {
            heldTapKeys.clear()
        }
        heldTapKeys.suppressed.removeAll()
        if reconcileTap {
            updateEventTapEnablement()
        }
    }

    var keyboardTapRequired: Bool {
        !sideSpecificDispatch.isEmpty || onWindowGestureEscape != nil
    }

    func updateEventTapEnablement() {
        guard let tap = hyperTriggerTap else { return }
        let enabled = keyboardTapRequired || heldTapKeys.hasSuppressedKeys
        if isTapEnabled(tap) != enabled {
            setTap(tap, enabled: enabled)
        }
    }

    func releaseSuppressedKey(_ keyCode: UInt32) -> Bool {
        let outcome = heldTapKeys.keyUp(keyCode)
        if case .pass = outcome { return false }
        if case let .releaseInvocation(invocation) = outcome {
            onCommand?(invocation)
        }
        if !heldTapKeys.hasSuppressedKeys { updateEventTapEnablement() }
        return true
    }

    func setOverviewShortcutChords(_ chords: [KeyBinding]) {
        guard overviewShortcutChords != chords else { return }
        applyShortcutYieldChange(from: overviewShortcutChords, to: chords, keeping: ruleShortcutChords)
        overviewShortcutChords = chords
    }

    func setRuleShortcutChords(_ chords: borrowing [KeyBinding]) {
        func apply(_ previous: inout [KeyBinding], _ overview: inout [KeyBinding]) {
            guard !Self.sameChords(previous, chords) else { return }
            applyShortcutYieldChange(from: previous, to: chords, keeping: overview)
            previous.removeAll(keepingCapacity: true)
            let next = chords.span
            for index in next.indices { previous.append(next[index]) }
        }
        apply(&ruleShortcutChords, &overviewShortcutChords)
    }

    func reserveRuleShortcutChords(_ count: Int) {
        ruleShortcutChords.reserveCapacity(count)
    }

    func yieldsCommandShortcut(_ binding: KeyBinding) -> Bool {
        Self.yields(binding, to: overviewShortcutChords) || Self.yields(binding, to: ruleShortcutChords)
    }

    private static func sameChords(_ previous: borrowing [KeyBinding], _ next: borrowing [KeyBinding]) -> Bool {
        guard previous.count == next.count else { return false }
        for index in previous.indices where previous[index] != next[index] { return false }
        return true
    }

    private static func yields(_ binding: KeyBinding, to chords: borrowing [KeyBinding]) -> Bool {
        let span = chords.span
        for index in span.indices where span[index].conflicts(with: binding) { return true }
        return false
    }

    private func applyCarbonShortcutYieldChange(
        from previous: borrowing [KeyBinding],
        to next: borrowing [KeyBinding],
        keeping other: borrowing [KeyBinding]
    ) {
        let carbonRegistrationsSpan = commandRegistrationPlan.registrations.span
        for index in carbonRegistrationsSpan.indices {
            let binding = carbonRegistrationsSpan[index].binding
            guard !Self.yields(binding, to: other) else { continue }
            let isYielding = Self.yields(binding, to: next)
            guard Self.yields(binding, to: previous) != isYielding else { continue }
            if isYielding {
                carbonRegistrations.unregister(binding)
            } else {
                carbonRegistrations.register(carbonRegistrationsSpan[index], failures: &registrationFailures)
            }
        }
    }

    private func applyShortcutYieldChange(
        from previous: borrowing [KeyBinding],
        to next: borrowing [KeyBinding],
        keeping other: borrowing [KeyBinding]
    ) {
        heldTapKeys.retire { binding, _, _ in Self.yields(binding, to: next) }
        guard isRunning, !commandHotkeysSuspended else { return }
        applyCarbonShortcutYieldChange(from: previous, to: next, keeping: other)
        guard hyperTriggerTap != nil else { return }
        var changed = false
        let sidedSpan = commandRegistrationPlan.sideSpecificRegistrations.span
        for index in sidedSpan.indices {
            let binding = sidedSpan[index].binding
            guard !Self.yields(binding, to: other) else { continue }
            let isYielding = Self.yields(binding, to: next)
            guard Self.yields(binding, to: previous) != isYielding else { continue }
            changed = true
            if isYielding {
                sideSpecificDispatch.removeAll { $0.binding == binding }
            } else {
                sideSpecificDispatch.append(sidedSpan[index].tapEntry)
            }
        }
        if changed { updateEventTapEnablement() }
    }

    func stopHyperTriggerTap() {
        resetTransientInputState()
        tearDownHyperTriggerTap()
    }

    private func tearDownHyperTriggerTap() {
        EventTapTeardown.tearDown(
            tap: &hyperTriggerTap,
            runLoopSource: &hyperTriggerRunLoopSource,
            operations: tapOverride?.teardown ?? .live
        )
    }
}

extension HotkeyCenter {
    private func updateTapRecovery(tapReady: Bool) {
        if tapReady {
            tapRecovery.clear()
        } else {
            tapRecovery.failed { [weak self] in
                guard let self, isRunning else { return }
                refreshCommandHotkeyRegistrations(preservingRegistrations: true)
            }
        }
    }

    func handleHyperTriggerEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .keyDown || type == .keyUp, isRunning, !heldTapKeys.isEmpty,
           heldTapKeys.contains(UInt32(event.getIntegerValueField(.keyboardEventKeycode)))
        {
            return handleHyperTriggerKeyEvent(type: type, event: event)
        }
        switch type {
        case .tapDisabledByTimeout:
            if let tap = hyperTriggerTap {
                setTap(tap, enabled: true)
            }
            resetTransientInputState()
            return Unmanaged.passUnretained(event)
        case .tapDisabledByUserInput:
            resetTransientInputState(reconcileTap: hyperTriggerTap.map { isTapEnabled($0) } == true)
            return Unmanaged.passUnretained(event)
        case _ where !isRunning:
            return Unmanaged.passUnretained(event)
        case .keyDown,
             .keyUp:
            return handleHyperTriggerKeyEvent(type: type, event: event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleHyperTriggerKeyEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        switch type {
        case .keyDown:
            if dispatchCommandKeyDown(
                keyCode: keyCode, rawFlags: event.flags.rawValue,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            ) {
                return nil
            }
            return Unmanaged.passUnretained(event)
        case .keyUp:
            if releaseSuppressedKey(keyCode) {
                return nil
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    func dispatchMouseButton(_ button: Int64, flags: CGEventFlags) -> Bool {
        guard isRunning, !mouseButtonDispatch.isEmpty else { return false }
        let modifiers = ModifierFlagMask.carbonModifiers(independent: flags.rawValue)
        guard let binding = MouseButtonBinding(button: button, modifiers: modifiers),
              let command = mouseButtonDispatch[binding]
        else { return false }
        onCommand?(HotkeyInvocation(command: command))
        return true
    }
}
