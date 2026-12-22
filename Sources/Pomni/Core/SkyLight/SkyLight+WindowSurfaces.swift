// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
import PomniLayerCorners
import QuartzCore

extension SkyLight {
    private static let windowTitleKey = "kCGSWindowTitle" as CFString

    func getWindowTitle(_ windowId: UInt32) -> String? {
        Self.windowTitle(windowId, connectionID: getMainConnectionID(), copyProperty: surfaces.copyWindowProperty) {
            let options: CGWindowListOption = [.optionIncludingWindow]
            guard let windowList = CGWindowListCopyWindowInfo(options, CGWindowID(windowId)) as? [[String: Any]],
                  let windowInfo = windowList.first,
                  let title = windowInfo[kCGWindowName as String] as? String
            else { return nil }
            return title
        }
    }

    static func windowTitle(
        _ windowId: UInt32,
        connectionID: Int32,
        copyProperty: SkyLightSurfaceFunctions.CopyWindowPropertyFunc?,
        fallback: () -> String?
    ) -> String? {
        if connectionID != 0, let copyProperty {
            var value: CFTypeRef?
            if copyProperty(connectionID, windowId, windowTitleKey, &value) == .success,
               let title = value as? String
            {
                return title
            }
        }
        return fallback()
    }

    func createBorderWindow(frame: CGRect) -> UInt32 {
        let cid = getMainConnectionID()
        guard cid != 0 else { return 0 }

        var region: CFTypeRef?
        var rect = frame
        _ = surfaces.newRegionWithRect(&rect, &region)
        guard let region else { return 0 }

        var wid: UInt32 = 0
        if surfaces.newWindow(cid, 2, -9999, -9999, region, &wid) != .success {
        }
        return wid
    }

    func attachLayerContext(rootLayer: CALayer, toWindow wid: UInt32) -> NSObject? {
        let cid = getMainConnectionID()
        guard let connection = UInt32(exactly: cid), connection != 0,
              let setWindowLayerContext = surfaces.setWindowLayerContext,
              let context = pomni_layer_context_create(connection, rootLayer)
        else {
            return nil
        }
        guard setWindowLayerContext(cid, wid, context) == .success else {
            pomni_layer_context_invalidate(context)
            return nil
        }
        return context
    }

    func releaseBorderWindow(_ wid: UInt32) {
        let cid = getMainConnectionID()
        guard cid != 0 else { return }
        if surfaces.releaseWindow(cid, wid) != .success {
        }
    }

    @discardableResult
    func setWindowShape(_ wid: UInt32, frame: CGRect) -> Bool {
        let cid = getMainConnectionID()
        guard cid != 0 else { return false }

        var region: CFTypeRef?
        var rect = frame
        _ = surfaces.newRegionWithRect(&rect, &region)
        guard let region else { return false }

        let ok = surfaces.setWindowShape(cid, wid, -9999, -9999, region) == .success
        return ok
    }

    @discardableResult
    func configureWindow(_ wid: UInt32, resolution: Float, opaque: Bool) -> (resolution: Bool, opacity: Bool) {
        let cid = getMainConnectionID()
        guard cid != 0 else { return (false, false) }
        let resolutionOk = surfaces.setWindowResolution(cid, wid, resolution) == .success
        let opacityOk = surfaces.setWindowOpacity(cid, wid, opaque ? 1 : 0) == .success
        return (resolutionOk, opacityOk)
    }

    @discardableResult
    func setWindowBackgroundBlurRadius(_ wid: UInt32, radius: Int) -> Bool {
        let cid = getMainConnectionID()
        guard cid != 0, let setWindowBackgroundBlurRadius = surfaces.setWindowBackgroundBlurRadius else { return false }
        let ok = setWindowBackgroundBlurRadius(cid, wid, Int32(radius)) == .success
        return ok
    }

    @discardableResult
    func setWindowTags(_ wid: UInt32, tags: UInt64) -> Bool {
        let cid = getMainConnectionID()
        guard cid != 0 else { return false }
        var tagsValue = tags
        let ok = surfaces.setWindowTags(cid, wid, &tagsValue, 64) == .success
        return ok
    }

    @discardableResult
    func excludeFromScreencaptureWindowSelection(_ wid: UInt32) -> Bool {
        let cid = getMainConnectionID()
        guard cid != 0, let setWindowProperty = surfaces.setWindowProperty else {
            return false
        }
        let ok = setWindowProperty(cid, wid, screencaptureSelectionExclusionKey, kCFBooleanTrue) == .success
        return ok
    }

    func isExcludedFromScreencaptureWindowSelection(_ wid: UInt32) -> Bool? {
        let cid = getMainConnectionID()
        guard cid != 0, let copyWindowProperty = surfaces.copyWindowProperty else { return nil }
        var value: CFTypeRef?
        guard copyWindowProperty(cid, wid, screencaptureSelectionExclusionKey, &value) == .success,
              let value
        else { return nil }
        return (value as AnyObject) === (kCFBooleanTrue as AnyObject)
    }

    @discardableResult
    func flushWindow(_ wid: UInt32) -> Bool {
        let cid = getMainConnectionID()
        guard cid != 0 else { return false }
        let ok = surfaces.flushWindowContentRegion(cid, wid, nil) == .success
        return ok
    }
}
