// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

extension AXWindowService {
    private static func sizeValue(_ value: CFTypeRef?) -> CGSize? {
        guard let value,
              CFGetTypeID(value) == AXValueGetTypeID()
        else {
            return nil
        }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgSize, &size) else { return nil }
        return size
    }

    static func sizeValue(_ value: Any?) -> CGSize? {
        guard let value else { return nil }
        return sizeValue(value as CFTypeRef)
    }

    static func sizeConstraintInputs(
        from values: CFArray,
        currentSize: CGSize?
    ) -> AXWindowConstraintInputs {
        AXWindowConstraintInputs(
            hasGrowArea: AXAttributeValue.isElement(AXAttributeValue.value(at: 0, in: values)),
            hasZoomButton: AXAttributeValue.isElement(AXAttributeValue.value(at: 1, in: values)),
            subrole: AXAttributeValue.stringValue(AXAttributeValue.value(at: 2, in: values)),
            minSize: sizeValue(AXAttributeValue.value(at: 3, in: values)),
            maxSize: sizeValue(AXAttributeValue.value(at: 4, in: values)),
            currentSize: currentSize
        )
    }

    static func resolvedSizeConstraints(_ inputs: AXWindowConstraintInputs) -> WindowSizeConstraints {
        let resizable = inputs.hasGrowArea
            || inputs.hasZoomButton
            || inputs.subrole == (kAXStandardWindowSubrole as String)
        if !resizable {
            return inputs.currentSize.map(WindowSizeConstraints.fixed(size:)) ?? .unconstrained
        }
        return WindowSizeConstraints(
            minSize: inputs.minSize ?? CGSize(width: 100, height: 100),
            maxSize: inputs.maxSize ?? .zero,
            isFixed: false
        )
    }

    static func sizeConstraints(_ window: AXWindowRef, currentSize: CGSize? = nil) -> WindowSizeConstraints {
        ({
            fetchSizeConstraintsBatched(window, currentSize: currentSize)
        })()
    }

    private static func fetchSizeConstraintsBatched(
        _ window: AXWindowRef,
        currentSize: CGSize? = nil
    ) -> WindowSizeConstraints {
        let attributes: [CFString] = [
            "AXGrowArea" as CFString,
            kAXZoomButtonAttribute as CFString,
            kAXSubroleAttribute as CFString,
            "AXMinSize" as CFString,
            "AXMaxSize" as CFString
        ]

        var values: CFArray?
        let attributesCFArray = attributes as CFArray
        let result = AXUIElementCopyMultipleAttributeValues(
            window.element,
            attributesCFArray,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &values
        )

        let observedSize = currentSize ?? (try? frame(window).size)
        let inputs = if result == .success, let values {
            sizeConstraintInputs(from: values, currentSize: observedSize)
        } else {
            AXWindowConstraintInputs(
                hasGrowArea: false,
                hasZoomButton: false,
                subrole: nil,
                minSize: nil,
                maxSize: nil,
                currentSize: observedSize
            )
        }

        return resolvedSizeConstraints(inputs)
    }
}

extension AXWindowService {
    private enum WindowTypeAttributeIndex: Int {
        case role
        case subrole
        case closeButton
        case fullScreenButton
        case zoomButton
        case minimizeButton
        case main
        case modal
        case fullscreen
        case title
    }

    typealias CollectedFacts = (facts: AXWindowFacts, fullscreenAttribute: Bool??)

    static func collectWindowFacts(
        _ window: AXWindowRef,
        appPolicy: NSApplication.ActivationPolicy?,
        bundleId: String? = nil,
        includeTitle: Bool
    ) -> CollectedFacts {
        ({
            var attributes: [CFString] = [
                kAXRoleAttribute as CFString,
                kAXSubroleAttribute as CFString,
                kAXCloseButtonAttribute as CFString,
                kAXFullScreenButtonAttribute as CFString,
                kAXZoomButtonAttribute as CFString,
                kAXMinimizeButtonAttribute as CFString,
                kAXMainAttribute as CFString,
                kAXModalAttribute as CFString,
                "AXFullScreen" as CFString
            ]
            if includeTitle {
                attributes.append(kAXTitleAttribute as CFString)
            }

            var values: CFArray?
            let result = AXUIElementCopyMultipleAttributeValues(
                window.element,
                attributes as CFArray,
                AXCopyMultipleAttributeOptions(rawValue: 0),
                &values
            )

            guard result == .success,
                  let values,
                  CFArrayGetCount(values) > WindowTypeAttributeIndex.modal.rawValue
            else {
                return (AXWindowDecisionEvidence.unavailable(appPolicy: appPolicy, bundleId: bundleId).facts, nil)
            }

            return (
                collectedWindowFacts(values, appPolicy: appPolicy, bundleId: bundleId, includeTitle: includeTitle),
                .some(AXAttributeValue.value(at: WindowTypeAttributeIndex.fullscreen.rawValue, in: values) as? Bool)
            )
        })()
    }

    private static func collectedWindowFacts(
        _ values: CFArray,
        appPolicy: NSApplication.ActivationPolicy?,
        bundleId: String?,
        includeTitle: Bool
    ) -> AXWindowFacts {
        func attributeValue(_ index: WindowTypeAttributeIndex) -> CFTypeRef? {
            AXAttributeValue.value(at: index.rawValue, in: values)
        }

        let fullscreenButtonValue = attributeValue(.fullScreenButton)
        let buttonState = fullscreenButtonState(fullscreenButtonValue)
        return makeWindowFacts(
            AXWindowFactAttributeValues(
                role: AXAttributeValue.stringValue(attributeValue(.role)),
                subrole: AXAttributeValue.stringValue(attributeValue(.subrole)),
                title: includeTitle ? AXAttributeValue.stringValue(attributeValue(.title)) : nil,
                closeButton: attributeValue(.closeButton),
                fullscreenButton: fullscreenButtonValue,
                fullscreenButtonEnabled: buttonState.enabled,
                zoomButton: attributeValue(.zoomButton),
                minimizeButton: attributeValue(.minimizeButton),
                main: attributeValue(.main),
                modal: attributeValue(.modal)
            ),
            appPolicy: appPolicy,
            bundleId: bundleId,
            attributeFetchSucceeded: buttonState.succeeded
        )
    }

    private static func fullscreenButtonState(_ value: CFTypeRef?) -> (enabled: Bool?, succeeded: Bool) {
        let evidence = fullscreenButtonEvidence(value)
        guard evidence.succeeded else { return (nil, false) }
        guard let buttonElement = evidence.element else { return (nil, true) }
        var enabledValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            buttonElement,
            kAXEnabledAttribute as CFString,
            &enabledValue
        )
        return fullscreenButtonEnabledState(result: result, value: enabledValue)
    }

    static func fullscreenButtonEnabledState(
        result: AXError,
        value: CFTypeRef?
    ) -> (enabled: Bool?, succeeded: Bool) {
        switch result {
        case .success:
            break
        case .noValue,
             .attributeUnsupported:
            return (nil, true)
        default:
            return (nil, false)
        }
        guard let value else { return (nil, true) }
        guard let enabled = value as? Bool else { return (nil, false) }
        return (enabled, true)
    }

    static func makeWindowFacts(
        _ attributes: AXWindowFactAttributeValues,
        appPolicy: NSApplication.ActivationPolicy?,
        bundleId: String?,
        attributeFetchSucceeded: Bool
    ) -> AXWindowFacts {
        AXWindowFacts(
            role: attributes.role,
            subrole: attributes.subrole,
            title: attributes.title,
            hasCloseButton: resolvedAttribute(attributes.closeButton),
            hasFullscreenButton: resolvedAttribute(attributes.fullscreenButton),
            fullscreenButtonEnabled: attributes.fullscreenButtonEnabled,
            hasZoomButton: resolvedAttribute(attributes.zoomButton),
            hasMinimizeButton: resolvedAttribute(attributes.minimizeButton),
            appPolicy: appPolicy,
            bundleId: bundleId,
            attributeFetchSucceeded: attributeFetchSucceeded,
            isMain: attributes.main as? Bool,
            isModal: attributes.modal as? Bool
        )
    }

    static func resolvedAttribute(_ value: Any?) -> Bool {
        guard let value else { return false }
        return AXAttributeValue.isElement(value as CFTypeRef)
    }

    static func fullscreenButtonEvidence(_ value: Any?) -> AXFullscreenButtonEvidence {
        guard let value else { return .absent }
        let cfValue = value as CFTypeRef
        let typeId = CFGetTypeID(cfValue)
        if typeId == CFNullGetTypeID() {
            return .absent
        }
        if typeId == AXUIElementGetTypeID() {
            return .present(unsafeDowncast(cfValue, to: AXUIElement.self))
        }
        guard typeId == AXValueGetTypeID() else {
            return .failed
        }
        let axValue = unsafeDowncast(cfValue, to: AXValue.self)
        guard AXValueGetType(axValue) == .axError else {
            return .failed
        }
        var error = AXError.success
        guard AXValueGetValue(axValue, .axError, &error) else {
            return .failed
        }
        switch error {
        case .noValue,
             .attributeUnsupported:
            return .absent
        default:
            return .failed
        }
    }

    static func heuristicDisposition(
        for facts: AXWindowFacts,
        overriddenWindowType: AXWindowType? = nil
    ) -> AXWindowHeuristicDisposition {
        if let overriddenWindowType {
            let disposition: WindowDecisionDisposition = overriddenWindowType == .tiling ? .managed : .floating
            return AXWindowHeuristicDisposition(disposition: disposition, reasons: [])
        }

        if !facts.attributeFetchSucceeded {
            return AXWindowHeuristicDisposition(
                disposition: .undecided,
                reasons: [.attributeFetchFailed]
            )
        }

        let hasAnyButton = facts.hasCloseButton
            || facts.hasFullscreenButton
            || facts.hasZoomButton
            || facts.hasMinimizeButton

        if facts.appPolicy == .accessory && !facts.hasCloseButton {
            return AXWindowHeuristicDisposition(
                disposition: .floating,
                reasons: [.accessoryWithoutClose]
            )
        }

        if !hasAnyButton && facts.subrole != kAXStandardWindowSubrole as String {
            return AXWindowHeuristicDisposition(
                disposition: .floating,
                reasons: [.noButtonsOnNonStandardSubrole]
            )
        }

        if let subrole = facts.subrole,
           subrole != (kAXStandardWindowSubrole as String)
        {
            return AXWindowHeuristicDisposition(
                disposition: .floating,
                reasons: [.nonStandardSubrole]
            )
        }

        if !facts.hasFullscreenButton {
            return AXWindowHeuristicDisposition(
                disposition: .floating,
                reasons: [.missingFullscreenButton]
            )
        }

        if facts.fullscreenButtonEnabled != true {
            return AXWindowHeuristicDisposition(
                disposition: .floating,
                reasons: [.disabledFullscreenButton]
            )
        }

        return AXWindowHeuristicDisposition(
            disposition: .managed,
            reasons: []
        )
    }
}

extension AXWindowService {
    private struct FrameWriteOptions {
        let currentFrameHint: CGRect?
        let components: AXFrameComponents
        let verify: Bool
    }

    private enum FrameWriteAttribute {
        case size
        case position
    }

    static func frameWriteOrder(
        currentFrame: CGRect?,
        targetFrame: CGRect,
        canSkipMatchingSize: Bool = false
    ) -> AXFrameWriteOrder {
        guard let currentFrame else {
            return .sizeThenPosition
        }
        if canSkipMatchingSize, currentFrame.size == targetFrame.size {
            return .positionWithMatchingSize
        }
        if targetFrame.width > currentFrame.width + 0.5 || targetFrame.height > currentFrame.height + 0.5 {
            return .positionThenSize
        }
        return .sizeThenPosition
    }

    static func setFrame(
        _ window: AXWindowRef,
        frame: CGRect,
        currentFrameHint: CGRect? = nil,
        components: AXFrameComponents = .all,
        verify: Bool = true
    ) -> AXFrameWriteResult {
        setFrame(
            window,
            frame: frame,
            options: FrameWriteOptions(currentFrameHint: currentFrameHint, components: components, verify: verify)
        )
    }

    private static func setFrame(
        _ window: AXWindowRef,
        frame: CGRect,
        options: FrameWriteOptions
    ) -> AXFrameWriteResult {
        let currentFrameHint = options.currentFrameHint
        let components = options.components
        let verify = options.verify
        precondition(!components.isEmpty)
        var currentFrame = currentFrameHint
        if components == .all, currentFrame == nil {
            currentFrame = try? self.frame(window)
        }
        let canSkipMatchingSize = !verify && currentFrameHint == nil
        let writeOrder = components == .all
            ? frameWriteOrder(currentFrame: currentFrame, targetFrame: frame, canSkipMatchingSize: canSkipMatchingSize)
            : .sizeThenPosition
        let axFrame = convertToAX(frame)
        var position = CGPoint(x: axFrame.origin.x, y: axFrame.origin.y)
        var size = CGSize(width: axFrame.size.width, height: axFrame.size.height)
        let positionValue = components.contains(.position) ? AXValueCreate(.cgPoint, &position) : nil
        let writesSize = components.contains(.size) && writeOrder != .positionWithMatchingSize
        let sizeValue = writesSize ? AXValueCreate(.cgSize, &size) : nil
        guard !components.contains(.position) || positionValue != nil,
              !writesSize || sizeValue != nil
        else {
            return .skipped(
                targetFrame: frame,
                currentFrameHint: currentFrameHint,
                failureReason: .valueCreationFailed,
                components: components
            )
        }

        let (sizeError, positionError) = setFrameAttributes(
            window, values: (sizeValue, positionValue), order: writeOrder
        )

        let observedFrame = verify ? (try? self.frame(window)) : nil

        let failureReason = frameWriteFailure(
            errors: (sizeError, positionError), observedFrame: observedFrame, frame: frame, options: options
        )

        return AXFrameWriteResult(
            observedFrame: observedFrame,
            writeOrder: writeOrder,
            sizeError: sizeError,
            positionError: positionError,
            failureReason: failureReason,
            components: components
        )
    }

    private static func frameWriteFailure(
        errors: (size: AXError, position: AXError),
        observedFrame: CGRect?,
        frame: CGRect,
        options: FrameWriteOptions
    ) -> AXFrameWriteFailureReason? {
        if errors.size != .success {
            mapFrameWriteFailure(errors.size, attribute: .size)
        } else if errors.position != .success {
            mapFrameWriteFailure(errors.position, attribute: .position)
        } else if !options.verify {
            nil
        } else if let observedFrame {
            axFrameMatches(observedFrame, target: frame, components: options.components) ? nil : .verificationMismatch
        } else {
            .readbackFailed
        }
    }

    private static func setFrameAttributes(
        _ window: AXWindowRef,
        values: (size: AXValue?, position: AXValue?),
        order: AXFrameWriteOrder
    ) -> (AXError, AXError) {
        var positionError: AXError = .success
        var sizeError: AXError = .success

        func setSize() -> AXError {
            guard let sizeValue = values.size else { return .success }
            return AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, sizeValue)
        }

        func setPosition() -> AXError {
            guard let positionValue = values.position else { return .success }
            return AXUIElementSetAttributeValue(
                window.element,
                kAXPositionAttribute as CFString,
                positionValue
            )
        }

        switch order {
        case .positionWithMatchingSize:
            positionError = setPosition()
        case .sizeThenPosition:
            sizeError = setSize()
            positionError = setPosition()
        case .positionThenSize:
            positionError = setPosition()
            sizeError = setSize()
        }

        return (sizeError, positionError)
    }

    private static func elapsedNanoseconds(since start: UInt64) -> UInt64 {
        let end = DispatchTime.now().uptimeNanoseconds
        return end >= start ? end - start : 0
    }

    private static func convertToAX(_ rect: CGRect) -> CGRect {
        ScreenCoordinateSpace.toWindowServer(rect: rect)
    }

    private static func mapFrameWriteFailure(
        _ error: AXError,
        attribute: FrameWriteAttribute
    ) -> AXFrameWriteFailureReason {
        if error == .invalidUIElement || error == .cannotComplete {
            return .staleElement
        }

        return switch attribute {
        case .size:
            .sizeWriteFailed(error)
        case .position:
            .positionWriteFailed(error)
        }
    }
}

extension AXWindowService {
    static let finderBundleId = "com.apple.finder"
    static let finderQuickLookSubrole = "Quick Look"

    static func isFinderQuickLook(bundleId: String?, role: String?, subrole: String?) -> Bool {
        bundleId == finderBundleId && role == kAXWindowRole as String && subrole == finderQuickLookSubrole
    }

    static func isSystemModalSurface(role: String?, subrole: String?) -> Bool {
        role == kAXSheetRole as String
            || subrole == kAXDialogSubrole as String
            || subrole == kAXSystemDialogSubrole as String
    }

    static func isSystemModalSurface(_ window: AXWindowRef) -> Bool {
        let attributes = roleAndSubrole(window)
        return isSystemModalSurface(role: attributes.role, subrole: attributes.subrole)
    }

    static func isFullscreen(_ window: AXWindowRef) -> Bool {
        isFullscreen(window, subrole: subrole(window))
    }

    static func isFullscreen(
        _ window: AXWindowRef,
        subrole: String?,
        fullscreenAttribute: Bool? = nil,
        fullscreenAttributeWasRead: Bool = false
    ) -> Bool {
        ({
            if subrole == "AXFullScreenWindow" {
                return true
            }

            var resolvedFullscreenAttribute = fullscreenAttribute
            if !fullscreenAttributeWasRead {
                var value: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(window.element, "AXFullScreen" as CFString, &value)
                resolvedFullscreenAttribute = result == .success ? value as? Bool : nil
            }
            if let resolvedFullscreenAttribute {
                return resolvedFullscreenAttribute
            }

            if let frame = try? frame(window) {
                return isFullscreenFrame(frame)
            }

            return false
        })()
    }

    static func isFullscreenAttributeSet(_ window: AXWindowRef) -> Bool {
        ({
            if let subrole = subrole(window), subrole == "AXFullScreenWindow" {
                return true
            }

            var value: CFTypeRef?
            let fullScreenAttribute = "AXFullScreen" as CFString
            let result = AXUIElementCopyAttributeValue(
                window.element,
                fullScreenAttribute,
                &value
            )
            if result == .success, let boolValue = value as? Bool {
                return boolValue
            }

            return false
        })()
    }

    static func setNativeFullscreen(_ window: AXWindowRef, fullscreen: Bool) -> Bool {
        ({
            let fullScreenAttribute = "AXFullScreen" as CFString
            let result = AXUIElementSetAttributeValue(
                window.element,
                fullScreenAttribute,
                fullscreen as CFBoolean
            )
            return result == .success
        })()
    }

    private static func isFullscreenFrame(_ frame: CGRect) -> Bool {
        let center = frame.center
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else {
            return false
        }
        return frame.approximatelyEqual(to: screen.frame, tolerance: FrameTolerance.screenMatch)
    }
}

extension AXWindowService {
    static func frame(_ window: AXWindowRef) throws(AXErrorWrapper) -> CGRect {
        try readFrame(window, convert: ScreenCoordinateSpace.toAppKit(rect:))
    }

    @MainActor
    static func floatingFrameObservation(_ window: AXWindowRef) -> ScreenCoordinateSpace.FloatingFrameObservation? {
        if let frame = SkyLight.shared.getWindowBounds(UInt32(windowId(window))) {
            return ScreenCoordinateSpace.floatingFrameObservation(rect: frame)
        }
        return try? readFrame(window, convert: ScreenCoordinateSpace.floatingFrameObservation(rect:))
    }

    private static func readFrame<Frame>(
        _ window: AXWindowRef,
        convert: (CGRect) -> Frame
    ) throws(AXErrorWrapper) -> Frame {
        try { () throws(AXErrorWrapper) -> Frame in
            let attributes = [
                kAXPositionAttribute as CFString,
                kAXSizeAttribute as CFString
            ] as CFArray
            var valuesPtr: CFArray?
            let result = AXUIElementCopyMultipleAttributeValues(
                window.element,
                attributes,
                .init(),
                &valuesPtr
            )
            guard result == .success,
                  let values = valuesPtr,
                  CFArrayGetCount(values) == 2,
                  let posRaw = AXAttributeValue.value(at: 0, in: values),
                  let sizeRaw = AXAttributeValue.value(at: 1, in: values)
            else { throw .cannotGetAttribute }
            guard CFGetTypeID(posRaw) == AXValueGetTypeID(),
                  CFGetTypeID(sizeRaw) == AXValueGetTypeID()
            else { throw .cannotGetAttribute }
            var pos = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(unsafeDowncast(posRaw, to: AXValue.self), .cgPoint, &pos),
                  AXValueGetValue(unsafeDowncast(sizeRaw, to: AXValue.self), .cgSize, &size)
            else { throw .cannotGetAttribute }
            return convert(CGRect(origin: pos, size: size))
        }()
    }

    @MainActor
    static func fastFrame(_ window: AXWindowRef) -> CGRect? {
        guard let frame = SkyLight.shared.getWindowBounds(UInt32(windowId(window))) else { return nil }
        return ScreenCoordinateSpace.toAppKit(rect: frame)
    }

    @MainActor
    static func framePreferFast(_ window: AXWindowRef) -> CGRect? {
        fastFrame(window)
    }
}

extension AXWindowService {
    static func isMinimized(_ window: AXWindowRef) -> Bool? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            window.element,
            kAXMinimizedAttribute as CFString,
            &value
        )
        return result == .success ? value as? Bool : nil
    }

    static func isMinimized(_ window: AXWindowRef, messagingTimeout: Float) -> Bool? {
        guard AXUIElementSetMessagingTimeout(window.element, messagingTimeout) == .success else { return nil }
        defer { AXUIElementSetMessagingTimeout(window.element, 0) }
        return isMinimized(window)
    }

    static func unminimize(_ window: AXWindowRef) -> Bool {
        ({
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) ==
                .success
        })()
    }
}
