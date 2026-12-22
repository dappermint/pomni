// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import PomniLayerCorners

@MainActor
class TabRailWindow: NSPanel {
    private let railView: TabRailView
    let hoverCard: TabRailHoverCardWindow
    private let surfaceID: String
    private let surfaceCoordinator = SurfaceCoordinator.shared
    private var lastFrame: CGRect?
    private var windowServerPlacement: (appKitFrame: CGRect, frame: CGRect)?
    private var isOrderedOutInWindowServer = false
    private var lastOrderingWindowId: Int?
    private var visibleTileFrame = CGRect.null
    private var currentInfo: TabRailInfo?
    private var style: TabRailStyle = .compact
    private var animationGeometryNeedsAccessibilityRefresh = false
    private var registeredSurfaceWindowNumber: Int?
    private var accessibilityDisplayObserver: NSObjectProtocol?

    var onSelect: ((TabRailInfo, Int, WindowToken?) -> Void)?
    var ringOrderedAbove: (@MainActor (UInt32) -> UInt32?)?
    var onDrag: ((TabRailDrag) -> Void)?
    var acceptsDrags: (TabRailInfo) -> Bool = { _ in false }

    init(
        owner: TabRailOwner, workspaceId: WorkspaceDescriptor.ID, motionPolicy: MotionPolicy,
        appInfoCache: AppInfoCache = AppInfoCache()
    ) {
        surfaceID = Self.surfaceID(workspaceId: workspaceId, owner: owner)
        railView = TabRailView(frame: .zero, motionPolicy: motionPolicy, appInfoCache: appInfoCache)
        hoverCard = TabRailHoverCardWindow()

        pomni_window_manager_begin_coordinator_capture()
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = false
        isOpaque = false
        backgroundColor = .clear
        level = .normal
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.managed, .fullScreenAuxiliary]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        pomni_window_manager_end_coordinator_capture()

        railView.onSelect = { [weak self] visualIndex in
            guard let self, let currentInfo else { return }
            let token = currentInfo.tabs.first(where: { $0.visualIndex == visualIndex })?.token
            self.onSelect?(currentInfo, visualIndex, token)
        }
        railView.onDrag = { [weak self] event, location in
            self?.forwardDrag(event, at: location)
        }
        railView.acceptsDrags = { [weak self] in
            guard let self, let currentInfo else { return false }
            return acceptsDrags(currentInfo)
        }
        railView.onHoverChange = { [weak self] tab, itemRect in
            self?.updateHoverCard(tab: tab, itemRect: itemRect)
        }
        contentView = railView

        accessibilityDisplayObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak railView, weak hoverCard] _ in
            Task { @MainActor [weak railView, weak hoverCard] in
                railView?.refreshAppearance()
                hoverCard?.refreshAppearance()
            }
        }
    }

    override func close() {
        dismissHover()
        if let accessibilityDisplayObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityDisplayObserver)
            self.accessibilityDisplayObserver = nil
        }
        surfaceCoordinator.unregister(id: surfaceID)
        registeredSurfaceWindowNumber = nil
        super.close()
    }

    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }

    override func sendEvent(_ event: NSEvent) {
        guard !event.isWindowServerMove else { return }
        super.sendEvent(event)
    }

    var appliedFrame: CGRect {
        guard let windowServerPlacement, windowServerPlacement.appKitFrame == frame else { return frame }
        return windowServerPlacement.frame
    }

    override func convertToScreen(_ rect: NSRect) -> NSRect {
        let origin = appliedFrame.origin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    private func forwardDrag(_ event: TabRailDragGesture.Event, at location: CGPoint) {
        guard let currentInfo, let tab = event.pressedTab(in: currentInfo.tabs) else { return }
        onDrag?(TabRailDrag(
            info: currentInfo,
            visualIndex: tab.visualIndex,
            token: tab.token,
            location: location,
            pressLocation: event.pressPoint
        ))
    }

    func update(info: TabRailInfo, forceOrdering: Bool, style: TabRailStyle = .compact) {
        let frame = TabRailPlacement.frame(
            for: info.visibleTileFrame, tabCount: info.tabCount, style: style, displayFrame: info.displayFrame
        )
        let placedFrame = appliedFrame
        let settledFrame = Self.appKitPlacement(of: frame)
        let needsPlacement = lastFrame != settledFrame || placedFrame != settledFrame
        if self.style != style || needsPlacement || !isOrderedIn {
            dismissHover()
        }
        self.style = style
        currentInfo = info
        visibleTileFrame = info.visibleTileFrame
        let clampedActiveVisualIndex = min(max(0, info.activeVisualIndex), max(0, info.tabCount - 1))
        guard frame.width > 1, frame.height > 1 else {
            railView.update(tabs: info.normalizedTabs, activeVisualIndex: clampedActiveVisualIndex, style: style)
            dismissHover()
            orderOutOfWindowServer()
            lastFrame = nil
            surfaceCoordinator.unregister(id: surfaceID)
            registeredSurfaceWindowNumber = nil
            return
        }

        if needsPlacement {
            if !canKeepWindowServerPlacement(at: settledFrame) || !placeInWindowServer(settledFrame) {
                setFrameReconcilingWindowServer(frame)
            }
            lastFrame = settledFrame
        }
        railView.update(tabs: info.normalizedTabs, activeVisualIndex: clampedActiveVisualIndex, style: style)

        if animationGeometryNeedsAccessibilityRefresh || placedFrame != settledFrame {
            railView.refreshAccessibilityFrames()
        }
        animationGeometryNeedsAccessibilityRefresh = false

        let orderingWindowId = info.orderingWindowId ?? info.activeWindowId
        if TabRailOrderingPolicy.shouldReorder(
            forceOrdering: forceOrdering,
            wasOrderedIn: isOrderedIn,
            lastActiveWindowId: lastOrderingWindowId,
            activeWindowId: orderingWindowId
        ) {
            orderAbove(orderingWindowId)
        }
        syncSurfaceRegistration()
        lastOrderingWindowId = orderingWindowId
    }

    func updateAnimationGeometry(_ command: TabRailGeometryCommand) {
        guard let currentInfo, currentInfo.key == command.key else { return }
        visibleTileFrame = command.visibleTileFrame
        let target = TabRailPlacement.frame(
            for: Self.appKitPlacement(of: command.visibleTileFrame),
            tabCount: currentInfo.tabCount, style: style, displayFrame: command.displayFrame
        )
        let frame = Self.appKitPlacement(of: target)
        guard frame.width > 1, frame.height > 1 else {
            dismissHover()
            orderOutOfWindowServer()
            if registeredSurfaceWindowNumber != nil {
                surfaceCoordinator.unregister(id: surfaceID)
                registeredSurfaceWindowNumber = nil
            }
            lastFrame = nil
            return
        }
        let orderingWindowId = command.orderingWindowId ?? currentInfo.activeWindowId
        let needsOrdering = !isOrderedIn || lastOrderingWindowId != orderingWindowId
        if frame != lastFrame || frame != appliedFrame {
            dismissHover()
            animationGeometryNeedsAccessibilityRefresh = true
            if frame.size != self.frame.size || !placeInWindowServer(frame) {
                railView.performWithoutAccessibilityGeometryUpdates {
                    setFrameReconcilingWindowServer(frame)
                    railView.needsDisplay = true
                }
            }
            lastFrame = frame
        }

        guard needsOrdering else { return }
        orderAbove(orderingWindowId)
        syncSurfaceRegistration()
        lastOrderingWindowId = orderingWindowId
    }

    private func orderAbove(_ target: Int?) {
        let target = target.flatMap(UInt32.init(exactly:))
        if !isVisible || target == nil { orderFront(nil) }
        if isOrderedOutInWindowServer {
            orderInWindowServer(above: target)
            isOrderedOutInWindowServer = false
        }
        if let target { orderDirectly(above: target) }
    }

    private func orderOutOfWindowServer() {
        guard isOrderedIn else { return }
        hideInWindowServer()
        isOrderedOutInWindowServer = true
    }

    func hideInWindowServer() {
        SkyLight.shared.transactionHide(UInt32(windowNumber))
    }

    func orderInWindowServer(above target: UInt32?) {
        SkyLight.shared.orderWindow(UInt32(windowNumber), relativeTo: target ?? 0)
    }

    func orderDirectly(above target: UInt32) {
        order(.above, directlyRelativeTo: target)
    }

    private func canKeepWindowServerPlacement(at target: CGRect) -> Bool {
        windowServerPlacement?.appKitFrame == frame
            && target.size == frame.size
            && staysOnItsDisplay(at: target)
    }

    func moveInWindowServer(to target: CGRect) -> Bool {
        SkyLight.shared.transactionMove(
            UInt32(windowNumber),
            origin: ScreenCoordinateSpace.toWindowServer(rect: target).origin
        )
    }

    private func placeInWindowServer(_ target: CGRect) -> Bool {
        guard moveInWindowServer(to: target) else { return false }
        windowServerPlacement = (frame, target)
        return true
    }

    private func setFrameReconcilingWindowServer(_ target: CGRect) {
        let previousAppliedFrame = appliedFrame
        let windowServerOriginDiverged = previousAppliedFrame != frame
        setFrame(target, display: false)
        railView.frame = CGRect(origin: .zero, size: target.size)
        if windowServerOriginDiverged, !moveInWindowServer(to: Self.appKitPlacement(of: target)) {
            setFrame(previousAppliedFrame, display: false)
            setFrame(target, display: false)
            railView.frame = CGRect(origin: .zero, size: target.size)
        }
        windowServerPlacement = nil
    }

    private static func appKitPlacement(of frame: CGRect) -> CGRect {
        CGRect(origin: CGPoint(x: frame.minX.rounded(.down), y: frame.minY.rounded(.down)), size: frame.size)
    }

    private func dismissHover() {
        railView.invalidateHover()
        hoverCard.hide()
    }

    private func updateHoverCard(tab: TabRailTabInfo?, itemRect: CGRect?) {
        guard let tab, let itemRect, let currentInfo, isOrderedIn else {
            hoverCard.hide()
            return
        }
        let screenFrame = screen?.visibleFrame
            ?? NSScreen.screens.first(where: { $0.frame.intersects(appliedFrame) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        guard let screenFrame else {
            hoverCard.hide()
            return
        }
        let cardFrame = TabRailHoverCardPlacement.frame(
            railFrame: lastFrame ?? appliedFrame,
            itemRect: itemRect,
            cardSize: TabRailMetrics.hoverCardSize,
            visibleFrame: screenFrame,
            gap: TabRailMetrics.hoverCardGap
        )
        hoverCard.show(tab: tab, tabCount: currentInfo.tabCount, frame: cardFrame)
    }

    private func syncSurfaceRegistration() {
        let currentWindowNumber = windowNumber
        guard currentWindowNumber > 0 else {
            surfaceCoordinator.unregister(id: surfaceID)
            registeredSurfaceWindowNumber = nil
            return
        }
        guard registeredSurfaceWindowNumber != currentWindowNumber else { return }

        surfaceCoordinator.registerWindowNumber(
            id: surfaceID,
            windowNumber: currentWindowNumber,
            frameProvider: { [weak self] in
                self?.lastFrame
            },
            visibilityProvider: { [weak self] in
                self?.isOrderedIn == true && self?.lastFrame != nil
            },
            policy: SurfacePolicy(
                kind: .tabRail,
                hitTestPolicy: .interactive,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
        registeredSurfaceWindowNumber = currentWindowNumber
    }

    private static func surfaceID(workspaceId: WorkspaceDescriptor.ID, owner: TabRailOwner) -> String {
        "tab-rail-\(workspaceId.uuidString)-\(owner.surfaceIdentifier)"
    }
}

extension TabRailWindow {
    var isOrderedIn: Bool {
        isVisible && !isOrderedOutInWindowServer
    }

    func isOrderedAbove(_ target: Int, at location: CGPoint?) -> Bool {
        guard currentInfo?.activeWindowId == target, lastOrderingWindowId == target, isOrderedIn else { return false }
        guard let location else { return true }
        return visibleTileFrame.contains(location) || appliedFrame.contains(location)
    }

    func restoreOrdering() {
        guard isOrderedIn, let target = lastOrderingWindowId.flatMap(CGWindowID.init(exactly:)) else { return }
        orderDirectly(above: target)
    }

    func dragTarget(at point: CGPoint) -> (token: WindowToken, visualIndex: Int)? {
        guard isOrderedIn else { return nil }
        let frame = appliedFrame
        guard frame.contains(point) else { return nil }
        return railView.dragTarget(at: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY))
    }
}

final class TabRailView: NSView {
    private var tabs: [TabRailTabInfo] = []
    private let trackView: TabRailTrackView
    private let motionPolicy: MotionPolicy
    private let appInfoCache: AppInfoCache
    private var iconView: TabRailIconView?
    private var style: TabRailStyle = .compact
    private var railLayout = TabRailLayout.empty
    private var scrollRemainder: CGFloat = 0

    private var isHovered = false {
        didSet {
            guard oldValue != isHovered else { return }
            updateTrackView()
            if !isHovered {
                onHoverChange?(nil, nil)
            }
        }
    }

    private var hoveredVisualIndex: Int? {
        didSet {
            guard oldValue != hoveredVisualIndex else { return }
            updateTrackView()
        }
    }

    private var tracking: NSTrackingArea?
    private var accessibilityTabElements: [TabRailAccessibilityElement] = []
    private var suppressAccessibilityGeometryUpdates = false

    private var tabCount: Int {
        tabs.count
    }

    private var activeVisualIndex = 0

    var onSelect: ((Int) -> Void)?
    var onDrag: ((TabRailDragGesture.Event, CGPoint) -> Void)?
    var acceptsDrags: () -> Bool = { false }
    private var dragGesture = TabRailDragGesture()
    var onHoverChange: ((TabRailTabInfo?, CGRect?) -> Void)?

    init(frame frameRect: NSRect, motionPolicy: MotionPolicy, appInfoCache: AppInfoCache = AppInfoCache()) {
        self.motionPolicy = motionPolicy
        self.appInfoCache = appInfoCache
        trackView = TabRailTrackView(frame: .zero, motionPolicy: motionPolicy)
        super.init(frame: frameRect)
        addSubview(trackView)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(tabs: [TabRailTabInfo], activeVisualIndex: Int, style: TabRailStyle = .compact) {
        let styleChanged = self.style != style
        if styleChanged {
            invalidateHover()
            self.style = style
            configureStyle()
        }
        let metadataChanged = !Self.hasSameAccessibilityMetadata(self.tabs, tabs)
        let tabsChanged = self.tabs != tabs
        let activeChanged = self.activeVisualIndex != activeVisualIndex
        let countChanged = self.tabs.count != tabs.count
        self.tabs = tabs
        self.activeVisualIndex = activeVisualIndex
        if style == .appIcons {
            iconView?.update(tabs: tabs, activeVisualIndex: activeVisualIndex)
        }
        let keepPosition = !styleChanged && !countChanged && railLayout.items.contains {
            $0.visualIndex == activeVisualIndex
        }
        updateTrackView(
            rebuildLayout: countChanged || activeChanged || styleChanged,
            firstVisibleIndex: keepPosition ? railLayout.items.first?.visualIndex : nil
        )

        if metadataChanged || styleChanged {
            refreshAccessibilityElements()
        } else if activeChanged {
            refreshAccessibilityFrames()
            updateAccessibilitySelection(postNotification: true)
        }
        if tabsChanged || activeChanged {
            notifyHoverChange()
        }
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let sizeChanged = frame.size != newSize
        super.setFrameSize(newSize)
        guard sizeChanged else { return }
        iconView?.frame = bounds
        updateTrackView(rebuildLayout: true)
        if !suppressAccessibilityGeometryUpdates {
            refreshAccessibilityElements()
        }
    }

    func performWithoutAccessibilityGeometryUpdates(_ body: () -> Void) {
        suppressAccessibilityGeometryUpdates = true
        body()
        suppressAccessibilityGeometryUpdates = false
    }

    func refreshAppearance() {
        needsDisplay = true
        trackView.refreshAppearance()
        iconView?.refreshAppearance()
        updateTrackView()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateTrackView(rebuildLayout: true)
        refreshAccessibilityFrames()
    }

    func invalidateHover() {
        isHovered = false
        hoveredVisualIndex = nil
    }

    func refreshAccessibilityFrames() {
        let items = currentLayout().items
        guard items.count == accessibilityTabElements.count,
              zip(accessibilityTabElements, items).allSatisfy({ pair in
                  pair.0.visualIndex == pair.1.visualIndex
              })
        else {
            refreshAccessibilityElements()
            NSAccessibility.post(element: self, notification: .layoutChanged)
            return
        }
        for (element, item) in zip(accessibilityTabElements, items) {
            element.updateScreenFrame(screenFrame(for: item.hitRect))
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func updateTrackingAreas() {
        if let tracking {
            removeTrackingArea(tracking)
        }
        let nextTracking = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        tracking = nextTracking
        addTrackingArea(nextTracking)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoveredVisualIndex(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoveredVisualIndex(with: event)
    }

    override func mouseExited(with _: NSEvent) {
        invalidateHover()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let item = item(at: point) else { return }
        if acceptsDrags() {
            dragGesture.press(
                visualIndex: item.visualIndex,
                token: tabs.first { $0.visualIndex == item.visualIndex }?.token,
                at: NSEvent.mouseLocation
            )
        }
        onSelect?(item.visualIndex)
    }

    override func mouseDragged(with event: NSEvent) {
        guard acceptsDrags() else { return super.mouseDragged(with: event) }
        let location = NSEvent.mouseLocation
        guard let gestureEvent = dragGesture.drag(to: location) else { return }
        onDrag?(gestureEvent, location)
    }

    override func mouseUp(with event: NSEvent) {
        dragGesture.release()
        guard acceptsDrags() else { return super.mouseUp(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if style == .appIcons {
            iconView?.scrollWheel(with: event)
            return
        }
        guard let first = railLayout.items.first?.visualIndex, railLayout.items.count < tabCount else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase == .began { scrollRemainder = 0 }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        scrollRemainder -= event.hasPreciseScrollingDeltas ? delta / TabRailMetrics
            .minimumHitHeight : (delta > 0 ? 1 : -1)
        let steps = Int(scrollRemainder)
        scrollRemainder -= CGFloat(steps)
        if steps != 0 { scrollCompactRail(to: first + steps) }
    }

    private func scrollCompactRail(to index: Int) {
        let first = min(max(0, index), tabCount - railLayout.items.count)
        guard first != railLayout.items.first?.visualIndex else { return }
        invalidateHover()
        updateTrackView(rebuildLayout: true, firstVisibleIndex: first)
        refreshAccessibilityFrames()
    }

    private func reveal(_ index: Int) {
        if style == .appIcons {
            iconView?.reveal(index)
        } else if !railLayout.items.contains(where: { $0.visualIndex == index }) {
            scrollCompactRail(to: index - railLayout.items.count / 2)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard style == .compact, let first = railLayout.items.first?.visualIndex,
              railLayout.items.count < tabCount else { return }
        let x = railLayout.barRect.minX / 2
        let path = NSBezierPath()
        func chevron(at y: CGFloat, direction: CGFloat) {
            path.move(to: CGPoint(x: x - 3, y: y + direction * 2))
            path.line(to: CGPoint(x: x, y: y))
            path.line(to: CGPoint(x: x + 3, y: y + direction * 2))
        }
        if first > 0 { chevron(at: bounds.maxY - 1, direction: -1) }
        if first + railLayout.items.count < tabCount { chevron(at: bounds.minY + 1, direction: 1) }
        NSColor.labelColor.setStroke()
        path.stroke()
    }

    func dragTarget(at point: CGPoint) -> (token: WindowToken, visualIndex: Int)? {
        let visualIndex = style == .appIcons
            ? iconView?.visualIndex(at: point, in: self)
            : trackView.visualIndex(at: point)
        guard let visualIndex else { return nil }
        for index in tabs.indices where tabs[index].visualIndex == visualIndex {
            guard let token = tabs[index].token else { return nil }
            return (token, visualIndex)
        }
        return nil
    }

    func item(at point: CGPoint) -> TabRailLayout.Item? {
        if style == .appIcons {
            return currentLayout().items.first { !$0.hitRect.isEmpty && $0.hitRect.contains(point) }
        }
        guard railLayout.railRect.contains(point) else { return nil }
        let markerRects = trackView.presentedMarkerRects()
        let hitRects = TabRailSegmentGeometry.hitRects(markerRects: markerRects, railRect: railLayout.railRect)
        guard let item = railLayout.items.first(where: { hitRects[$0.visualIndex]?.contains(point) == true }),
              let hitRect = hitRects[item.visualIndex],
              let markerRect = markerRects[item.visualIndex] else { return nil }
        return .init(visualIndex: item.visualIndex, hitRect: hitRect, pillRect: markerRect)
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .group
    }

    override func accessibilityChildren() -> [Any]? {
        accessibilityTabElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        accessibilityTabElements.filter(\.isSelected)
    }

    override func accessibilityLabel() -> String? {
        "Window tabs"
    }

    override func accessibilityValue() -> Any? {
        guard tabCount > 0 else { return "No tabs" }
        let clampedActiveVisualIndex = min(max(0, activeVisualIndex), tabCount - 1)
        return "Tab \(clampedActiveVisualIndex + 1) of \(tabCount) selected"
    }

    override func accessibilityHelp() -> String? {
        style == .appIcons
            ? "Click an app icon to select its window. Scroll to see more tabs."
            : "Click a segment to select that tab. Scroll to see more tabs."
    }
}

extension TabRailView {
    private func updateHoveredVisualIndex(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let item = item(at: point)
        let changed = !isHovered || hoveredVisualIndex != item?.visualIndex
        isHovered = item != nil
        hoveredVisualIndex = item?.visualIndex
        guard changed else { return }
        let tab = tabs.first { $0.visualIndex == item?.visualIndex }
        onHoverChange?(tab, item?.pillRect)
    }

    private func updateTrackView(rebuildLayout: Bool = false, firstVisibleIndex: Int? = nil) {
        guard style == .compact else {
            iconView?.updateHover(hoveredVisualIndex)
            return
        }
        if rebuildLayout {
            railLayout = TabRailLayout(
                tabCount: tabCount,
                bounds: bounds,
                activeVisualIndex: activeVisualIndex,
                scale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2,
                firstVisibleIndex: firstVisibleIndex
            )
            trackView.frame = railLayout.barRect
            needsDisplay = true
        }
        trackView.update(
            layout: railLayout,
            activeVisualIndex: activeVisualIndex,
            hoveredVisualIndex: hoveredVisualIndex,
            railHovered: isHovered
        )
    }

    private func notifyHoverChange() {
        guard isHovered,
              let hoveredVisualIndex,
              let tab = tabs.first(where: { $0.visualIndex == hoveredVisualIndex }),
              let item = currentLayout().items.first(where: { $0.visualIndex == hoveredVisualIndex })
        else {
            onHoverChange?(nil, nil)
            return
        }
        onHoverChange?(tab, item.pillRect)
    }

    private func currentLayout() -> TabRailLayout {
        if style == .appIcons { return iconView?.railLayout(in: self) ?? .empty }
        guard railLayout.items.count < tabCount else { return railLayout }
        // Offscreen tabs stay reachable via accessibility focus.
        let visible = Dictionary(uniqueKeysWithValues: railLayout.items.map { ($0.visualIndex, $0) })
        let items = tabs.map { visible[$0.visualIndex] ?? .init(
            visualIndex: $0.visualIndex,
            hitRect: .zero,
            pillRect: .zero
        ) }
        return .init(railRect: railLayout.railRect, barRect: railLayout.barRect, items: items)
    }

    private func configureStyle() {
        needsDisplay = true
        trackView.isHidden = style != .compact
        if style == .appIcons {
            let icons = TabRailIconView(motionPolicy: motionPolicy, appInfoCache: appInfoCache)
            icons.frame = bounds
            icons.onWillScroll = { [weak self] in self?.invalidateHover() }
            icons.onDidScroll = { [weak self] in
                guard let self, !suppressAccessibilityGeometryUpdates else { return }
                refreshAccessibilityFrames()
            }
            iconView = icons
            addSubview(icons)
        } else {
            iconView?.removeFromSuperview()
            iconView = nil
        }
    }
}

extension TabRailView {
    private func refreshAccessibilityElements() {
        let layout = currentLayout()
        let tabsByVisualIndex = Dictionary(tabs.map { ($0.visualIndex, $0) }, uniquingKeysWith: { first, _ in first })
        let existingElements = Dictionary(
            accessibilityTabElements.map { ($0.visualIndex, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        accessibilityTabElements = layout.items.compactMap { item in
            guard let tab = tabsByVisualIndex[item.visualIndex] else {
                return nil
            }
            let screenFrame = screenFrame(for: item.hitRect)
            if let element = existingElements[item.visualIndex] {
                element.update(tab: tab, screenFrame: screenFrame)
                return element
            }
            let element = TabRailAccessibilityElement(
                parent: self,
                tab: tab,
                screenFrame: screenFrame,
                pressAction: { [weak self] visualIndex in
                    _ = self?.performAccessibilitySelection(visualIndex)
                },
                revealAction: { [weak self] visualIndex in
                    self?.reveal(visualIndex)
                }
            )
            return element
        }
        updateAccessibilitySelection(postNotification: false)
    }

    private func updateAccessibilitySelection(postNotification: Bool) {
        for element in accessibilityTabElements {
            element.updateSelected(element.visualIndex == activeVisualIndex, postNotification: postNotification)
        }
    }

    private func performAccessibilitySelection(_ visualIndex: Int) -> Bool {
        guard tabs.contains(where: { $0.visualIndex == visualIndex }) else { return false }
        reveal(visualIndex)
        onSelect?(visualIndex)
        return true
    }

    private func screenFrame(for rect: CGRect) -> CGRect {
        guard let window, !rect.isEmpty else { return .zero }
        let windowRect = convert(rect, to: nil)
        return window.convertToScreen(windowRect)
    }

    private static func hasSameAccessibilityMetadata(
        _ lhs: [TabRailTabInfo],
        _ rhs: [TabRailTabInfo]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (left, right) in zip(lhs, rhs) {
            guard left.visualIndex == right.visualIndex,
                  left.windowId == right.windowId,
                  left.appName == right.appName,
                  left.title == right.title
            else {
                return false
            }
        }
        return true
    }
}

final class TabRailTrackView: NSVisualEffectView {
    private let overlayView: TabRailTrackOverlayView

    init(frame frameRect: NSRect, motionPolicy: MotionPolicy) {
        overlayView = TabRailTrackOverlayView(frame: .zero, motionPolicy: motionPolicy)
        super.init(frame: frameRect)
        state = .active
        wantsLayer = true
        layer?.cornerRadius = TabRailMetrics.trackCornerRadius
        layer?.masksToBounds = true
        overlayView.frame = bounds
        overlayView.autoresizingMask = [.width, .height]
        addSubview(overlayView)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    func presentedMarkerRects() -> [Int: CGRect] {
        overlayView.presentedMarkerRects()
    }

    func visualIndex(at point: CGPoint) -> Int? {
        overlayView.visualIndex(at: point)
    }

    func update(
        layout: TabRailLayout,
        activeVisualIndex: Int,
        hoveredVisualIndex: Int?,
        railHovered: Bool
    ) {
        overlayView.update(
            layout: layout,
            activeVisualIndex: activeVisualIndex,
            hoveredVisualIndex: hoveredVisualIndex,
            railHovered: railHovered
        )
    }

    func refreshAppearance() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        material = reduceTransparency ? .windowBackground : .hudWindow
        blendingMode = reduceTransparency ? .withinWindow : .behindWindow
        layer?.backgroundColor = reduceTransparency
            ? NSColor.windowBackgroundColor.cgColor
            : NSColor.clear.cgColor
        overlayView.refreshAppearance()
    }
}

final class TabRailTrackOverlayView: NSView {
    private static let selectionAnimationDuration: CFTimeInterval = 0.25

    private var railLayout = TabRailLayout.empty
    private var activeVisualIndex = 0
    private var hoveredVisualIndex: Int?
    private var railHovered = false
    private(set) var segmentLayers: [Int: CAShapeLayer] = [:]
    private var hasRenderedSegments = false
    private let motionPolicy: MotionPolicy

    init(frame frameRect: NSRect, motionPolicy: MotionPolicy) {
        self.motionPolicy = motionPolicy
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSegmentLayers(
            animateSelectionChange: false,
            preserveRunningPathAnimation: false,
            preserveRunningColorAnimation: false
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func update(
        layout: TabRailLayout,
        activeVisualIndex: Int,
        hoveredVisualIndex: Int?,
        railHovered: Bool
    ) {
        let activeChanged = hasRenderedSegments && self.activeVisualIndex != activeVisualIndex
        let hoverChanged = self.hoveredVisualIndex != hoveredVisualIndex || self.railHovered != railHovered
        let layoutChanged = railLayout != layout
        guard layoutChanged || activeChanged || hoverChanged else { return }
        let layersChanged = railLayout.items.map(\.visualIndex) != layout.items.map(\.visualIndex)
        let geometryStable = railLayout.railRect == layout.railRect
            && railLayout.barRect == layout.barRect && !layersChanged

        railLayout = layout
        self.activeVisualIndex = activeVisualIndex
        self.hoveredVisualIndex = hoveredVisualIndex
        self.railHovered = railHovered

        if layersChanged {
            rebuildSegmentLayers()
        }
        updateSegmentLayers(
            animateSelectionChange: activeChanged
                && geometryStable
                && motionPolicy.animationsEnabled,
            preserveRunningPathAnimation: !activeChanged && geometryStable,
            preserveRunningColorAnimation: !activeChanged && !hoverChanged && geometryStable
        )
        hasRenderedSegments = !layout.items.isEmpty
        needsDisplay = true
    }

    func presentedMarkerRects() -> [Int: CGRect] {
        var rects: [Int: CGRect] = [:]
        rects.reserveCapacity(railLayout.items.count)
        for item in railLayout.items {
            if let path = segmentLayers[item.visualIndex]?.presentation()?.path {
                rects[item.visualIndex] = path.boundingBoxOfPath.offsetBy(
                    dx: railLayout.barRect.minX,
                    dy: railLayout.barRect.minY
                )
            } else {
                rects[item.visualIndex] = item.pillRect
            }
        }
        return rects
    }

    func visualIndex(at point: CGPoint) -> Int? {
        guard railLayout.railRect.contains(point) else { return nil }
        var previous: (visualIndex: Int, midY: CGFloat)?
        for index in railLayout.items.indices {
            let item = railLayout.items[index]
            let marker: CGRect
            if let path = segmentLayers[item.visualIndex]?.presentation()?.path {
                marker = path.boundingBoxOfPath.offsetBy(
                    dx: railLayout.barRect.minX, dy: railLayout.barRect.minY
                )
            } else {
                marker = item.pillRect
            }
            if let previous, point.y >= (previous.midY + marker.midY) / 2 {
                return previous.visualIndex
            }
            previous = (item.visualIndex, marker.midY)
        }
        return previous?.visualIndex
    }

    func refreshAppearance() {
        updateSegmentLayers(
            animateSelectionChange: false,
            preserveRunningPathAnimation: false,
            preserveRunningColorAnimation: false
        )
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        let localBounds = bounds.insetBy(
            dx: TabRailMetrics.trackBorderWidth / 2,
            dy: TabRailMetrics.trackBorderWidth / 2
        )
        if railHovered {
            TabRailMetrics.hoverColor.setFill()
            NSBezierPath(
                roundedRect: localBounds,
                xRadius: TabRailMetrics.trackCornerRadius,
                yRadius: TabRailMetrics.trackCornerRadius
            ).fill()
        }

        TabRailMetrics.trackBorderColor.setStroke()
        let border = NSBezierPath(
            roundedRect: localBounds,
            xRadius: TabRailMetrics.trackCornerRadius,
            yRadius: TabRailMetrics.trackCornerRadius
        )
        border.lineWidth = TabRailMetrics.trackBorderWidth
        border.stroke()
    }

    private func rebuildSegmentLayers() {
        for segmentLayer in segmentLayers.values {
            segmentLayer.removeAllAnimations()
            segmentLayer.removeFromSuperlayer()
        }
        segmentLayers.removeAll(keepingCapacity: true)

        for item in railLayout.items {
            let segmentLayer = CAShapeLayer()
            segmentLayer.actions = [
                "path": NSNull(),
                "fillColor": NSNull(),
                "bounds": NSNull(),
                "position": NSNull()
            ]
            layer?.addSublayer(segmentLayer)
            segmentLayers[item.visualIndex] = segmentLayer
        }
    }

    private func updateSegmentLayers(
        animateSelectionChange: Bool,
        preserveRunningPathAnimation: Bool,
        preserveRunningColorAnimation: Bool
    ) {
        guard !railLayout.items.isEmpty else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let startTime = CACurrentMediaTime()

        for item in railLayout.items {
            guard let segmentLayer = segmentLayers[item.visualIndex] else { continue }
            let rect = item.pillRect.offsetBy(dx: -railLayout.barRect.minX, dy: -railLayout.barRect.minY)
            let selected = item.visualIndex == activeVisualIndex
            let hovered = hoveredVisualIndex == item.visualIndex
            let targetPath = CGPath(
                roundedRect: rect,
                cornerWidth: TabRailMetrics.segmentCornerRadius,
                cornerHeight: TabRailMetrics.segmentCornerRadius,
                transform: nil
            )
            let color = selected
                ? TabRailMetrics.selectedColor(hovered: hovered)
                : TabRailMetrics.unselectedColor(hovered: hovered, railHovered: railHovered)
            let targetColor = color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor
            let presentation = segmentLayer.presentation()
            let fromPath = presentation?.path ?? segmentLayer.path
            let fromColor = presentation?.fillColor ?? segmentLayer.fillColor

            if !preserveRunningPathAnimation {
                segmentLayer.removeAnimation(forKey: "selection.path")
            }
            if !preserveRunningColorAnimation {
                segmentLayer.removeAnimation(forKey: "selection.color")
            }
            segmentLayer.frame = bounds
            segmentLayer.contentsScale = scale
            segmentLayer.path = targetPath
            segmentLayer.fillColor = targetColor

            guard animateSelectionChange, let fromPath, let fromColor else { continue }
            let timing = CAMediaTimingFunction(name: .easeInEaseOut)
            let pathAnimation = CABasicAnimation(keyPath: "path")
            pathAnimation.fromValue = fromPath
            pathAnimation.toValue = targetPath
            pathAnimation.duration = Self.selectionAnimationDuration
            pathAnimation.beginTime = segmentLayer.convertTime(startTime, from: nil)
            pathAnimation.timingFunction = timing
            segmentLayer.add(pathAnimation, forKey: "selection.path")

            let colorAnimation = CABasicAnimation(keyPath: "fillColor")
            colorAnimation.fromValue = fromColor
            colorAnimation.toValue = targetColor
            colorAnimation.duration = Self.selectionAnimationDuration
            colorAnimation.beginTime = segmentLayer.convertTime(startTime, from: nil)
            colorAnimation.timingFunction = timing
            segmentLayer.add(colorAnimation, forKey: "selection.color")
        }
    }
}

final class TabRailIconView: NSVisualEffectView {
    let scrollView = NSScrollView()
    private let document = TabRailIconDocumentView()
    private let motionPolicy: MotionPolicy
    private let appInfoCache: AppInfoCache
    private var tokens: [WindowToken?] = []
    private(set) var rows: [TabRailIconRowView] = []
    private var activeVisualIndex = 0
    private var hoveredVisualIndex: Int?
    var onWillScroll: (() -> Void)?
    var onDidScroll: (() -> Void)?

    init(motionPolicy: MotionPolicy, appInfoCache: AppInfoCache) {
        self.motionPolicy = motionPolicy
        self.appInfoCache = appInfoCache
        super.init(frame: .zero)
        state = .active
        wantsLayer = true
        layer?.cornerRadius = TabRailMetrics.trackCornerRadius
        layer?.masksToBounds = true
        let clip = scrollView.contentView
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification, object: clip
        )
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = document
        addSubview(scrollView)
        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func scrollWheel(with event: NSEvent) {
        onWillScroll?()
        scrollView.scrollWheel(with: event)
    }

    @objc private func clipBoundsChanged() {
        onWillScroll?()
        needsDisplay = true
        onDidScroll?()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let heightChanged = bounds.height != newSize.height
        super.setFrameSize(newSize)
        scrollView.frame = bounds
        layoutRows()
        if heightChanged, newSize.height > 0 { reveal(activeVisualIndex) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func update(tabs: [TabRailTabInfo], activeVisualIndex: Int) {
        let nextTokens = tabs.map(\.token)
        let membershipChanged = tokens != nextTokens || rows.count != tabs.count
        let activeChanged = self.activeVisualIndex != activeVisualIndex
        if membershipChanged {
            rebuildRows(tabs: tabs, tokens: nextTokens)
        }
        self.activeVisualIndex = activeVisualIndex
        updateSelection(animate: activeChanged && !membershipChanged)
        if membershipChanged || activeChanged {
            reveal(activeVisualIndex)
        }
    }

    func updateHover(_ visualIndex: Int?) {
        guard hoveredVisualIndex != visualIndex else { return }
        hoveredVisualIndex = visualIndex
        updateSelection(animate: false)
    }

    func reveal(_ visualIndex: Int) {
        guard rows.indices.contains(visualIndex) else { return }
        let rect = rows[visualIndex].frame
        let visible = scrollView.contentView.bounds
        var origin = visible.origin
        if rect.height > visible.height {
            origin.y = rect.midY - visible.height / 2
        } else if rect.minY < visible.minY {
            origin.y = rect.minY
        } else if rect.maxY > visible.maxY {
            origin.y = rect.maxY - visible.height
        }
        scroll(to: origin)
    }

    func railLayout(in view: NSView) -> TabRailLayout {
        let viewport = convert(bounds, to: view)
        let items = rows.enumerated().map { index, row in
            let hit = document.convert(row.frame, to: view).intersection(viewport)
            let icon = row.convert(row.imageView.frame, to: view).intersection(viewport)
            return TabRailLayout.Item(
                visualIndex: index,
                hitRect: hit.isNull ? .zero : hit,
                pillRect: icon.isNull ? (hit.isNull ? .zero : hit) : icon
            )
        }
        return TabRailLayout(railRect: viewport, barRect: viewport, items: items)
    }

    func visualIndex(at point: CGPoint, in view: NSView) -> Int? {
        let viewport = convert(bounds, to: view)
        guard viewport.contains(point) else { return nil }
        for index in rows.indices {
            let hit = document.convert(rows[index].frame, to: view).intersection(viewport)
            if !hit.isEmpty, hit.contains(point) { return index }
        }
        return nil
    }

    func refreshAppearance() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        material = reduceTransparency ? .windowBackground : .hudWindow
        blendingMode = reduceTransparency ? .withinWindow : .behindWindow
        layer?.backgroundColor = reduceTransparency ? NSColor.windowBackgroundColor.cgColor : NSColor.clear.cgColor
        layer?.borderColor = TabRailMetrics.trackBorderColor.cgColor
        layer?.borderWidth = TabRailMetrics.trackBorderWidth
        for row in rows { row.refreshAppearance() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let visible = scrollView.contentView.bounds
        NSColor.labelColor.withAlphaComponent(0.7).setStroke()
        if visible.minY > 0 {
            drawEdgeCue(at: bounds.maxY - 2, direction: -1)
        }
        if visible.maxY < document.bounds.height {
            drawEdgeCue(at: bounds.minY + 2, direction: 1)
        }
    }

    private func drawEdgeCue(at y: CGFloat, direction: CGFloat) {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: bounds.midX - 3, y: y + direction * 2))
        path.line(to: CGPoint(x: bounds.midX, y: y))
        path.line(to: CGPoint(x: bounds.midX + 3, y: y + direction * 2))
        path.lineWidth = 1
        path.stroke()
    }

    private func rebuildRows(tabs: [TabRailTabInfo], tokens nextTokens: [WindowToken?]) {
        var reusable: [WindowToken: TabRailIconRowView] = [:]
        for (token, row) in zip(tokens, rows) {
            if let token { reusable[token] = row }
            row.removeFromSuperview()
        }
        tokens = nextTokens
        rows = tabs.map { tab in
            let row = tab.token.flatMap { reusable.removeValue(forKey: $0) }
                ?? TabRailIconRowView(
                    image: tab.icon ?? tab.token.flatMap { appInfoCache.info(for: $0.pid)?.icon },
                    motionPolicy: motionPolicy
                )
            document.addSubview(row)
            return row
        }
        layoutRows()
    }

    private func layoutRows() {
        let rowHeight = TabRailStyle.iconRowHeight
        document.setFrameSize(CGSize(width: bounds.width, height: CGFloat(rows.count) * rowHeight))
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
        }
        scroll(to: scrollView.contentView.bounds.origin)
    }

    private func scroll(to origin: CGPoint) {
        let clip = scrollView.contentView
        let maxOffset = max(0, document.bounds.height - clip.bounds.height)
        onWillScroll?()
        clip.scroll(to: CGPoint(x: 0, y: min(max(0, origin.y), maxOffset)))
        scrollView.reflectScrolledClipView(clip)
    }

    private func updateSelection(animate: Bool) {
        for (index, row) in rows.enumerated() {
            row.update(selected: index == activeVisualIndex, hovered: index == hoveredVisualIndex, animate: animate)
        }
    }
}

private final class TabRailIconDocumentView: NSView {
    override var isFlipped: Bool {
        true
    }
}
