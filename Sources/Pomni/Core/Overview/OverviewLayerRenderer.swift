// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import CoreGraphics
import CoreText
import Foundation
import QuartzCore

@MainActor
final class OverviewLayerRenderer {
    typealias Colors = OverviewRenderStyle.Colors
    typealias Metrics = OverviewRenderStyle.Metrics
    static let searchPlaceholder = "Type to search…"
    static let closeRevealKey = "overview.closeReveal"

    let root = CALayer()
    private let backdropGroup = CALayer()
    weak var glassLayer: CALayer?
    private var presentationProgress: Double = 0
    var ribbonMasks: [WindowHandle: CALayer] = [:]
    private let backdrop = CALayer()
    private let completionLayer = CALayer()
    private(set) var activeTransition: OverviewNativeTransition?
    var reflowTransition: OverviewNativeTransition?
    private var reflowGeneration: UInt64 = 0
    var reflowArrivals: Set<WindowHandle> = []
    let camera = OverviewPinchCamera()
    let content = CALayer()
    let workspaceChrome = CALayer()
    private let cards = CALayer()
    let overflowPills = CALayer()
    let dropTarget = CAShapeLayer()
    let selectionOutline = CAShapeLayer()
    var searchFieldLayout: SearchFieldLayout?
    let search = CALayer()
    let searchText = OverviewRenderer.textLayer(
        size: OverviewLayoutMetrics.searchFontSize,
        color: Colors.searchPlaceholder
    )
    let searchStatus = OverviewRenderer.textLayer(size: 12, color: Colors.searchCount, alignment: .right)
    let searchClear = CAShapeLayer()
    private(set) var windowLayers: [WindowHandle: OverviewWindowLayer] = [:]
    var previewForHandle: ((WindowHandle) -> OverviewPreviewFrame?)?
    var wallpaperForDisplay: ((CGDirectDisplayID, Int) -> CGImage?)?
    private let displayId: CGDirectDisplayID
    var chromeLayout: OverviewLayout?
    var chromeSections: [WorkspaceDescriptor.ID: CALayer] = [:]
    var tabControlLayers: [WindowHandle: CALayer] = [:]
    var columnLayers: [WorkspaceDescriptor.ID: [Int: CALayer]] = [:]
    var ribbonLayers: [WorkspaceDescriptor.ID: (wallpaper: CALayer, shade: CALayer)] = [:]
    private var previewAnimationsEnabled = true
    var contentsScale: CGFloat = 1

    init(displayId: CGDirectDisplayID = CGMainDisplayID()) {
        self.displayId = displayId
        root.masksToBounds = true
        root.addSublayer(backdropGroup)
        backdropGroup.addSublayer(backdrop)
        root.addSublayer(completionLayer)
        root.addSublayer(camera.layer)
        camera.layer.addSublayer(content)
        content.addSublayer(workspaceChrome)
        content.addSublayer(cards)
        content.addSublayer(overflowPills)
        content.addSublayer(dropTarget)
        content.addSublayer(selectionOutline)
        root.addSublayer(search)
        search.addSublayer(searchText)
        search.addSublayer(searchStatus)
        search.addSublayer(searchClear)
        searchText.truncationMode = .start
        searchClear.backgroundColor = Colors.searchClearBackground
        searchClear.cornerRadius = 9
        searchClear.strokeColor = Colors.searchClearMark
        searchClear.lineWidth = 1.5
        searchClear.lineCap = .round
        let clearMark = CGMutablePath()
        clearMark.move(to: CGPoint(x: 6, y: 6))
        clearMark.addLine(to: CGPoint(x: 12, y: 12))
        clearMark.move(to: CGPoint(x: 12, y: 6))
        clearMark.addLine(to: CGPoint(x: 6, y: 12))
        searchClear.path = clearMark
        selectionOutline.fillColor = nil
        selectionOutline.lineWidth = 2
        search.backgroundColor = Colors.searchBarBackground
        search.borderColor = Colors.searchBarBorder
        search.borderWidth = Metrics.searchBarBorderWidth
        search.cornerRadius = Metrics.searchBarCornerRadius
        search.masksToBounds = true
        dropTarget.fillColor = Colors.dropTarget
        dropTarget.strokeColor = Colors.dropTarget
        dropTarget.lineWidth = Metrics.dropOutlineWidth
    }

    func updateLayout(
        _ layout: OverviewLayout,
        state: OverviewRenderState,
        update: OverviewLayoutUpdate = .preserve,
        animationsEnabled: Bool = true
    ) {
        previewAnimationsEnabled = animationsEnabled
        if !animationsEnabled {
            for layers in windowLayers.values { layers.finishPreviewReveal() }
        }
        if update == .immediate || !animationsEnabled { cancelReflow() }
        let reflow = (update == .structural || update == .viewport) && animationsEnabled
            && state.progress == 1 && activeTransition == nil && !root.bounds.isEmpty
        var chromeMotion = reflow || reflowTransition != nil
            ? (tabMotionLayers + columnMotionLayers + ribbonMotionLayers).map { OverviewLayerMotion($0) } : []
        if reflow, update == .structural {
            reflowArrivals = Set(layout.workspaceSections.flatMap { section in
                section.windows.compactMap { window in
                    window.isDisplayed && windowLayers[window.handle]?.root.isHidden != false ? window.handle : nil
                }
            })
        }
        OverviewRenderer.withoutAnimation {
            reconcileWindows(layout)
            chromeMotion.append(contentsOf: rebuildWorkspaceChrome(layout))
            updateSearch(layout, state: state)
            updateDropTarget(layout)
            updateSelectionOutline(layout, state: state)
        }
        if reflow {
            reflowGeneration &+= 1
            reflowTransition = OverviewNativeTransition(
                generation: reflowGeneration,
                startTime: CACurrentMediaTime(),
                from: 0,
                to: 1
            )
            updatePresentation(layout, state: state, replacing: true)
            reflowArrivals.removeAll(keepingCapacity: true)
        }
        if let reflowTransition {
            for motion in chromeMotion {
                motion.apply(reflowTransition, at: CACurrentMediaTime(), replacing: reflow)
            }
        }
    }

    func installAnimation(
        _ transition: OverviewNativeTransition,
        layout: OverviewLayout,
        state: OverviewRenderState,
        completion: OverviewAnimationCompletion
    ) {
        reflowTransition = nil
        reflowArrivals.removeAll(keepingCapacity: true)
        for mask in ribbonMasks.values { OverviewLayerMotion.remove(from: mask) }
        activeTransition = transition
        updatePresentation(layout, state: state, replacing: true)
        let animation = transition.makeAnimation(keyPath: "opacity")
        animation.beginTime = completionLayer.convertTime(transition.startTime, from: nil)
        animation.fromValue = 0
        animation.toValue = 1
        animation.delegate = completion
        completionLayer.add(animation, forKey: "overview.completion")
        root.removeAnimation(forKey: Self.closeRevealKey)
        if let reveal = transition.makeCloseReveal() {
            reveal.beginTime = root.convertTime(transition.startTime, from: nil)
            root.add(reveal, forKey: Self.closeRevealKey)
        }
    }

    func cancelAnimation() {
        activeTransition = nil
        reflowTransition = nil
        reflowArrivals.removeAll(keepingCapacity: true)
        completionLayer.removeAnimation(forKey: "overview.completion")
        if root.animation(forKey: Self.closeRevealKey) != nil {
            OverviewRenderer.withoutAnimation {
                root.opacity = OverviewLayerMotion.displayedOpacity(of: root, animationKey: Self.closeRevealKey)
                root.removeAnimation(forKey: Self.closeRevealKey)
            }
        }
        for layer in [backdropGroup, content, workspaceChrome, overflowPills, dropTarget, selectionOutline, search] {
            OverviewLayerMotion.remove(from: layer)
        }
        if let glassLayer { OverviewLayerMotion.remove(from: glassLayer) }
        for layers in windowLayers.values { layers.cancelAnimation() }
        for mask in ribbonMasks.values { OverviewLayerMotion.remove(from: mask) }
        for control in tabMotionLayers { OverviewLayerMotion.remove(from: control) }
        for layer in columnMotionLayers + ribbonMotionLayers { OverviewLayerMotion.remove(from: layer) }
    }

    func windowHit(at point: CGPoint, layout: OverviewLayout) -> OverviewLayout.WindowHit? {
        let displayedContent = OverviewLayerMotion.displayedFrame(of: content)
        let local = CGPoint(x: point.x - displayedContent.minX, y: point.y - displayedContent.minY)
        for section in layout.workspaceSections.reversed() {
            for window in section.windows.reversed() where window.matchesSearch && window.isDisplayed {
                let clip = section.clipFrame(for: window)
                if presentationProgress == 1, activeTransition == nil, !clip.isEmpty, !clip.contains(local) { continue }
                if let close = windowLayers[window.handle]?.hit(at: local) {
                    return OverviewLayout.WindowHit(window: window, isCloseButton: close)
                }
            }
        }
        return nil
    }

    func updatePresentation(_ layout: OverviewLayout, state: OverviewRenderState, replacing: Bool = false) {
        let time = CACurrentMediaTime()
        if !replacing, reflowTransition != nil, !isReflowing { reflowTransition = nil }
        presentationProgress = state.progress
        let motion = activeTransition.map(captureMotion)
            ?? (reflowTransition == nil ? [] : [OverviewLayerMotion(content)])
        let visible = visibleContentRect(for: layout, state: state)
        OverviewRenderer.withoutAnimation {
            root.frame = state.bounds
            root.opacity = 1
            backdropGroup.frame = root.bounds
            glassLayer?.opacity = Float(state.progress)
            backdrop.frame = root.bounds
            backdrop.backgroundColor = state.palette.backdrop
            backdropGroup.opacity = Float(state.progress)
            content.frame = root.bounds.offsetBy(dx: 0, dy: -layout.scrollOffset * CGFloat(state.progress))
            workspaceChrome.opacity = Float(state.progress)
            overflowPills.opacity = Float(state.progress)
            dropTarget.opacity = Float(state.progress)
            selectionOutline.opacity = Float(state.progress)
            search.opacity = Float(state.progress)
            for control in tabControlLayers.values { control.opacity = Float(state.progress) }
            for section in layout.workspaceSections {
                chromeSections[section.workspaceId]?.isHidden = activeTransition == nil && !OverviewRenderGeometry
                    .shouldRender(
                        frame: OverviewRenderGeometry.sectionCullingFrame(section, progress: state.progress),
                        visibleContentRect: visible
                    )
                updateWindowPresentation(
                    section,
                    anchored: section.workspaceId == layout.anchorWorkspaceId,
                    state: state,
                    visible: visible,
                    pass: (replacing, time)
                )
            }
            if let transition = activeTransition ?? reflowTransition {
                for snapshot in motion { snapshot.apply(transition, at: time, replacing: replacing) }
            }
        }
    }

    func updateHover(from previous: WindowHandle?, layout: OverviewLayout, state: OverviewRenderState) {
        OverviewRenderer.withoutAnimation {
            let handles: InlineArray<2, WindowHandle?> = [previous, state.hoveredWindowHandle]
            for index in handles.indices {
                guard let handle = handles[index], let window = layout.window(for: handle) else { continue }
                windowLayers[handle]?.updateEmphasis(window, state: state)
            }
        }
    }

    private func captureMotion(for transition: OverviewNativeTransition) -> [OverviewLayerMotion] {
        [OverviewLayerMotion(backdropGroup), OverviewLayerMotion(content)]
            + (glassLayer.map { [OverviewLayerMotion($0)] } ?? [])
            + [workspaceChrome, overflowPills, dropTarget, selectionOutline, search]
            .map { OverviewLayerMotion($0, response: transition.chromeExitResponse) }
            + tabMotionLayers.map { OverviewLayerMotion($0, response: transition.chromeExitResponse) }
            + ribbonMotionLayers.map { OverviewLayerMotion($0) }
    }

    func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle, animated: Bool = true) {
        guard let layers = windowLayers[handle] else { return }
        layers.updatePreview(frame, animated: animated && previewAnimationsEnabled && !layers.root.isHidden)
    }

    func clearPreviews() {
        for layers in windowLayers.values { layers.updatePreview(nil) }
    }

    func updateContentsScale(_ scale: CGFloat) {
        guard scale != contentsScale else { return }
        contentsScale = scale
        OverviewRenderer.withoutAnimation { updateScale(in: root) }
    }

    private func updateScale(in layer: CALayer) {
        layer.contentsScale = contentsScale
        for sublayer in layer.sublayers ?? [] { updateScale(in: sublayer) }
    }

    private func reconcileWindows(_ layout: OverviewLayout) {
        let handles = Set(layout.workspaceSections.flatMap { $0.windows.map(\.handle) })
        for handle in windowLayers.keys where !handles.contains(handle) {
            if let removed = windowLayers.removeValue(forKey: handle) {
                removed.updatePreview(nil)
                removed.root.removeFromSuperlayer()
                ribbonMasks.removeValue(forKey: handle)
            }
        }
        var order: [CALayer] = []
        order.reserveCapacity(handles.count)
        for section in layout.workspaceSections {
            for window in section.windows {
                let layers: OverviewWindowLayer
                if let existing = windowLayers[window.handle] {
                    layers = existing
                } else {
                    layers = OverviewWindowLayer()
                    windowLayers[window.handle] = layers
                    let mask = CALayer()
                    mask.backgroundColor = CGColor(gray: 1, alpha: 1)
                    ribbonMasks[window.handle] = mask
                    cards.addSublayer(layers.root)
                    layers.updatePreview(previewForHandle?(window.handle))
                }
                layers.updateContent(window, contentsScale: contentsScale)
                order.append(layers.root)
            }
        }
        if cards.sublayers?.elementsEqual(order, by: ===) != true { cards.sublayers = order }
    }
}

extension OverviewLayerRenderer {
    func rebuildWorkspaceChrome(_ layout: OverviewLayout) -> [OverviewLayerMotion] {
        guard workspaceChromeNeedsUpdate(layout) else { return [] }
        chromeLayout = layout
        workspaceChrome.sublayers = nil
        overflowPills.sublayers = nil
        var tabHandles: Set<WindowHandle> = []
        var newMaskMotion: [OverviewLayerMotion] = []
        chromeSections.removeAll(keepingCapacity: true)
        let workspaceIds = Set(layout.workspaceSections.map(\.workspaceId))
        for id in columnLayers.keys where !workspaceIds.contains(id) { columnLayers.removeValue(forKey: id) }
        for id in ribbonLayers.keys where !workspaceIds.contains(id) { ribbonLayers.removeValue(forKey: id) }
        for section in layout.workspaceSections {
            let sectionLayer = CALayer()
            workspaceChrome.addSublayer(sectionLayer)
            chromeSections[section.workspaceId] = sectionLayer
            addRibbon(for: section, frame: layout.backgroundFrame(for: section), to: sectionLayer)
            let color = section.isActive ? Colors.workspaceLabelActive : Colors.workspaceLabelInactive
            let label = OverviewRenderer.textLayer(size: 16, color: color)
            label.string = section.isActive ? "✓ \(section.name)" : section.name
            label.frame = section.labelFrame
            label.contentsScale = contentsScale
            sectionLayer.addSublayer(label)
            addColumnChrome(section, layout: layout, to: sectionLayer)
            for control in layout.tabControls(for: section) {
                guard let window = layout.window(for: control.handle),
                      let card = windowLayers[control.handle] else { continue }
                if let motion = reconcileTabControl(control, window: window, card: card) {
                    newMaskMotion.append(motion)
                }
                tabHandles.insert(control.handle)
            }
            for pill in layout.overflowPills(for: section) {
                overflowPills.addSublayer(makeOverflowPillLayer(pill))
            }
        }
        if let target = layout.newWorkspaceTarget {
            let layer = makeControlLayer(frame: target.frame, label: "+")
            workspaceChrome.addSublayer(layer)
        }
        for handle in tabControlLayers.keys where !tabHandles.contains(handle) {
            tabControlLayers.removeValue(forKey: handle)?.removeFromSuperlayer()
        }
        return newMaskMotion
    }

    private func reconcileTabControl(
        _ control: OverviewTabControl,
        window: OverviewWindowItem,
        card: OverviewWindowLayer
    ) -> OverviewLayerMotion? {
        let frame = control.frame.offsetBy(dx: -window.overviewFrame.minX, dy: -window.overviewFrame.minY)
        let previousLayer = tabControlLayers[control.handle]
        let layer: CALayer
        if let previousLayer,
           previousLayer.sublayers?.first?.isHidden == (control.style == .pickerOnly)
        {
            layer = previousLayer
        } else {
            previousLayer?.removeFromSuperlayer()
            layer = CALayer()
        }
        layer.frame = frame
        updateTabControlLayer(layer, control: control)
        layer.mask = nil
        if layer.superlayer !== card.root { card.root.addSublayer(layer) }
        tabControlLayers[control.handle] = layer
        return nil
    }

    func addRibbon(for section: OverviewWorkspaceSection, frame: CGRect, to sectionLayer: CALayer) {
        guard !frame.isEmpty else {
            ribbonLayers.removeValue(forKey: section.workspaceId)
            return
        }
        let layers = ribbonLayers[section.workspaceId] ?? (wallpaper: CALayer(), shade: CALayer())
        ribbonLayers[section.workspaceId] = layers
        let clip = CALayer()
        clip.frame = section.ribbonFrame.isEmpty ? frame : section.ribbonFrame
        clip.bounds = clip.frame
        clip.cornerRadius = Metrics.ribbonCornerRadius
        clip.masksToBounds = true
        clip.borderWidth = section.isActive ? Metrics.activeRibbonBorderWidth : 0
        clip.borderColor = section.isActive ? Colors.ribbonBorderActive : nil
        sectionLayer.addSublayer(clip)
        let ribbon = layers.wallpaper
        ribbon.frame = frame
        ribbon.cornerRadius = Metrics.ribbonCornerRadius
        ribbon.masksToBounds = true
        ribbon.backgroundColor = Colors.ribbonFallback
        ribbon.contentsGravity = .resizeAspectFill
        if let displayId = section.displayId {
            let pixelSize = OverviewWallpaperCache.bucketedPixelSize(frame.width * contentsScale)
            ribbon.contents = wallpaperForDisplay?(displayId, pixelSize)
        } else {
            ribbon.contents = nil
        }
        clip.addSublayer(ribbon)
        let shade = layers.shade
        shade.frame = frame
        shade.cornerRadius = Metrics.ribbonCornerRadius
        shade.backgroundColor = section.isActive ? Colors.ribbonShadeActive : Colors.ribbonShadeInactive
        clip.addSublayer(shade)
        if section.isActive, clip.bounds.width >= 24, clip.bounds.height >= 24 {
            let pillHeight = min(max(12, clip.bounds.height * 0.4), 36)
            let pill = CALayer()
            pill.backgroundColor = Colors.workspaceLabelActive
            pill.cornerRadius = Metrics.activeRibbonPillWidth / 2
            pill.frame = CGRect(
                x: clip.bounds.minX + Metrics.activeRibbonPillInset,
                y: clip.bounds.midY - pillHeight / 2,
                width: Metrics.activeRibbonPillWidth,
                height: pillHeight
            )
            clip.addSublayer(pill)
        }
    }

    func makeOverflowPillLayer(_ pill: OverviewOverflowPill) -> CALayer {
        let leading = pill.orientation == .horizontal ? "←" : "↓"
        let trailing = pill.orientation == .horizontal ? "→" : "↑"
        let label = pill.edge == .leading ? "\(leading) \(pill.count)" : "\(pill.count) \(trailing)"
        return makeControlLayer(frame: pill.frame, label: label)
    }

    func makeControlLayer(frame: CGRect, label: String) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.backgroundColor = Colors.overflowPillBackground
        layer.cornerRadius = min(frame.height / 2, 12)
        let text = OverviewRenderer.textLayer(size: 12, color: Colors.textWhite, alignment: .center)
        text.string = label
        text.frame = CGRect(x: 0, y: (frame.height - 15) / 2, width: frame.width, height: 15)
        text.contentsScale = contentsScale
        layer.addSublayer(text)
        return layer
    }

    private func updateTabControlLayer(_ layer: CALayer, control: OverviewTabControl) {
        layer.backgroundColor = Colors.overflowPillBackground
        layer.cornerRadius = min(layer.bounds.height / 2, 12)
        if layer.sublayers == nil {
            layer.sublayers = OverviewTabControl.Segment.allCases.map { _ in
                OverviewRenderer.textLayer(size: 12, color: Colors.textWhite, alignment: .center)
            }
        }
        for (segment, child) in zip(OverviewTabControl.Segment.allCases, layer.sublayers ?? []) {
            guard let text = child as? CATextLayer else { continue }
            text.isHidden = control.style == .pickerOnly && segment != .picker
            guard !text.isHidden else { continue }
            let frame = control.frame(for: segment).offsetBy(dx: -control.frame.minX, dy: -control.frame.minY)
            text.frame = CGRect(x: frame.minX, y: (frame.height - 15) / 2, width: frame.width, height: 15)
            text.string = control.label(for: segment)
            text.opacity = control.isEnabled(segment) ? 1 : 0.35
            text.contentsScale = contentsScale
        }
    }

    func workspaceChromeNeedsUpdate(_ layout: OverviewLayout) -> Bool {
        guard let previous = chromeLayout,
              previous.niriColumnsByWorkspace == layout.niriColumnsByWorkspace,
              previous.newWorkspaceTarget?.frame == layout.newWorkspaceTarget?.frame,
              previous.workspaceSections.count == layout.workspaceSections.count
        else { return true }
        return zip(previous.workspaceSections, layout.workspaceSections).contains { previous, next in
            previous.workspaceId != next.workspaceId || previous.name != next.name
                || previous.isActive != next.isActive || previous.labelFrame != next.labelFrame
                || previous.visibleFrame != next.visibleFrame
                || previous.ribbonFrame != next.ribbonFrame
                || previous.hiddenColumnsBefore != next.hiddenColumnsBefore
                || previous.hiddenColumnsAfter != next.hiddenColumnsAfter
                || previous.windows.count != next.windows.count
                || zip(previous.windows, next.windows)
                .contains { pair in
                    pair.0.handle != pair.1.handle || pair.0.overviewFrame != pair.1.overviewFrame || pair.0
                        .isDisplayed != pair.1.isDisplayed
                        || pair.0.matchesSearch != pair.1.matchesSearch
                }
        }
    }

    struct SearchFieldLayout: Equatable {
        let frame: CGRect
        let scale: CGFloat
        let contentsScale: CGFloat
        let isEmpty: Bool
        let status: String
    }

    func updateSearch(_ layout: OverviewLayout, state: OverviewRenderState) {
        let isEmpty = state.searchQuery.isEmpty
        let isCompact = layout.searchBarFrame.width < OverviewLayoutMetrics.searchBarMinimumWidth
        let status = isCompact
            ? (!isEmpty && layout.searchResultCount == 0 ? "No matches" : "")
            : layout.searchFeedback(query: state.searchQuery)
        let field = SearchFieldLayout(
            frame: layout.searchBarFrame, scale: OverviewLayoutCalculator.clampedScale(layout.scale),
            contentsScale: contentsScale, isEmpty: isEmpty, status: status
        )
        let text = isEmpty ? Self.searchPlaceholder : state.searchQuery
        if searchText.string as? String != text { searchText.string = text }
        guard field != searchFieldLayout else { return }
        let font = NSFont.systemFont(
            ofSize: min(
                OverviewLayoutMetrics.searchMaximumFontSize,
                max(OverviewLayoutMetrics.searchMinimumFontSize, OverviewLayoutMetrics.searchFontSize * field.scale)
            ),
            weight: isEmpty ? .regular : .medium
        )
        searchFieldLayout = field
        positionSearch(field, clear: layout.searchClearFrame, queryFont: font)
    }

    private func positionSearch(_ field: SearchFieldLayout, clear: CGRect, queryFont: NSFont) {
        search.frame = field.frame
        let isEmpty = field.isEmpty
        let status = field.status
        let scale = field.scale
        searchText.foregroundColor = isEmpty ? Colors.searchPlaceholder : Colors.textWhite
        let statusFont = NSFont.monospacedDigitSystemFont(ofSize: min(14, max(11, 12 * scale)), weight: .regular)
        let baselineY = search.bounds.midY - queryFont.capHeight / 2
        let queryX = min(18, search.bounds.midX)
        let clearFrame = clear.offsetBy(
            dx: -field.frame.minX,
            dy: -field.frame.minY
        )
        let statusRight = max(queryX, isEmpty ? search.bounds.maxX - 16 : clearFrame.minX - 4)
        let statusWidth = min(
            status.isEmpty ? 0 : ceil((status as NSString).size(withAttributes: [.font: statusFont]).width),
            max(0, statusRight - queryX - 40)
        )
        let statusX = statusRight - statusWidth
        let queryWidth = max(0, statusX - queryX - (statusWidth > 0 ? 12 : 0) - 4)
        let queryHeight = ceil(queryFont.ascender - queryFont.descender) + 1
        searchText.font = queryFont
        searchText.fontSize = queryFont.pointSize
        searchText.frame = CGRect(
            x: queryX, y: baselineY + queryFont.ascender - queryHeight, width: queryWidth, height: queryHeight
        )
        searchText.contentsScale = contentsScale
        let statusHeight = ceil(statusFont.ascender - statusFont.descender) + 1
        searchStatus.isHidden = statusWidth == 0
        searchStatus.string = status
        searchStatus.font = statusFont
        searchStatus.fontSize = statusFont.pointSize
        searchStatus.frame = CGRect(
            x: statusX, y: baselineY + statusFont.ascender - statusHeight, width: statusWidth, height: statusHeight
        )
        searchStatus.contentsScale = contentsScale
        searchClear.isHidden = isEmpty || clearFrame.width < 18
        searchClear.frame = CGRect(x: clearFrame.midX - 9, y: clearFrame.midY - 9, width: 18, height: 18)
        searchClear.contentsScale = contentsScale
    }

    func updateDropTarget(_ layout: OverviewLayout) {
        dropTarget.path = nil
        dropTarget.fillColor = Colors.dropTarget
        guard let target = layout.dragTarget else { return }
        let rect: CGRect
        switch target {
        case let .floatingPlacement(_, _, previewFrame):
            rect = previewFrame
            dropTarget.fillColor = nil
        case let .niriWindowInsert(_, handle, position):
            guard let window = layout.window(for: handle) else { return }
            let orientation = layout.workspaceSections.first { $0.workspaceId == window.workspaceId }?
                .orientation ?? .horizontal
            rect = orientation == .horizontal
                ? CGRect(
                    x: window.overviewFrame.minX,
                    y: position == .before ? window.overviewFrame.maxY - Metrics.dropLineHeight : window
                        .overviewFrame.minY,
                    width: window.overviewFrame.width,
                    height: Metrics.dropLineHeight
                )
                : CGRect(
                    x: position == .before ? window.overviewFrame.maxX - Metrics.dropLineHeight : window.overviewFrame
                        .minX,
                    y: window.overviewFrame.minY,
                    width: Metrics.dropLineHeight,
                    height: window.overviewFrame.height
                )
        case let .niriColumnInsert(workspaceId, insertIndex):
            guard let zone = layout.niriColumnDropZonesByWorkspace[workspaceId]?
                .first(where: { $0.insertIndex == insertIndex }) else { return }
            guard let section = layout.workspaceSections.first(where: { $0.workspaceId == workspaceId }) else { return }
            let axis = OverviewRibbonAxis(section.orientation)
            rect = axis.frame(
                start: (axis.minimum(zone.frame) + axis.maximum(zone.frame) - Metrics.dropLineWidth) / 2,
                span: Metrics.dropLineWidth,
                across: zone.frame
            ).intersection(section.ribbonFrame)
        case .newWorkspace:
            guard let target = layout.newWorkspaceTarget else { return }
            rect = target.frame
            dropTarget.fillColor = nil
        case let .workspaceMove(workspaceId):
            guard let section = layout.workspaceSections.first(where: { $0.workspaceId == workspaceId }) else { return }
            rect = section.sectionFrame
            dropTarget.fillColor = nil
        }
        dropTarget.path = CGPath(rect: rect, transform: nil)
    }

    func updateSelectionOutline(_ layout: OverviewLayout, state: OverviewRenderState) {
        selectionOutline.path = nil
        selectionOutline.strokeColor = state.palette.selectedBorder
        guard let selection = state.selection, selection.windowHandle == nil,
              let frame = selection.frame(in: layout) else { return }
        selectionOutline.path = CGPath(
            roundedRect: frame.insetBy(dx: -3, dy: -3),
            cornerWidth: 12,
            cornerHeight: 12,
            transform: nil
        )
    }
}

extension OverviewLayerRenderer {
    func addColumnChrome(
        _ section: OverviewWorkspaceSection,
        layout: OverviewLayout,
        to sectionLayer: CALayer
    ) {
        let clip = CALayer()
        clip.frame = section.ribbonFrame
        clip.masksToBounds = true
        sectionLayer.addSublayer(clip)
        var retained: [Int: CALayer] = [:]
        for column in layout.niriColumnsByWorkspace[section.workspaceId] ?? [] {
            let layer = columnLayers[section.workspaceId]?[column.columnIndex] ?? CALayer()
            layer.frame = column.frame.offsetBy(dx: -clip.frame.minX, dy: -clip.frame.minY)
            layer.backgroundColor = Colors.columnBackground
            layer.borderColor = Colors.columnBorder
            layer.borderWidth = 1
            layer.cornerRadius = Metrics.columnCornerRadius
            clip.addSublayer(layer)
            retained[column.columnIndex] = layer
            updateColumnDividers(layer, column: column, section: section, layout: layout)
        }
        columnLayers[section.workspaceId] = retained
    }

    private func updateColumnDividers(
        _ layer: CALayer,
        column: OverviewNiriColumn,
        section: OverviewWorkspaceSection,
        layout: OverviewLayout
    ) {
        let horizontal = section.orientation == .horizontal
        let frames = column.windowHandles.compactMap { layout.window(for: $0) }
            .filter(\.isDisplayed).map(\.overviewFrame)
            .sorted { horizontal ? $0.maxY > $1.maxY : $0.maxX > $1.maxX }
        let previous = layer.sublayers ?? []
        var dividers: [CALayer] = []
        for (index, pair) in zip(frames, frames.dropFirst()).enumerated() {
            let (first, second) = pair
            let divider = index < previous.count ? previous[index] : CALayer()
            divider.backgroundColor = Colors.columnDivider
            divider.frame = horizontal
                ? CGRect(
                    x: 8,
                    y: (first.minY + second.maxY - Metrics.dividerHeight) / 2 - column.frame.minY,
                    width: max(0, column.frame.width - 16),
                    height: Metrics.dividerHeight
                )
                : CGRect(
                    x: (first.minX + second.maxX - Metrics.dividerHeight) / 2 - column.frame.minX,
                    y: 8,
                    width: Metrics.dividerHeight,
                    height: max(0, column.frame.height - 16)
                )
            dividers.append(divider)
        }
        layer.sublayers = dividers
    }
}

extension OverviewLayerRenderer {
    var ribbonMotionLayers: [CALayer] {
        ribbonLayers.values.flatMap { [$0.wallpaper, $0.shade] }
    }

    var columnMotionLayers: [CALayer] {
        columnLayers.values.flatMap { $0.values.flatMap { [$0] + ($0.sublayers ?? []) } }
    }

    var tabMotionLayers: [CALayer] {
        var layers: [CALayer] = []
        for control in tabControlLayers.values {
            layers.append(control)
            if let children = control.sublayers { layers.append(contentsOf: children) }
            if let mask = control.mask { layers.append(mask) }
        }
        return layers
    }

    var isReflowing: Bool {
        reflowTransition != nil && (
            content.animation(forKey: "overview.position") != nil
                || windowLayers.values.contains(where: \.isAnimating)
                || tabControlLayers.values.contains(where: {
                    $0.animation(forKey: "overview.position") != nil || $0.animation(forKey: "overview.bounds") != nil
                })
                || ribbonLayers.values.contains(where: {
                    $0.wallpaper.animation(forKey: "overview.position") != nil
                        || $0.wallpaper.animation(forKey: "overview.bounds") != nil
                })
        )
    }

    func cancelReflow() {
        guard reflowTransition != nil else { return }
        reflowTransition = nil
        reflowArrivals.removeAll(keepingCapacity: true)
        OverviewLayerMotion.remove(from: content)
        for layers in windowLayers.values { layers.cancelAnimation() }
        for mask in ribbonMasks.values { OverviewLayerMotion.remove(from: mask) }
        for control in tabMotionLayers { OverviewLayerMotion.remove(from: control) }
        for layer in columnMotionLayers + ribbonMotionLayers { OverviewLayerMotion.remove(from: layer) }
    }

    func freezingReflow(in layout: OverviewLayout) -> OverviewLayout {
        guard isReflowing else { return layout }
        var frozen = layout
        frozen.scrollOffset = -OverviewLayerMotion.displayedFrame(of: content).minY
        OverviewRenderer.withoutAnimation {
            for control in tabMotionLayers + columnMotionLayers + ribbonMotionLayers {
                control.frame = OverviewLayerMotion.displayedFrame(of: control)
                OverviewLayerMotion.remove(from: control)
            }
        }
        chromeLayout = nil
        frozen.replaceWorkspaceSections(layout.workspaceSections.map { section in
            var section = section
            for index in section.windows.indices {
                if let layers = windowLayers[section.windows[index].handle] {
                    section.windows[index].overviewFrame = layers.displayedFrame
                }
            }
            return section
        })
        for section in frozen.workspaceSections {
            frozen.niriColumnsByWorkspace[section.workspaceId] = frozen.niriColumnsByWorkspace[section.workspaceId]?
                .map {
                    var column = $0
                    if let layer = columnLayers[section.workspaceId]?[column.columnIndex] {
                        column.frame = layer.frame.offsetBy(dx: section.ribbonFrame.minX, dy: section.ribbonFrame.minY)
                    }
                    return column
                }
        }
        return frozen
    }

    func tabControl(at point: CGPoint, layout: OverviewLayout) -> OverviewTabControl? {
        let displayedContent = OverviewLayerMotion.displayedFrame(of: content)
        let local = CGPoint(x: point.x - displayedContent.minX, y: point.y - displayedContent.minY)
        for section in layout.workspaceSections.reversed() {
            guard section.ribbonFrame.contains(local) else { continue }
            for control in layout.tabControls(for: section) {
                guard let layers = windowLayers[control.handle], !layers.root.isHidden,
                      let controlLayer = tabControlLayers[control.handle] else { continue }
                let frame = OverviewLayerMotion.displayedFrame(of: controlLayer).offsetBy(
                    dx: layers.displayedFrame.minX,
                    dy: layers.displayedFrame.minY
                )
                guard frame.contains(local) else { continue }
                if let mask = controlLayer.mask,
                   !OverviewLayerMotion.displayedFrame(of: mask)
                       .offsetBy(dx: frame.minX, dy: frame.minY).contains(local)
                {
                    continue
                }
                return OverviewTabControl(
                    handle: control.handle,
                    previousHandle: control.previousHandle,
                    nextHandle: control.nextHandle,
                    frame: frame.offsetBy(dx: displayedContent.minX, dy: displayedContent.minY),
                    positionLabel: control.positionLabel,
                    style: control.style
                )
            }
        }
        return nil
    }

    func layoutPoint(at point: CGPoint, layout: OverviewLayout) -> CGPoint {
        let displayed = OverviewLayerMotion.displayedFrame(of: content)
        return CGPoint(x: point.x - displayed.minX, y: point.y - displayed.minY - layout.scrollOffset)
    }

    func visibleContentRect(for layout: OverviewLayout, state: OverviewRenderState) -> CGRect {
        let visible = OverviewRenderGeometry.visibleContentRect(
            bounds: state.bounds,
            scrollOffset: layout.scrollOffset,
            progress: state.progress,
            transitioning: activeTransition != nil
        )
        guard reflowTransition != nil else { return visible }
        let displayed = OverviewLayerMotion.displayedFrame(of: content)
        return visible.union(state.bounds.offsetBy(dx: -displayed.minX, dy: -displayed.minY))
    }

    func updateWindowPresentation(
        _ section: OverviewWorkspaceSection,
        anchored: Bool,
        state: OverviewRenderState,
        visible: CGRect,
        pass: (replacing: Bool, time: CFTimeInterval)
    ) {
        for window in section.windows {
            let frame = window.interpolatedFrame(progress: state.progress)
            guard let layers = windowLayers[window.handle] else { continue }
            let transition = activeTransition ?? reflowTransition
            if reflowArrivals.contains(window.handle) {
                layers.updateGeometry(window, frame: frame, state: state, anchored: anchored)
                layers.root.opacity = 0
            }
            layers.root.isHidden = !window.isDisplayed || !OverviewRenderGeometry.shouldRender(
                frame: activeTransition != nil
                    ? (window.restFrame ?? window.originalFrame).union(window.overviewFrame)
                    : (reflowTransition == nil ? frame : layers.displayedFrame.union(frame)),
                visibleContentRect: visible
            ) || (transition == nil && !section.containsInRibbon(window.overviewFrame))
            let maskMotion = updateRibbonMask(
                for: window,
                layers: layers,
                clip: section.clipFrame(for: window),
                frame: frame,
                pass: (pass.replacing, state.progress)
            )
            layers.updateGeometry(
                window,
                frame: frame,
                state: state,
                transition: transition,
                replacing: pass.replacing,
                time: pass.time,
                anchored: anchored
            )
            if let reflowTransition {
                maskMotion?.apply(reflowTransition, at: pass.time, replacing: pass.replacing)
            }
        }
    }

    private func updateRibbonMask(
        for window: OverviewWindowItem,
        layers: OverviewWindowLayer,
        clip: CGRect,
        frame: CGRect,
        pass: (replacing: Bool, progress: Double)
    ) -> OverviewLayerMotion? {
        guard activeTransition == nil, pass.progress == 1,
              let mask = ribbonMasks[window.handle], !clip.isEmpty
        else {
            layers.root.mask = nil
            return nil
        }
        if pass.replacing, reflowTransition != nil {
            OverviewLayerMotion.remove(from: mask)
            mask.frame = clip.offsetBy(dx: -layers.displayedFrame.minX, dy: -layers.displayedFrame.minY)
        }
        let motion = reflowTransition.map { _ in OverviewLayerMotion(mask) }
        mask.frame = clip.offsetBy(dx: -frame.minX, dy: -frame.minY)
        layers.root.mask = mask
        return motion
    }
}

enum OverviewLayoutUpdate {
    case preserve
    case immediate
    case structural
    case viewport
}

@MainActor
struct OverviewLayerMotion {
    private let layer: CALayer
    private let position: CGPoint
    private let bounds: CGRect
    private let opacity: Float
    private let modelPosition: CGPoint
    private let modelBounds: CGRect
    private let modelOpacity: Float
    private let response: Double?

    init(_ layer: CALayer, response: Double? = nil) {
        self.layer = layer
        self.response = response
        position = Self.displayedPosition(of: layer)
        bounds = Self.displayedBounds(of: layer)
        opacity = Self.displayedOpacity(of: layer)
        modelPosition = layer.position
        modelBounds = layer.bounds
        modelOpacity = layer.opacity
    }

    func apply(_ transition: OverviewNativeTransition, at time: CFTimeInterval, replacing: Bool) {
        guard time < transition.startTime + transition.duration else {
            Self.remove(from: layer)
            return
        }
        guard replacing || modelPosition != layer.position || modelBounds != layer.bounds || modelOpacity != layer
            .opacity else { return }
        let animation = transition.makeAnimation(keyPath: "", response: response)
        if replacing {
            animation.beginTime = layer.convertTime(transition.startTime, from: nil)
        } else {
            let remaining = transition.startTime + transition.duration - time
            let rate = transition.duration / remaining
            animation.stiffness *= rate * rate
            animation.damping *= rate
            animation.initialVelocity = 0
            animation.duration = remaining
            animation.beginTime = layer.convertTime(time, from: nil)
        }
        if replacing || modelPosition != layer.position {
            add(
                animation,
                keyPath: "position",
                from: NSValue(point: position),
                to: NSValue(point: layer.position),
                changed: position != layer.position
            )
        }
        if replacing || modelBounds != layer.bounds {
            add(
                animation,
                keyPath: "bounds",
                from: NSValue(rect: bounds),
                to: NSValue(rect: layer.bounds),
                changed: bounds != layer.bounds
            )
        }
        if replacing || modelOpacity != layer.opacity {
            add(
                animation,
                keyPath: "opacity",
                from: opacity,
                to: layer.opacity,
                changed: opacity != layer.opacity
            )
        }
    }

    static func remove(from layer: CALayer) {
        for key in ["position", "bounds", "opacity"] { layer.removeAnimation(forKey: "overview.\(key)") }
    }

    static func displayedFrame(of layer: CALayer) -> CGRect {
        let position = displayedPosition(of: layer)
        let bounds = displayedBounds(of: layer)
        return CGRect(
            x: position.x - bounds.width * layer.anchorPoint.x,
            y: position.y - bounds.height * layer.anchorPoint.y,
            width: bounds.width,
            height: bounds.height
        )
    }

    static func displayedBounds(of layer: CALayer) -> CGRect {
        guard let animation = layer.animation(forKey: "overview.bounds") as? CABasicAnimation else {
            return layer.bounds
        }
        return layer.presentation()?.bounds ?? (animation.fromValue as? NSValue)?.rectValue ?? layer.bounds
    }

    static func displayedOpacity(of layer: CALayer, animationKey: String = "overview.opacity") -> Float {
        guard let animation = layer.animation(forKey: animationKey) else {
            return layer.opacity
        }
        return layer.presentation()?.opacity
            ?? ((animation as? CABasicAnimation)?.fromValue as? NSNumber)?.floatValue
            ?? layer.opacity
    }

    private static func displayedPosition(of layer: CALayer) -> CGPoint {
        guard let animation = layer.animation(forKey: "overview.position") as? CABasicAnimation else {
            return layer.position
        }
        return layer.presentation()?.position ?? (animation.fromValue as? NSValue)?.pointValue ?? layer.position
    }

    private func add(
        _ animation: CASpringAnimation,
        keyPath: String,
        from: Any,
        to: Any,
        changed: Bool
    ) {
        let key = "overview.\(keyPath)"
        guard changed else {
            layer.removeAnimation(forKey: key)
            return
        }
        animation.keyPath = keyPath
        animation.fromValue = from
        animation.toValue = to
        layer.add(animation, forKey: key)
    }
}

struct OverviewRenderState {
    let searchQuery: String
    let selection: OverviewSelection?
    var selectedWindowHandle: WindowHandle? {
        selection?.windowHandle
    }

    let hoveredWindowHandle: WindowHandle?
    let closeButtonHovered: Bool
    let progress: Double
    let bounds: CGRect
    let palette: OverviewRenderPalette

    init(
        searchQuery: String,
        selectedWindowHandle: WindowHandle?,
        hoveredWindowHandle: WindowHandle?,
        closeButtonHovered: Bool,
        progress: Double,
        bounds: CGRect,
        palette: OverviewRenderPalette,
        selection: OverviewSelection? = nil
    ) {
        self.searchQuery = searchQuery
        self.selection = selection ?? selectedWindowHandle.map(OverviewSelection.window)
        self.hoveredWindowHandle = hoveredWindowHandle
        self.closeButtonHovered = closeButtonHovered
        self.progress = progress
        self.bounds = bounds
        self.palette = palette
    }
}

enum OverviewRenderer {
    static func borderColor(
        isSelected: Bool,
        isHovered: Bool,
        palette: OverviewRenderPalette
    ) -> CGColor {
        if isSelected { return palette.selectedBorder }
        if isHovered { return palette.hoveredBorder }
        return palette.normalBorder
    }

    @MainActor
    static func textLayer(size: CGFloat, color: CGColor, alignment: CATextLayerAlignmentMode = .left) -> CATextLayer {
        let layer = CATextLayer()
        layer.font = NSFont.systemFont(ofSize: size)
        layer.fontSize = size
        layer.foregroundColor = color
        layer.alignmentMode = alignment
        layer.truncationMode = .end
        return layer
    }

    @MainActor
    static func withoutAnimation(_ update: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        update()
        CATransaction.commit()
    }
}

enum OverviewRenderGeometry {
    struct RestAnchor: Equatable {
        let overviewBounds: CGRect
        let restBounds: CGRect
    }

    static func restAnchor(for section: OverviewWorkspaceSection) -> RestAnchor? {
        if section.visibleFrame.width > 0, section.visibleFrame.height > 0,
           section.viewportFrame.width > 0, section.viewportFrame.height > 0
        {
            return RestAnchor(overviewBounds: section.visibleFrame, restBounds: section.viewportFrame)
        }
        let overviewBounds = section.windows.reduce(CGRect.null) { $0.union($1.overviewFrame) }
        let restBounds = section.windows.reduce(CGRect.null) { $0.union($1.originalFrame) }
        guard overviewBounds.width > 0, overviewBounds.height > 0,
              restBounds.width > 0, restBounds.height > 0,
              overviewBounds.width.isFinite, overviewBounds.height.isFinite,
              restBounds.width.isFinite, restBounds.height.isFinite
        else {
            return nil
        }
        return RestAnchor(overviewBounds: overviewBounds, restBounds: restBounds)
    }

    static func restFrame(for overviewFrame: CGRect, anchor: RestAnchor) -> CGRect {
        let scaleX = anchor.restBounds.width / anchor.overviewBounds.width
        let scaleY = anchor.restBounds.height / anchor.overviewBounds.height
        return CGRect(
            x: anchor.restBounds.minX + (overviewFrame.minX - anchor.overviewBounds.minX) * scaleX,
            y: anchor.restBounds.minY + (overviewFrame.minY - anchor.overviewBounds.minY) * scaleY,
            width: overviewFrame.width * scaleX,
            height: overviewFrame.height * scaleY
        )
    }

    static func visibleContentRect(
        bounds: CGRect,
        scrollOffset: CGFloat,
        progress: Double = 1,
        transitioning: Bool = false
    ) -> CGRect {
        let visible = bounds.offsetBy(dx: 0, dy: scrollOffset * (transitioning ? 1 : CGFloat(progress)))
        return transitioning ? bounds.union(visible) : visible
    }

    static func shouldRender(frame: CGRect, visibleContentRect: CGRect) -> Bool {
        frame.intersects(visibleContentRect.insetBy(dx: -8, dy: -8))
    }

    static func sectionCullingFrame(
        _ section: OverviewWorkspaceSection,
        progress: Double
    ) -> CGRect {
        section.windows.reduce(section.sectionFrame.union(section.labelFrame)) { frame, window in
            frame.union(window.interpolatedFrame(progress: progress))
        }
    }

    static func aspectFitRect(contentSize: CGSize, in bounds: CGRect) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }

        let scale = min(bounds.width / contentSize.width, bounds.height / contentSize.height)
        let fittedSize = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        return CGRect(
            x: bounds.minX + (bounds.width - fittedSize.width) / 2,
            y: bounds.minY + (bounds.height - fittedSize.height) / 2,
            width: fittedSize.width,
            height: fittedSize.height
        )
    }
}

struct OverviewRenderPalette {
    private struct Components: Sendable {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double
    }

    private static let backdropDefault = Components(red: 0.05, green: 0.05, blue: 0.08, alpha: 0)
    private static let normalBorderDefault = Components(red: 0.3, green: 0.3, blue: 0.35, alpha: 0.5)
    private static let hoveredBorderDefault = Components(red: 0.4, green: 0.6, blue: 1.0, alpha: 1.0)
    private static let selectedBorderDefault = Components(red: 0.3, green: 0.8, blue: 0.4, alpha: 1.0)

    static let `default` = OverviewRenderPalette(
        backdrop: cgColor(backdropDefault),
        normalBorder: cgColor(normalBorderDefault),
        hoveredBorder: cgColor(hoveredBorderDefault),
        selectedBorder: cgColor(selectedBorderDefault)
    )

    let backdrop: CGColor
    let normalBorder: CGColor
    let hoveredBorder: CGColor
    let selectedBorder: CGColor

    init(
        backdropColor: SettingsColor,
        normalBorderColor: SettingsColor,
        hoveredBorderColor: SettingsColor,
        selectedBorderColor: SettingsColor
    ) {
        backdrop = Self.cgColor(backdropColor, fallback: Self.backdropDefault)
        normalBorder = Self.cgColor(normalBorderColor, fallback: Self.normalBorderDefault)
        hoveredBorder = Self.cgColor(hoveredBorderColor, fallback: Self.hoveredBorderDefault)
        selectedBorder = Self.cgColor(selectedBorderColor, fallback: Self.selectedBorderDefault)
    }

    private init(
        backdrop: CGColor,
        normalBorder: CGColor,
        hoveredBorder: CGColor,
        selectedBorder: CGColor
    ) {
        self.backdrop = backdrop
        self.normalBorder = normalBorder
        self.hoveredBorder = hoveredBorder
        self.selectedBorder = selectedBorder
    }

    private static func cgColor(_ color: SettingsColor, fallback: Components) -> CGColor {
        CGColor(
            red: component(color.red, fallback: fallback.red),
            green: component(color.green, fallback: fallback.green),
            blue: component(color.blue, fallback: fallback.blue),
            alpha: component(color.alpha, fallback: fallback.alpha)
        )
    }

    private static func cgColor(_ components: Components) -> CGColor {
        CGColor(
            red: CGFloat(components.red),
            green: CGFloat(components.green),
            blue: CGFloat(components.blue),
            alpha: CGFloat(components.alpha)
        )
    }

    private static func component(_ value: Double, fallback: Double) -> CGFloat {
        guard value.isFinite else { return CGFloat(fallback) }
        return CGFloat(min(max(value, 0), 1))
    }
}

enum OverviewRenderStyle {
    enum Colors {
        static let windowBackground = CGColor(red: 0.15, green: 0.15, blue: 0.18, alpha: 1.0)
        static let windowDimmed = CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 0.7)
        static let closeButtonBackground = CGColor(red: 0.9, green: 0.3, blue: 0.3, alpha: 0.9)
        static let closeButtonHover = CGColor(red: 1.0, green: 0.4, blue: 0.4, alpha: 1.0)
        static let closeButtonX = CGColor(gray: 1.0, alpha: 1.0)
        static let searchBarBackground = CGColor(red: 0.11, green: 0.11, blue: 0.14, alpha: 0.96)
        static let searchBarBorder = CGColor(gray: 1, alpha: 0.14)
        static let searchPlaceholder = CGColor(gray: 0.60, alpha: 1)
        static let searchCount = CGColor(gray: 0.68, alpha: 1)
        static let searchClearBackground = CGColor(gray: 1, alpha: 0.10)
        static let searchClearMark = CGColor(gray: 0.85, alpha: 1)
        static let textWhite = CGColor(gray: 1.0, alpha: 1.0)
        static let textGray = CGColor(gray: 0.7, alpha: 1.0)
        static let workspaceLabelActive = CGColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 1.0)
        static let workspaceLabelInactive = CGColor(gray: 0.6, alpha: 1.0)
        static let dropTarget = CGColor(red: 0.2, green: 0.8, blue: 1.0, alpha: 1.0)
        static let columnBackground = CGColor(red: 0.12, green: 0.12, blue: 0.16, alpha: 0.6)
        static let columnBorder = CGColor(red: 0.25, green: 0.25, blue: 0.3, alpha: 1.0)
        static let columnDivider = CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 0.8)
        static let ribbonFallback = CGColor(red: 0.12, green: 0.12, blue: 0.16, alpha: 1.0)
        static let ribbonShadeActive = CGColor(gray: 0, alpha: 0.12)
        static let ribbonShadeInactive = CGColor(gray: 0, alpha: 0.24)
        static let ribbonBorderActive = CGColor(red: 0.3, green: 0.7, blue: 1.0, alpha: 0.85)
        static let overflowPillBackground = CGColor(gray: 0.05, alpha: 0.82)
    }

    enum Metrics {
        static let windowCornerRadius: CGFloat = 8
        static let windowBorderWidth: CGFloat = 2
        static let selectedBorderWidth: CGFloat = 3
        static let closeButtonSize: CGFloat = 20
        static let closeButtonPadding: CGFloat = 6
        static let thumbnailInset: CGFloat = 1
        static let searchBarCornerRadius: CGFloat = 10
        static let searchBarBorderWidth: CGFloat = 1
        static let dropLineHeight: CGFloat = 4
        static let dropOutlineWidth: CGFloat = 3
        static let dropLineWidth: CGFloat = 4
        static let columnCornerRadius: CGFloat = 10
        static let dividerHeight: CGFloat = 2
        static let ribbonCornerRadius: CGFloat = 12
        static let activeRibbonBorderWidth: CGFloat = 2
        static let activeRibbonPillWidth: CGFloat = 4
        static let activeRibbonPillInset: CGFloat = 6
    }
}

struct OverviewAppearance: Equatable {
    let backdrop: SettingsColor
    let normalBorder: SettingsColor
    let hoveredBorder: SettingsColor
    let selectedBorder: SettingsColor

    @MainActor
    init(settings: SettingsStore) {
        backdrop = settings.overview.backdropColor
        normalBorder = settings.overview.normalBorderColor
        hoveredBorder = settings.overview.hoveredBorderColor
        selectedBorder = settings.overview.selectedBorderColor
    }

    var renderPalette: OverviewRenderPalette {
        OverviewRenderPalette(
            backdropColor: backdrop,
            normalBorderColor: normalBorder,
            hoveredBorderColor: hoveredBorder,
            selectedBorderColor: selectedBorder
        )
    }
}

@MainActor
struct OverviewPresentation {
    private(set) var configuredScale: CGFloat
    private var appearance: OverviewAppearance
    private(set) var renderPalette: OverviewRenderPalette

    init(settings: SettingsStore) {
        appearance = OverviewAppearance(settings: settings)
        configuredScale = OverviewLayoutCalculator.clampedScale(CGFloat(settings.overview.zoom))
        renderPalette = appearance.renderPalette
    }

    mutating func update(settings: SettingsStore) -> (scaleChanged: Bool, appearanceChanged: Bool) {
        let nextConfiguredScale = OverviewLayoutCalculator.clampedScale(CGFloat(settings.overview.zoom))
        let nextAppearance = OverviewAppearance(settings: settings)
        let scaleChanged = abs(nextConfiguredScale - configuredScale) > OverviewViewportProjection.zoomEpsilon
        let appearanceChanged = nextAppearance != appearance
        configuredScale = nextConfiguredScale
        if appearanceChanged {
            appearance = nextAppearance
            renderPalette = nextAppearance.renderPalette
        }
        return (scaleChanged, appearanceChanged)
    }
}
