// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
import Foundation

@MainActor
final class OverviewView: NSView {
    private(set) var layout: OverviewLayout = .init()
    private(set) var searchQuery: String = ""
    private(set) var palette: OverviewRenderPalette
    private(set) var selection: OverviewSelection?
    var selectedWindowHandle: WindowHandle? {
        selection?.windowHandle
    }

    private(set) var presentationProgress: Double = 0

    private let displayId: CGDirectDisplayID

    var onWindowSelected: ((WindowHandle) -> Void)?
    var onWindowClosed: ((WindowHandle) -> Void)?
    var onNewWorkspace: (() -> Void)?
    var onTabSelected: ((WindowHandle) -> Void)?
    var onSearchChanged: ((String) -> Void)?
    var onStripPan: ((CGPoint, CGFloat) -> Void)?
    var onWorkspaceSelected: ((WorkspaceDescriptor.ID) -> Void)?
    var onOverflowPillPressed: ((OverviewOverflowPill) -> Void)?
    var onDismiss: (() -> Void)?
    var onScroll: ((CGFloat) -> Void)?
    var onScrollEvent: ((OverviewScrollInput.Event) -> Void)?
    var onDragBegin: ((WindowHandle, CGPoint) -> Void)?
    var onDragUpdate: ((CGPoint) -> Void)?
    var onDragEnd: ((CGPoint) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var rightDragPoint: CGPoint?
    private var closeCandidate: WindowHandle?
    private var dragCandidateHandle: WindowHandle?
    private var dragStartPoint: CGPoint = .zero
    private var isDragging: Bool = false
    private var hoveredWindowHandle: WindowHandle?
    private var closeButtonHovered = false
    private var tabPicker: OverviewTabPicker?
    var isTabPickerOpen: Bool {
        tabPicker != nil
    }

    let searchField = NSTextField()
    let clearButton = NSButton()
    var accessibilityCards: [OverviewSelection: OverviewAccessibilityElement] = [:]
    private(set) var isInteractive = false
    let layerRenderer: OverviewLayerRenderer
    private let camera: OverviewPinchCamera
    private let dragThreshold: CGFloat = 6.0

    init(
        frame: NSRect,
        displayId: CGDirectDisplayID = CGMainDisplayID(),
        palette: OverviewRenderPalette = .default
    ) {
        self.displayId = displayId
        self.palette = palette
        layerRenderer = OverviewLayerRenderer(displayId: displayId)
        camera = layerRenderer.camera
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.addSublayer(layerRenderer.root)
        configureSearchField()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Overview")
    }

    required init?(coder _: NSCoder) {
        nil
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
        let previousSelection = isInteractive ? self.selection : nil
        self.layout = layout
        isInteractive = state.isOpen && !state.isAnimating
        if !isInteractive { cancelPointerInteraction() }
        camera.updateLayout(layout, state: state, animationsEnabled: animationsEnabled)
        self.searchQuery = searchQuery
        self.selection = selection ?? selectedWindowHandle.map(OverviewSelection.window)
        if let tabPicker,
           !state.isOpen || state.isAnimating || layout.window(for: tabPicker.handle)?.isDisplayed != true
        {
            closeTabPicker()
        }
        if let hoveredWindowHandle,
           !isInteractive || layout.window(for: hoveredWindowHandle)?.matchesSearch != true
           || layout.window(for: hoveredWindowHandle)?.isDisplayed != true
        {
            closeCandidate = nil
            self.hoveredWindowHandle = nil
            closeButtonHovered = false
        }
        switch state {
        case .closed:
            cancelAnimation()
            presentationProgress = 0
        case .open:
            if layerRenderer.activeTransition != nil { cancelAnimation() }
            presentationProgress = 1
        case .opening,
             .closing:
            break
        }
        if let palette {
            self.palette = palette
        }
        layerRenderer.updateLayout(
            layout,
            state: renderState,
            update: update,
            animationsEnabled: animationsEnabled
        )
        updateSearchField()
        updateAccessibility(previousSelection: previousSelection)
        needsDisplay = true
    }

    @discardableResult
    func installAnimation(_ transition: OverviewNativeTransition, completion: OverviewAnimationCompletion) -> Bool {
        if layerRenderer.root.bounds.isEmpty { updateLayer() }
        presentationProgress = transition.target
        needsDisplay = false
        guard window != nil, transition.duration > 0 else {
            cancelAnimation()
            updateLayer()
            return false
        }
        layerRenderer.installAnimation(transition, layout: layout, state: renderState, completion: completion)
        return true
    }

    func cancelAnimation() {
        camera.reset()
        layout = layerRenderer.freezingReflow(in: layout)
        layerRenderer.cancelAnimation()
    }

    func presentProgress(_ progress: Double) {
        presentationProgress = progress
        needsDisplay = true
    }

    func updatePreview(_ frame: OverviewPreviewFrame?, for handle: WindowHandle, animated: Bool = true) {
        layerRenderer.updatePreview(frame, for: handle, animated: animated)
    }

    func clearPreviews() {
        layerRenderer.clearPreviews()
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layerRenderer.updateContentsScale(window?.backingScaleFactor ?? 1)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layerRenderer.updateContentsScale(window?.backingScaleFactor ?? 1)
    }

    func updatePalette(_ palette: OverviewRenderPalette) {
        self.palette = palette
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea!)
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func becomeFirstResponder() -> Bool {
        true
    }
}

extension OverviewView {
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHoverState(at: camera.scenePoint(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        closeCandidate = nil
        updateHoverState(at: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, !camera.isTracking else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = camera.scenePoint(at: viewPoint)
        camera.reset()
        closeCandidate = nil
        if focusSearch(at: viewPoint) { return }
        let layoutPoint = layerRenderer.layoutPoint(at: point, layout: layout)
        if let pill = layout.overflowPill(at: layoutPoint) {
            onOverflowPillPressed?(pill)
            return
        }
        if let control = layerRenderer.tabControl(at: point, layout: layout) {
            if let handle = control.steppedHandle(at: point) {
                onTabSelected?(handle)
            } else if control.frame(for: .picker).contains(point) {
                showTabPicker(control)
            }
            return
        }
        let adjustedPoint = CGPoint(x: layoutPoint.x, y: layoutPoint.y + layout.scrollOffset)
        if layout.newWorkspaceTarget?.frame.contains(adjustedPoint) == true {
            onNewWorkspace?()
            return
        }
        let hit = layerRenderer.windowHit(at: point, layout: layout)

        if let hit, hit.isCloseButton {
            closeCandidate = hit.window.handle
            return
        }

        if let window = hit?.window {
            dragCandidateHandle = window.handle
            dragStartPoint = viewPoint
            isDragging = false
            return
        }

        if let section = layout.ribbonSection(at: layoutPoint) {
            onWorkspaceSelected?(section.workspaceId)
            return
        }

        onDismiss?()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let closeCandidate {
            updateHoverState(at: point)
            if !closeButtonHovered || hoveredWindowHandle !== closeCandidate { self.closeCandidate = nil }
            return
        }
        guard let handle = dragCandidateHandle else { return }
        let distance = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)

        if !isDragging {
            guard distance >= dragThreshold else { return }
            closeTabPicker()
            layerRenderer.cancelReflow()
            isDragging = true
            onDragBegin?(handle, dragStartPoint)
        }

        onDragUpdate?(point)
    }

    override func mouseUp(with event: NSEvent) {
        if let closeCandidate {
            self.closeCandidate = nil
            let point = convert(event.locationInWindow, from: nil)
            if let hit = layerRenderer.windowHit(at: point, layout: layout),
               hit.isCloseButton, hit.window.handle === closeCandidate
            {
                onWindowClosed?(closeCandidate)
            }
            return
        }
        guard let handle = dragCandidateHandle else { return }
        let dragged = isDragging
        cancelDragState()
        if dragged {
            onDragEnd?(convert(event.locationInWindow, from: nil))
        } else {
            onWindowSelected?(handle)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !camera.isTracking else { return }
        camera.reset()
        rightDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func rightMouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let previous = rightDragPoint else { return }
        onStripPan?(layerRenderer.layoutPoint(at: point, layout: layout), point.x - previous.x)
        rightDragPoint = point
    }

    override func rightMouseUp(with event: NSEvent) {
        rightDragPoint = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard !camera.isTracking else { return }
        if let onScrollEvent {
            let point = camera.scenePoint(at: convert(event.locationInWindow, from: nil))
            onScrollEvent(OverviewScrollInput.Event(
                deltaX: event.scrollingDeltaX,
                deltaY: event.scrollingDeltaY,
                modifiers: event.modifierFlags,
                isPrecise: event.hasPreciseScrollingDeltas,
                location: layerRenderer.layoutPoint(at: point, layout: layout),
                phase: event.phase,
                momentumPhase: event.momentumPhase
            ))
        } else {
            onScroll?(OverviewScrollInput.dominantDelta(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY))
        }
    }

    override func updateLayer() {
        layerRenderer.updatePresentation(layout, state: renderState)
    }
}

extension OverviewView {
    func closeTabPicker() {
        tabPicker?.cancel()
        tabPicker = nil
    }

    @discardableResult
    func cancelPointerInteraction() -> Bool {
        let pending = dragCandidateHandle != nil || rightDragPoint != nil || closeCandidate != nil || camera.isTracking
        cancelDragState()
        closeCandidate = nil
        rightDragPoint = nil
        if camera.isTracking { camera.cancel() }
        return pending
    }

    private func cancelDragState() {
        dragCandidateHandle = nil
        isDragging = false
    }

    private func updateHoverState(at point: CGPoint?) {
        let hit = point.flatMap { layerRenderer.windowHit(at: $0, layout: layout) }
        let nextHoveredHandle = hit?.window.handle
        let nextCloseButtonHovered = hit?.isCloseButton ?? false
        guard nextHoveredHandle != hoveredWindowHandle
            || nextCloseButtonHovered != closeButtonHovered
        else { return }
        let previous = hoveredWindowHandle
        hoveredWindowHandle = nextHoveredHandle
        closeButtonHovered = nextCloseButtonHovered
        layerRenderer.updateHover(from: previous, layout: layout, state: renderState)
    }

    func magnify(_ pinch: OverviewPinch) {
        guard dragCandidateHandle == nil, closeCandidate == nil, rightDragPoint == nil, !isTabPickerOpen else { return }
        switch pinch {
        case let .began(point, magnification):
            camera.begin(at: point, magnification: magnification, in: bounds, hitTest: pinchTarget)
        case let .changed(magnification):
            camera.update(magnification: magnification, in: bounds)
        case let .ended(point, magnification):
            if let handle = camera.end(at: point, magnification: magnification, in: bounds, hitTest: pinchTarget) {
                onWindowSelected?(handle)
            }
        case .cancelled:
            camera.cancel()
        }
    }

    private func pinchTarget(at point: CGPoint) -> WindowHandle? {
        guard bounds.contains(point) else { return nil }
        let scene = camera.scenePoint(at: point)
        let layoutPoint = layerRenderer.layoutPoint(at: scene, layout: layout)
        let contentPoint = CGPoint(x: layoutPoint.x, y: layoutPoint.y + layout.scrollOffset)
        guard layout.newWorkspaceTarget?.frame.contains(contentPoint) != true,
              !layout.searchBarFrame.contains(point),
              layerRenderer.tabControl(at: scene, layout: layout) == nil,
              layout.overflowPill(at: layoutPoint) == nil,
              let hit = layerRenderer.windowHit(at: scene, layout: layout), !hit.isCloseButton
        else { return nil }
        return hit.window.handle
    }

    private func showTabPicker(_ control: OverviewTabControl) {
        let members = layout.tabMembers(for: control.handle)
        guard members.count > 1 else { return }
        let picker = OverviewTabPicker(handle: control.handle, members: members) { [weak self] handle in
            guard let self,
                  self.layout.tabMembers(for: control.handle).contains(where: { $0.handle == handle }) else { return }
            self.onTabSelected?(handle)
        }
        tabPicker = picker
        defer { if tabPicker === picker { tabPicker = nil } }
        picker.menu.popUp(
            positioning: nil,
            at: CGPoint(x: control.frame.minX, y: control.frame.minY),
            in: self
        )
    }

    private var renderState: OverviewRenderState {
        OverviewRenderState(
            searchQuery: searchQuery,
            selectedWindowHandle: selectedWindowHandle,
            hoveredWindowHandle: hoveredWindowHandle,
            closeButtonHovered: closeButtonHovered,
            progress: presentationProgress,
            bounds: bounds,
            palette: palette,
            selection: selection
        )
    }
}

final class OverviewAccessibilityElement: NSAccessibilityElement {
    private weak var view: OverviewView?
    let target: OverviewSelection

    private let readLabel: () -> String?
    private let readSelection: () -> Bool
    private let readFrame: () -> NSRect
    private let press: () -> Bool

    @MainActor
    init(view: OverviewView, target: OverviewSelection) {
        self.view = view
        self.target = target
        readLabel = { [weak view] in
            guard let view, view.isInteractive else { return nil }
            return view.label(for: target)
        }
        readSelection = { [weak view] in view?.selection == target }
        readFrame = { [weak view] in view?.screenFrame(for: target) ?? .zero }
        press = { [weak view] in
            guard let view, view.isInteractive, view.label(for: target) != nil else { return false }
            switch target {
            case let .window(handle): view.onWindowSelected?(handle)
            case let .workspace(id): view.onWorkspaceSelected?(id)
            case .newWorkspace: view.onNewWorkspace?()
            }
            return true
        }
        super.init()
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .button
    }

    override func accessibilityParent() -> Any? {
        view
    }

    override func accessibilityLabel() -> String? {
        readLabel()
    }

    override func isAccessibilitySelected() -> Bool {
        readSelection()
    }

    override func isAccessibilityEnabled() -> Bool {
        readLabel() != nil
    }

    override func accessibilityFrame() -> NSRect {
        readFrame()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
    }
}

extension OverviewView {
    fileprivate func screenFrame(for target: OverviewSelection) -> NSRect {
        guard let window else { return .zero }
        let renderer = layerRenderer
        let frame: CGRect
        if let handle = target.windowHandle, let card = renderer.windowLayers[handle] {
            frame = card.root.convert(card.root.bounds, to: renderer.root)
        } else if case let .workspace(id) = target,
                  let section = layout.workspaceSections.first(where: { $0.workspaceId == id })
        {
            frame = renderer.content.convert(
                section.isEmpty ? section.visibleFrame : section.labelFrame,
                to: renderer.root
            )
        } else if let rect = target.frame(in: layout) {
            frame = renderer.content.convert(rect, to: renderer.root)
        } else {
            return .zero
        }
        return window.convertToScreen(convert(frame, to: nil))
    }

    fileprivate func label(for target: OverviewSelection) -> String? {
        switch target {
        case let .window(handle):
            guard let item = layout.window(for: handle), item.isDisplayed, item.matchesSearch,
                  let section = layout.workspaceSections.first(where: { $0.workspaceId == item.workspaceId }),
                  let index = section.windows.firstIndex(where: { $0.handle === handle }) else { return nil }
            let title = item.title.isEmpty ? "Untitled" : item.title
            return "\(item.appName), \(title), workspace \(section.name), window \(index + 1) of \(section.windows.count)"
        case let .workspace(id):
            guard let section = layout.workspaceSections.first(where: { $0.workspaceId == id }) else { return nil }
            return section.isActive ? "Workspace \(section.name), current" : "Workspace \(section.name)"
        case let .newWorkspace(id):
            return layout.newWorkspaceTarget?.monitorId == id ? "New workspace" : nil
        }
    }

    func accessibilityCard(for target: OverviewSelection) -> OverviewAccessibilityElement {
        if let card = accessibilityCards[target] { return card }
        let card = OverviewAccessibilityElement(view: self, target: target)
        accessibilityCards[target] = card
        return card
    }

    func updateAccessibility(previousSelection: OverviewSelection?) {
        guard isInteractive else {
            accessibilityCards.removeAll()
            return
        }
        if !accessibilityCards.isEmpty {
            accessibilityCards = accessibilityCards.filter { target, _ in
                if let handle = target.windowHandle { return layout.window(for: handle) != nil }
                return label(for: target) != nil
            }
        }
        guard previousSelection != selection, window?.isVisible == true else { return }
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        guard let selection, let name = label(for: selection) else { return }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: name, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }

    override func accessibilityChildren() -> [Any]? {
        guard isInteractive else { return [] }
        var children: [Any] = []
        if !searchField.isHidden { children.append(searchField) }
        if !clearButton.isHidden { children.append(clearButton) }
        for section in layout.workspaceSections {
            children.append(accessibilityCard(for: .workspace(section.workspaceId)))
            for item in section.windows where item.isDisplayed && item.matchesSearch {
                children.append(accessibilityCard(for: .window(item.handle)))
            }
        }
        if let target = layout.newWorkspaceTarget {
            children.append(accessibilityCard(for: .newWorkspace(target.monitorId)))
        }
        return children
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        guard isInteractive, let selection, label(for: selection) != nil else { return [] }
        return [accessibilityCard(for: selection)]
    }
}

extension OverviewView: NSTextFieldDelegate {
    func configureSearchField() {
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.usesSingleLineMode = true
        searchField.lineBreakMode = .byClipping
        searchField.appearance = NSAppearance(named: .darkAqua)
        searchField.textColor = .white
        searchField.placeholderString = OverviewLayerRenderer.searchPlaceholder
        searchField.setAccessibilityLabel("Search windows")
        searchField.setAccessibilitySubrole(.searchField)
        searchField.delegate = self
        searchField.isHidden = true
        addSubview(searchField)
        clearButton.isBordered = false
        clearButton.title = ""
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear search")
        clearButton.imagePosition = .imageOnly
        clearButton.contentTintColor = .white
        clearButton.target = self
        clearButton.action = #selector(clearSearch)
        clearButton.isHidden = true
        addSubview(clearButton)
    }

    func updateSearchField() {
        // The layer carries the text during the opening and closing transitions.
        let text = layerRenderer.searchText
        let visible = isInteractive && text.frame.width > 0
        OverviewRenderer.withoutAnimation {
            text.isHidden = visible
            layerRenderer.searchClear.opacity = visible ? 0 : 1
        }
        searchField.isHidden = !visible
        clearButton.isHidden = !visible || layerRenderer.searchClear.isHidden
        clearButton.frame = layout.searchClearFrame
        guard visible else { return }
        if searchField.font?.pointSize != text.fontSize {
            searchField.font = .systemFont(ofSize: text.fontSize)
        }
        let height = searchField.intrinsicContentSize.height
        let frame = CGRect(
            x: layout.searchBarFrame.minX + text.frame.minX - 2,
            y: layout.searchBarFrame.midY - height / 2,
            width: text.frame.width + 4, height: height
        )
        if searchField.frame != frame { searchField.frame = frame }
        if editor?.hasMarkedText() != true, searchField.stringValue != searchQuery {
            searchField.stringValue = searchQuery
        }
        searchField.setAccessibilityHelp(layout.searchFeedback(query: searchQuery))
    }

    func focusSearch(at point: CGPoint) -> Bool {
        guard layout.searchBarFrame.contains(point) else { return false }
        if !clearButton.isHidden, clearButton.frame.contains(point) { clearSearch() }
        window?.makeFirstResponder(searchField)
        return true
    }

    @objc func clearSearch() {
        editor?.unmarkText()
        searchField.stringValue = ""
        onSearchChanged?("")
    }

    func controlTextDidChange(_ notification: Notification) {
        guard isInteractive, editor?.hasMarkedText() != true, searchQuery != searchField.stringValue else { return }
        onSearchChanged?(searchField.stringValue)
    }

    private var editor: NSTextView? {
        searchField.currentEditor() as? NSTextView
    }

    func handleSearchKey(_ event: NSEvent, action: OverviewInputHandler.KeyAction) -> Bool {
        guard !searchField.isHidden else { return false }
        if let editor, editor.hasMarkedText() {
            // The input method owns Return, Escape and arrows until composition ends.
            editor.keyDown(with: event)
            return true
        }
        switch action {
        case .editSearch:
            break
        case .consume:
            if event.isARepeat, [kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
                return true
            }
        case .navigate(.left),
             .navigate(.right):
            guard editor != nil else { return false }
        default:
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let paste = modifiers == .command && key == "v"
        if editor == nil {
            guard action == .editSearch || paste, window?.makeFirstResponder(searchField) == true else { return false }
            editor?.moveToEndOfLine(nil)
        }
        guard let editor else { return false }
        if modifiers.contains(.command) {
            switch key {
            case "a": editor.selectAll(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "x": editor.cut(nil)
            case "z":
                if modifiers.contains(.shift) { editor.undoManager?.redo() }
                else { editor.undoManager?.undo() }
            default:
                guard [kVK_LeftArrow, kVK_RightArrow, kVK_Delete].contains(Int(event.keyCode)) else { return false }
                editor.keyDown(with: event)
            }
        } else {
            editor.keyDown(with: event)
        }
        return true
    }
}

struct OverviewRibbonAxis {
    let orientation: Monitor.Orientation

    init(_ orientation: Monitor.Orientation) {
        self.orientation = orientation
    }

    func minimum(_ frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.minX : frame.minY
    }

    func maximum(_ frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.maxX : frame.maxY
    }

    func span(_ frame: CGRect) -> CGFloat {
        orientation == .horizontal ? frame.width : frame.height
    }

    func offset(_ frame: CGRect, by delta: CGFloat) -> CGRect {
        frame.offsetBy(dx: orientation == .horizontal ? delta : 0, dy: orientation == .vertical ? delta : 0)
    }

    func frame(start: CGFloat, span: CGFloat, across bounds: CGRect) -> CGRect {
        orientation == .horizontal
            ? CGRect(x: start, y: bounds.minY, width: span, height: bounds.height)
            : CGRect(x: bounds.minX, y: start, width: bounds.width, height: span)
    }
}

struct OverviewTabControl {
    enum Style: Equatable {
        case segmented
        case pickerOnly
    }

    enum Segment: CaseIterable {
        case previous
        case picker
        case next
    }

    let handle: WindowHandle
    let previousHandle: WindowHandle?
    let nextHandle: WindowHandle?
    let frame: CGRect
    let positionLabel: String
    var style: Style = .segmented

    func frame(for segment: Segment) -> CGRect {
        if style == .pickerOnly {
            return segment == .picker ? frame : .null
        }
        let buttonWidth: CGFloat = 24
        switch segment {
        case .previous:
            return CGRect(x: frame.minX, y: frame.minY, width: buttonWidth, height: frame.height)
        case .picker:
            return frame.insetBy(dx: buttonWidth, dy: 0)
        case .next:
            return CGRect(x: frame.maxX - buttonWidth, y: frame.minY, width: buttonWidth, height: frame.height)
        }
    }

    func label(for segment: Segment) -> String {
        switch segment {
        case .previous: "‹"
        case .picker: positionLabel
        case .next: "›"
        }
    }

    func steppedHandle(at point: CGPoint) -> WindowHandle? {
        if frame(for: .previous).contains(point) { return previousHandle }
        if frame(for: .next).contains(point) { return nextHandle }
        return nil
    }

    func isEnabled(_ segment: Segment) -> Bool {
        if style == .pickerOnly { return segment == .picker }
        return switch segment {
        case .previous: previousHandle != nil
        case .picker: true
        case .next: nextHandle != nil
        }
    }
}

extension OverviewLayout {
    func backgroundFrame(for section: OverviewWorkspaceSection) -> CGRect {
        guard !section.visibleFrame.isEmpty, !section.ribbonFrame.isEmpty else { return section.visibleFrame }
        var bounds = section.visibleFrame
        for column in niriColumnsByWorkspace[section.workspaceId] ?? [] {
            bounds = bounds.union(column.frame)
        }
        for window in section.windows where window.isTiled {
            bounds = bounds.union(window.overviewFrame)
        }
        return CGRect(
            x: bounds.minX,
            y: section.visibleFrame.minY,
            width: bounds.width,
            height: section.visibleFrame.height
        )
    }

    func overflowPills(for section: OverviewWorkspaceSection) -> [OverviewOverflowPill] {
        guard !section.ribbonFrame.isEmpty else { return [] }
        let height = OverviewLayoutMetrics.overflowPillHeight * OverviewLayoutCalculator.clampedScale(scale)
        let width = OverviewLayoutMetrics.overflowPillWidth * OverviewLayoutCalculator.clampedScale(scale)
        return [
            (OverviewOverflowPill.Edge.leading, section.hiddenColumnsBefore),
            (.trailing, section.hiddenColumnsAfter)
        ]
        .compactMap { edge, count in
            guard count > 0 else { return nil }
            let frame: CGRect
            if section.orientation == .horizontal {
                frame = CGRect(
                    x: edge == .leading ? section.ribbonFrame.minX : section.ribbonFrame.maxX - width,
                    y: section.ribbonFrame.midY - height / 2,
                    width: width,
                    height: height
                )
            } else {
                frame = CGRect(
                    x: section.ribbonFrame.midX - width / 2,
                    y: edge == .leading ? section.ribbonFrame.minY : section.ribbonFrame.maxY - height,
                    width: width,
                    height: height
                )
            }
            return OverviewOverflowPill(
                workspaceId: section.workspaceId,
                edge: edge,
                count: count,
                frame: frame,
                orientation: section.orientation
            )
        }
    }

    func overflowPill(at point: CGPoint) -> OverviewOverflowPill? {
        let adjustedPoint = CGPoint(x: point.x, y: point.y + scrollOffset)
        return workspaceSections.lazy.flatMap { overflowPills(for: $0) }
            .first { $0.frame.contains(adjustedPoint) }
    }

    func tabControls(for section: OverviewWorkspaceSection) -> [OverviewTabControl] {
        return tabbedWindowGroups(in: section.workspaceId).compactMap { group in
            let members = group.filter { window(for: $0)?.matchesSearch == true }
            guard members.count > 1,
                  let activeIndex = members.firstIndex(where: { window(for: $0)?.isDisplayed == true }),
                  let active = window(for: members[activeIndex])
            else { return nil }
            let bounds = active.overviewFrame.intersection(section.ribbonFrame)
            guard bounds.width >= 100, bounds.height >= 60 else { return nil }
            let frame = CGRect(
                x: bounds.minX + 8, y: bounds.minY + 36,
                width: min(112, bounds.width - 16), height: 22
            )
            let label = "\(activeIndex + 1) / \(members.count)"
            let style: OverviewTabControl.Style = .segmented
            return OverviewTabControl(
                handle: active.handle,
                previousHandle: activeIndex > 0 ? members[activeIndex - 1] : nil,
                nextHandle: activeIndex + 1 < members.count ? members[activeIndex + 1] : nil,
                frame: frame, positionLabel: label, style: style
            )
        }
    }

    func tabControl(at point: CGPoint) -> OverviewTabControl? {
        let adjusted = CGPoint(x: point.x, y: point.y + scrollOffset)
        return workspaceSections.lazy.flatMap { tabControls(for: $0) }.first { $0.frame.contains(adjusted) }
    }

    func tabMembers(for handle: WindowHandle) -> [OverviewWindowItem] {
        guard let window = window(for: handle),
              let group = tabGroup(containing: handle, in: window.workspaceId) else { return [] }
        return group.compactMap { self.window(for: $0) }.filter(\.matchesSearch)
    }

    var searchResultCount: Int {
        workspaceSections.reduce(0) { count, section in
            count + section.windows.lazy.filter(\.matchesSearch).count
        }
    }

    var searchClearFrame: CGRect {
        let width = min(36, searchBarFrame.width)
        return CGRect(
            x: searchBarFrame.maxX - width,
            y: searchBarFrame.minY,
            width: width,
            height: searchBarFrame.height
        )
    }

    func searchFeedback(query: String) -> String {
        let count = searchResultCount
        if query.isEmpty {
            return count == 1 ? "1 window" : "\(count) windows"
        }
        if count == 0 { return "No matching windows" }
        return count == 1 ? "1 result" : "\(count) results"
    }
}

struct OverviewSearchFilter {
    static func firstMatchingWindow(in layout: OverviewLayout) -> OverviewWindowItem? {
        for section in layout.workspaceSections {
            for window in section.windows where window.matchesSearch && window.isDisplayed {
                return window
            }
        }
        return nil
    }
}

@MainActor
final class OverviewTabPicker: NSObject {
    let handle: WindowHandle
    let menu = NSMenu()
    private let select: (WindowHandle) -> Void

    init(handle: WindowHandle, members: [OverviewWindowItem], select: @escaping (WindowHandle) -> Void) {
        self.handle = handle
        self.select = select
        super.init()
        menu.autoenablesItems = false
        for member in members {
            let item = NSMenuItem(
                title: member.title.isEmpty ? member.appName : member.title,
                action: #selector(selectItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = member.handle
            item.state = member.handle == handle ? .on : .off
            if let icon = member.appIcon { item.image = NSImage(cgImage: icon, size: NSSize(width: 16, height: 16)) }
            menu.addItem(item)
        }
    }

    @objc private func selectItem(_ sender: NSMenuItem) {
        guard let handle = sender.representedObject as? WindowHandle else { return }
        select(handle)
    }

    func cancel() {
        menu.cancelTracking()
    }
}
