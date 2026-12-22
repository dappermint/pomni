// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation
import IOSurface
import QuartzCore

@MainActor
final class OverviewWindow: NSPanel {
    let overlayView: OverviewView
    private let monitor: Monitor

    var monitorId: Monitor.ID {
        monitor.id
    }

    var displayId: CGDirectDisplayID {
        monitor.displayId
    }

    var onWindowSelected: ((Monitor.ID, WindowHandle) -> Void)?
    var onWindowClosed: ((Monitor.ID, WindowHandle) -> Void)?
    var onNewWorkspace: ((Monitor.ID) -> Void)?
    var onTabSelected: ((Monitor.ID, WindowHandle) -> Void)?
    var onSearchChanged: ((Monitor.ID, String) -> Void)?
    var isTabPickerOpen: Bool {
        overlayView.isTabPickerOpen
    }

    var onStripPan: ((Monitor.ID, CGPoint, CGFloat) -> Void)?
    var onWorkspaceSelected: ((Monitor.ID, WorkspaceDescriptor.ID) -> Void)?
    var onOverflowPillPressed: ((Monitor.ID, OverviewOverflowPill) -> Void)?
    var onDismiss: ((Monitor.ID) -> Void)?
    var onScroll: ((Monitor.ID, CGFloat) -> Void)?
    var onScrollEvent: ((Monitor.ID, OverviewScrollInput.Event) -> Void)?
    var onDragBegin: ((Monitor.ID, WindowHandle, CGPoint) -> Void)?
    var onDragUpdate: ((Monitor.ID, CGPoint) -> Void)?
    var onDragEnd: ((Monitor.ID, CGPoint) -> Void)?
    var previewForHandle: ((WindowHandle) -> OverviewPreviewFrame?)? {
        get { overlayView.layerRenderer.previewForHandle }
        set { overlayView.layerRenderer.previewForHandle = newValue }
    }

    var wallpaperForDisplay: ((CGDirectDisplayID, Int) -> CGImage?)? {
        get { overlayView.layerRenderer.wallpaperForDisplay }
        set { overlayView.layerRenderer.wallpaperForDisplay = newValue }
    }

    init(monitor: Monitor, palette: OverviewRenderPalette = .default) {
        self.monitor = monitor
        overlayView = OverviewView(frame: .zero, displayId: monitor.displayId, palette: palette)

        super.init(
            contentRect: monitor.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        configurePanel()
        bindOverlayEvents()
    }

    private func configurePanel() {
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true

        let bounds = CGRect(origin: .zero, size: monitor.frame.size)
        let container = NSView(frame: bounds)
        let glass = NSGlassEffectView(frame: bounds)
        glass.style = .regular
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.wantsLayer = true
        glass.layer?.opacity = 0
        glass.autoresizingMask = [.width, .height]
        overlayView.frame = bounds
        overlayView.autoresizingMask = [.width, .height]
        container.addSubview(glass)
        container.addSubview(overlayView)
        overlayView.layerRenderer.glassLayer = glass.layer
        contentView = container
    }

    private func bindOverlayEvents() {
        bindRibbonEvents()
        overlayView.onWindowSelected = { [weak self] handle in
            guard let self else { return }
            self.onWindowSelected?(self.monitor.id, handle)
        }
        overlayView.onWindowClosed = { [weak self] handle in
            guard let self else { return }
            self.onWindowClosed?(self.monitor.id, handle)
        }
        overlayView.onWorkspaceSelected = { [weak self] workspaceId in
            guard let self else { return }
            self.onWorkspaceSelected?(self.monitor.id, workspaceId)
        }
        overlayView.onOverflowPillPressed = { [weak self] pill in
            guard let self else { return }
            self.onOverflowPillPressed?(self.monitor.id, pill)
        }
        overlayView.onDismiss = { [weak self] in
            guard let self else { return }
            self.onDismiss?(self.monitor.id)
        }
        overlayView.onScroll = { [weak self] delta in
            guard let self else { return }
            self.onScroll?(self.monitor.id, delta)
        }
        overlayView.onScrollEvent = { [weak self] event in
            guard let self else { return }
            self.onScrollEvent?(self.monitor.id, event)
        }
        overlayView.onDragBegin = { [weak self] handle, start in
            guard let self else { return }
            self.onDragBegin?(self.monitor.id, handle, start)
        }
        overlayView.onDragUpdate = { [weak self] point in
            guard let self else { return }
            self.onDragUpdate?(self.monitor.id, point)
        }
        overlayView.onDragEnd = { [weak self] point in
            guard let self else { return }
            self.onDragEnd?(self.monitor.id, point)
        }
    }

    private func bindRibbonEvents() {
        overlayView.onSearchChanged = { [weak self] query in
            guard let self else { return }
            self.onSearchChanged?(self.monitor.id, query)
        }
        overlayView.onNewWorkspace = { [weak self] in
            guard let self else { return }
            self.onNewWorkspace?(self.monitor.id)
        }
        overlayView.onTabSelected = { [weak self] handle in
            guard let self else { return }
            self.onTabSelected?(self.monitor.id, handle)
        }
        overlayView.onStripPan = { [weak self] point, delta in
            guard let self else { return }
            self.onStripPan?(self.monitor.id, point, delta)
        }
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    func show(asKeyWindow: Bool) {
        setFrame(monitor.frame, display: false)
        overlayView.frame = CGRect(origin: .zero, size: monitor.frame.size)
        if asKeyWindow {
            makeKeyAndOrderFront(nil)
            makeFirstResponder(overlayView)
        } else {
            orderFrontRegardless()
        }
    }

    func hide() {
        overlayView.closeTabPicker()
        orderOut(nil)
        overlayView.cancelAnimation()
        overlayView.clearPreviews()
    }

    func magnify(_ pinch: OverviewPinch) {
        overlayView.magnify(pinch.mapPoint { overlayView.convert(convertPoint(fromScreen: $0), from: nil) })
    }

    func updateLayout(
        _ layout: OverviewLayout,
        state: OverviewState,
        searchQuery: String,
        selectedWindowHandle: WindowHandle?,
        palette: OverviewRenderPalette? = nil,
        animationsEnabled: Bool = true,
        selection: OverviewSelection? = nil,
        update: OverviewLayoutUpdate = .preserve
    ) {
        overlayView.updateLayout(
            layout,
            state: state,
            searchQuery: searchQuery,
            selectedWindowHandle: selectedWindowHandle,
            palette: palette,
            animationsEnabled: animationsEnabled,
            selection: selection,
            update: update
        )
    }

    func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle, animated: Bool = true) {
        overlayView.updatePreview(frame, for: handle, animated: animated)
    }

    func installAnimation(_ transition: OverviewNativeTransition, completion: OverviewAnimationCompletion) -> Bool {
        overlayView.installAnimation(transition, completion: completion)
    }

    func cancelAnimation() {
        overlayView.cancelAnimation()
    }

    func presentProgress(_ progress: Double) {
        overlayView.presentProgress(progress)
    }

    func updatePalette(_ palette: OverviewRenderPalette) {
        overlayView.updatePalette(palette)
    }
}

@MainActor
final class OverviewWindowFacts {
    private weak var wmController: WMController?
    private let environment: OverviewEnvironment

    init(wmController: WMController, environment: OverviewEnvironment) {
        self.wmController = wmController
        self.environment = environment
    }

    func windowFrame(_ entry: WindowState) -> CGRect? {
        guard entry.axRef != nil else { return wmController?.hostedWindowManager.frame(for: entry.token) }
        return environment.windowFrame(entry)
    }

    func makeOverviewWindowData(
        for entry: WindowState,
        preferredFrame: CGRect?,
        appInfoCache: AppInfoCache
    ) -> OverviewWindowLayoutData {
        let presentation = appInfoCache.presentation(for: entry, title: environment.windowTitle(entry))
        let title = presentationTitle(for: entry, fallback: presentation.title ?? "")
        return OverviewWindowLayoutData(
            token: entry.token,
            workspaceId: entry.workspaceId,
            title: title.isEmpty ? (presentation.name ?? "Window") : title,
            appName: presentation.name ?? "Unknown",
            appIcon: presentation.icon,
            frame: preferredFrame ?? windowFrame(entry) ?? .zero,
            isNativeFullscreen: entry.layoutReason == .nativeFullscreen,
            floatingPreviewFrame: floatingPreviewFrame(for: entry)
        )
    }

    func presentationTitle(for entry: WindowState, fallback: String) -> String {
        guard let metadata = entry.target.hostedMetadata else { return fallback }
        guard metadata.role == .main,
              wmController?.hostedWindowManager.activeSheet(for: entry.token) != nil else { return metadata.title }
        return metadata.title + " — " + "Dialog open"
    }

    func floatingPreviewFrame(for entry: WindowState) -> CGRect? {
        guard entry.mode == .floating else { return nil }
        return entry.desiredState.floatingFrame ?? entry.floatingState?.lastFrame
    }

    func visibleManagedEntry(for handle: WindowHandle) -> WindowState? {
        guard let workspaceManager = wmController?.workspaceManager,
              workspaceManager.handle(for: handle.id) === handle,
              let entry = workspaceManager.entry(for: handle),
              isOverviewEligible(entry, workspaceManager: workspaceManager)
        else {
            return nil
        }
        return entry
    }

    func isOverviewEligible(
        _ entry: WindowState,
        workspaceManager: WorkspaceManager
    ) -> Bool {
        entry.target.hostedMetadata?.role.isSheet != true
            && !workspaceManager.isWindowSuppressedByMacOS(entry.token)
    }

    func isStructurallyMutable(_ entry: WindowState) -> Bool {
        entry.layoutReason == .standard && entry.target.hostedMetadata?.role.parent == nil
    }

    func cachedNiriSnapshot(
        _ snapshot: NiriOverviewWorkspaceSnapshot
    ) -> NiriOverviewWorkspaceSnapshot? {
        let columns = snapshot.columns.compactMap { column -> NiriOverviewColumnSnapshot? in
            let tiles = column.tiles.filter { tile in
                guard let workspaceManager = wmController?.workspaceManager,
                      let entry = workspaceManager.entry(for: tile.token)
                else {
                    return false
                }
                return entry.workspaceId == snapshot.workspaceId
                    && isOverviewEligible(entry, workspaceManager: workspaceManager)
            }
            guard !tiles.isEmpty else { return nil }
            return NiriOverviewColumnSnapshot(
                index: column.index, widthWeight: column.widthWeight, preferredWidth: column.preferredWidth,
                tiles: tiles, stripFrame: column.stripFrame, isTabbed: column.isTabbed, activeToken: column.activeToken
            )
        }
        guard !columns.isEmpty else { return nil }
        return NiriOverviewWorkspaceSnapshot(workspaceId: snapshot.workspaceId, columns: columns, strip: snapshot.strip)
    }

    func isNiriLayout(workspaceId _: WorkspaceDescriptor.ID) -> Bool {
        true
    }
}

@MainActor
final class OverviewWindowLayer {
    private typealias Colors = OverviewRenderStyle.Colors
    private typealias Metrics = OverviewRenderStyle.Metrics

    let root = CALayer()
    let thumbnail = CALayer()
    private let thumbnailClip = CALayer()
    private let dimming = CALayer()
    let border = CALayer()
    private var contentsScale: CGFloat = 1
    private let info = CAGradientLayer()
    private let icon = CALayer()
    private let title = OverviewRenderer.textLayer(size: 12, color: Colors.textWhite)
    private let appName = OverviewRenderer.textLayer(size: 10, color: Colors.textGray)
    private let closeButton = CALayer()
    private let closeMark = CAShapeLayer()
    private(set) var preview: OverviewPreviewFrame?
    private var previewContentSize = CGSize.zero
    private var activeTransition: OverviewNativeTransition?
    private var emphasizedFullscreenCaption = ""
    private static let fullScreenCaption = "Full Screen"

    init() {
        root.backgroundColor = Colors.windowBackground
        root.cornerRadius = Metrics.windowCornerRadius
        root.addSublayer(thumbnailClip)
        thumbnailClip.cornerRadius = Metrics.windowCornerRadius - 1
        thumbnailClip.masksToBounds = true
        thumbnailClip.addSublayer(thumbnail)
        thumbnail.contentsGravity = .resize
        root.addSublayer(dimming)
        dimming.backgroundColor = Colors.windowDimmed
        dimming.cornerRadius = Metrics.windowCornerRadius
        root.addSublayer(info)
        info.colors = [CGColor(gray: 0, alpha: 0.64), CGColor(gray: 0, alpha: 0.32), CGColor(gray: 0, alpha: 0)]
        info.locations = [0, 0.5, 1]
        info.startPoint = CGPoint(x: 0.5, y: 0)
        info.endPoint = CGPoint(x: 0.5, y: 1)
        info.cornerRadius = Metrics.windowCornerRadius
        info.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        info.masksToBounds = true
        for layer in [icon, title, appName] { info.addSublayer(layer) }
        root.addSublayer(border)
        border.cornerRadius = Metrics.windowCornerRadius
        root.addSublayer(closeButton)
        closeButton.cornerRadius = Metrics.closeButtonSize / 2
        closeButton.addSublayer(closeMark)
        closeMark.strokeColor = Colors.closeButtonX
        closeMark.lineWidth = 2
        closeMark.lineCap = .round
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 6, y: 6))
        path.addLine(to: CGPoint(x: 14, y: 14))
        path.move(to: CGPoint(x: 14, y: 6))
        path.addLine(to: CGPoint(x: 6, y: 14))
        closeMark.path = path
    }

    func updateContent(_ window: OverviewWindowItem, contentsScale: CGFloat) {
        self.contentsScale = contentsScale
        if title.string as? String != window.title { title.string = window.title }
        let caption = window.isNativeFullscreen ? Self.fullScreenCaption : window.appName
        if appName.string as? String != caption { appName.string = caption }
        if window.isNativeFullscreen {
            emphasizedFullscreenCaption = "\(window.appName) · Full Screen"
        }
        if (icon.contents as AnyObject?) !== window.appIcon { icon.contents = window.appIcon }
        let fontSize = min(13, max(10, window.overviewFrame.height * 0.055))
        if title.fontSize != fontSize {
            title.font = NSFont.systemFont(ofSize: fontSize)
            title.fontSize = fontSize
        }
        for layer in [title, appName] { layer.contentsScale = contentsScale }
    }

    func updateGeometry(
        _ window: OverviewWindowItem,
        frame: CGRect,
        state: OverviewRenderState,
        transition: OverviewNativeTransition? = nil,
        replacing: Bool = false,
        time: CFTimeInterval = CACurrentMediaTime(),
        anchored: Bool = false
    ) {
        let motion = transition.map { _ in motionLayers.map { OverviewLayerMotion($0) } } ?? []
        activeTransition = transition
        root.frame = frame
        let coverage = anchored && preview != nil ? 1 : state.progress
        root.opacity = Float(coverage * (window.matchesSearch ? 1 : 0.3))
        thumbnailClip.frame = root.bounds.insetBy(dx: Metrics.thumbnailInset, dy: Metrics.thumbnailInset)
        updateThumbnailGeometry()
        dimming.frame = root.bounds
        dimming.isHidden = window.matchesSearch
        closeButton.frame = CGRect(
            x: root.bounds.maxX - Metrics.closeButtonSize - Metrics.closeButtonPadding,
            y: root.bounds.maxY - Metrics.closeButtonSize - Metrics.closeButtonPadding,
            width: Metrics.closeButtonSize,
            height: Metrics.closeButtonSize
        )
        updateEmphasis(window, state: state)
        if let transition {
            for snapshot in motion { snapshot.apply(transition, at: time, replacing: replacing) }
        }
    }

    func updateEmphasis(_ window: OverviewWindowItem, state: OverviewRenderState) {
        let selected = window.handle == state.selectedWindowHandle
        let hovered = window.handle == state.hoveredWindowHandle
        updateCaption(window, emphasized: selected || hovered)
        border.borderColor = OverviewRenderer.borderColor(
            isSelected: selected,
            isHovered: hovered,
            palette: state.palette
        )
        border.frame = root.bounds
        border.borderWidth = selected ? Metrics.selectedBorderWidth : Metrics.windowBorderWidth
        border.cornerRadius = Metrics.windowCornerRadius
        closeButton.isHidden = !hovered
        closeButton.backgroundColor = hovered && state.closeButtonHovered ? Colors.closeButtonHover : Colors
            .closeButtonBackground
    }

    func updatePreview(_ frame: OverviewPreviewFrame?, animated: Bool = false) {
        if frame == nil || !animated { finishPreviewReveal() }
        guard preview !== frame else { return }
        let previous = preview
        let motion = activeTransition.map { _ in OverviewLayerMotion(thumbnail) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { withExtendedLifetime(previous) {} }
        preview = frame
        thumbnail.contents = frame?.surface
        thumbnail.contentsRect = frame?.contentsRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        if let frame {
            previewContentSize = CGSize(
                width: CGFloat(frame.surface.width) * frame.contentsRect.width,
                height: CGFloat(frame.surface.height) * frame.contentsRect.height
            )
        } else {
            previewContentSize = .zero
        }
        updateThumbnailGeometry()
        if let activeTransition { motion?.apply(activeTransition, at: CACurrentMediaTime(), replacing: false) }
        if previous == nil, frame != nil, animated {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 0
            animation.toValue = 1
            animation.duration = 0.15
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            thumbnail.add(animation, forKey: "overview.previewReveal")
        }
        CATransaction.commit()
    }

    func finishPreviewReveal() {
        thumbnail.removeAnimation(forKey: "overview.previewReveal")
    }

    private var motionLayers: [CALayer] {
        [root, thumbnailClip, thumbnail, dimming, border, info, closeButton]
    }

    func cancelAnimation() {
        activeTransition = nil
        for layer in motionLayers { OverviewLayerMotion.remove(from: layer) }
    }

    func hit(at point: CGPoint) -> Bool? {
        let frame = displayedFrame
        let bounds = OverviewLayerMotion.displayedBounds(of: root)
        guard !root.isHidden, OverviewLayerMotion.displayedOpacity(of: root) > 0,
              frame.contains(point) else { return nil }
        let local = CGPoint(
            x: point.x - frame.minX + bounds.minX,
            y: point.y - frame.minY + bounds.minY
        )
        return !closeButton.isHidden && OverviewLayerMotion.displayedOpacity(of: closeButton) > 0
            && OverviewLayerMotion.displayedFrame(of: closeButton).contains(local)
    }

    var displayedFrame: CGRect {
        OverviewLayerMotion.displayedFrame(of: root)
    }

    var isAnimating: Bool {
        root.animation(forKey: "overview.position") != nil
            || root.animation(forKey: "overview.bounds") != nil
            || root.animation(forKey: "overview.opacity") != nil
    }

    private func updateThumbnailGeometry() {
        thumbnail.frame = OverviewRenderGeometry.aspectFitRect(
            contentSize: previewContentSize,
            in: thumbnailClip.bounds
        )
    }

    private func updateCaption(_ window: OverviewWindowItem, emphasized: Bool) {
        appName.isHidden = !emphasized && !window.isNativeFullscreen
        let caption = if window.isNativeFullscreen {
            emphasized ? emphasizedFullscreenCaption : Self.fullScreenCaption
        } else {
            window.appName
        }
        if appName.string as? String != caption { appName.string = caption }
        let iconSize = min(24, max(14, window.overviewFrame.height * 0.16))
        let titleHeight = ceil(title.fontSize + 4)
        let textHeight = titleHeight + (appName.isHidden ? 0 : 14)
        let contentHeight = max(iconSize, textHeight)
        info.frame = CGRect(x: 0, y: 0, width: root.bounds.width, height: min(root.bounds.height, contentHeight + 20))
        icon.frame = CGRect(x: 8, y: 6 + (contentHeight - iconSize) / 2, width: iconSize, height: iconSize)
        let textX = icon.frame.maxX + 6
        let textWidth = max(0, root.bounds.width - textX - 8)
        let textY = 6 + (contentHeight - textHeight) / 2
        title.frame = CGRect(x: textX, y: textY + (appName.isHidden ? 0 : 14), width: textWidth, height: titleHeight)
        appName.frame = CGRect(x: textX, y: textY, width: textWidth, height: 14)
    }
}
