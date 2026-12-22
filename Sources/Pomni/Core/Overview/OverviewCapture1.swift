// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import IOSurface
import QuartzCore
import ScreenCaptureKit
import Synchronization

final class OverviewPreviewFrame: @unchecked Sendable {
    private let pixelBuffer: CVPixelBuffer
    let surface: IOSurface
    let pixelSize: CGSize
    let contentsRect: CGRect

    init?(pixelBuffer: CVPixelBuffer, contentRect: CGRect? = nil, scaleFactor: CGFloat = 1) {
        guard let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return nil }
        let width = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let height = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        guard width > 0, height > 0, scaleFactor.isFinite, scaleFactor > 0 else { return nil }
        pixelSize = CGSize(width: width, height: height)
        if let contentRect {
            let normalized = CGRect(
                x: contentRect.minX * scaleFactor / width,
                y: contentRect.minY * scaleFactor / height,
                width: contentRect.width * scaleFactor / width,
                height: contentRect.height * scaleFactor / height
            ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !normalized.isNull, !normalized.isEmpty else { return nil }
            contentsRect = normalized
        } else {
            contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        self.surface = surface
        self.pixelBuffer = pixelBuffer
        self.surface.incrementUseCount()
    }

    deinit {
        surface.decrementUseCount()
    }
}

extension OverviewPreviewFrame {
    var layerContentsRect: CGRect {
        CGRect(
            x: contentsRect.minX, y: 1 - contentsRect.maxY,
            width: contentsRect.width, height: contentsRect.height
        )
    }

    func covers(_ request: OverviewPreviewRequest) -> Bool {
        CGFloat(surface.width) * contentsRect.width + 1 >= CGFloat(request.pixelWidth)
            && CGFloat(surface.height) * contentsRect.height + 1 >= CGFloat(request.pixelHeight)
    }
}

final class OverviewPreviewStream: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private struct State {
        var active = true
        var scheduled = false
        var pending: OverviewPreviewFrame?
    }

    private let state = Mutex(State())
    private let onReady: @Sendable () -> Void
    private let onFailure: @Sendable () -> Void

    init(onReady: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.onReady = onReady
        self.onFailure = onFailure
    }

    func offer(_ frame: OverviewPreviewFrame) {
        let schedule = state.withLock { value in
            guard value.active else { return false }
            value.pending = frame
            guard !value.scheduled else { return false }
            value.scheduled = true
            return true
        }
        if schedule { onReady() }
    }

    func take() -> OverviewPreviewFrame? {
        state.withLock { value in
            let frame = value.pending
            value.pending = nil
            value.scheduled = false
            return frame
        }
    }

    func invalidate() {
        state.withLock { value in
            value.active = false
            value.pending = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
              as? [[SCStreamFrameInfo: Any]],
              let metadata = attachments.first,
              let status = metadata[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pixelBuffer = sampleBuffer.imageBuffer
        else { return }
        let contentRect: CGRect?
        if let dictionary = metadata[.contentRect] as? [String: Any] {
            contentRect = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        } else {
            contentRect = metadata[.contentRect] as? CGRect
        }
        let scaleFactor = (metadata[.scaleFactor] as? NSNumber)?.doubleValue ?? 1
        guard let frame = OverviewPreviewFrame(
            pixelBuffer: pixelBuffer,
            contentRect: contentRect,
            scaleFactor: scaleFactor
        ) else { return }
        offer(frame)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        invalidate()
        onFailure()
    }
}

@MainActor
protocol OverviewPreviewStreamControl: AnyObject {
    func start() async throws
    func stop()
}

@MainActor
final class OverviewNativePreviewStream: OverviewPreviewStreamControl {
    private let stream: SCStream

    convenience init(window: SCWindow, request: OverviewPreviewRequest, output: OverviewPreviewStream) throws {
        try self.init(window: window, pixelWidth: request.pixelWidth, pixelHeight: request.pixelHeight, output: output)
    }

    init(window: SCWindow, pixelWidth: Int, pixelHeight: Int, output: OverviewPreviewStream) throws {
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.captureDynamicRange = .SDR
        config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        config.queueDepth = 3
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
        config.scalesToFit = true
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = true
        stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window),
            configuration: config,
            delegate: output
        )
        try stream.addStreamOutput(
            output,
            type: .screen,
            sampleHandlerQueue: DispatchQueue(label: "app.pomni.overview.preview")
        )
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stream.startCapture { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func stop() {
        stream.stopCapture { [self] error in
            withExtendedLifetime(self) {}
            if let error, (error as? SCStreamError)?.code != .attemptToStopStreamState {
            }
        }
    }
}

@MainActor
final class OverviewThumbnailCapture {
    typealias StreamFactory = @MainActor (OverviewPreviewRequest, OverviewPreviewStream) async throws
        -> any OverviewPreviewStreamControl

    static let concurrentStartsLimit = 4

    private enum Status {
        case queued, starting, running, completed, failed
    }

    private final class Source {
        let id: UInt64
        let generation: UInt64
        let request: OverviewPreviewRequest
        var stopsAfterFirstFrame = false
        let requestedAt = CACurrentMediaTime()
        var status = Status.queued
        var published = false
        var lastRequestedUse: UInt64 = 0
        var output: OverviewPreviewStream?
        var control: (any OverviewPreviewStreamControl)?
        var firstFrameReservation: PreviewCaptureCoordinator.Reservation?

        init(id: UInt64, generation: UInt64, request: OverviewPreviewRequest) {
            self.id = id
            self.generation = generation
            self.request = request
        }
    }

    struct CachedPreview {
        let frame: OverviewPreviewFrame
        let token: WindowToken
        var lastRequestedUse: UInt64
        let capturedAt: UInt64
    }

    private static let startTimeout: Duration = .seconds(3)

    enum PreviewConsumer: Equatable, Sendable {
        case overview
        case workspaceSwipe
        case workspaceBarHover
    }

    private let consumer: PreviewConsumer
    let coordinator: PreviewCaptureCoordinator
    let adoptsProvisionalPreviews: Bool
    private let hasCaptureAccess: @MainActor () -> Bool
    private let streamFactory: StreamFactory?
    private let sleep: @MainActor (Duration) async throws -> Void
    private var generation: UInt64 = 1
    private var nextSourceId: UInt64 = 0
    private var sources: [ObjectIdentifier: Source] = [:]
    private var sourceOrder: [ObjectIdentifier] = []
    private var starts: [UInt64: Task<Void, Never>] = [:]
    var previewCache: [WindowHandle: CachedPreview] = [:]
    let maximumRetainedBytes: Int
    private var stopsAfterFirstFrame = false
    private(set) var isPresenting = false
    var onPreview: @MainActor (WindowHandle, OverviewPreviewFrame?) -> Void = { _, _ in }
    var onReadinessChange: @MainActor () -> Void = {}
    var onCaptureStarted: @MainActor () -> Void = {}

    init(
        coordinator: PreviewCaptureCoordinator = .shared,
        consumer: PreviewConsumer = .overview,
        hasCaptureAccess: @escaping @MainActor () -> Bool = { ScreenCapturePermissionMonitor.shared.isGranted },
        adoptsProvisionalPreviews: Bool = true,
        maximumRetainedBytes: Int = 128 * 1_024 * 1_024,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        streamFactory: StreamFactory? = nil
    ) {
        self.consumer = consumer
        self.coordinator = coordinator
        self.adoptsProvisionalPreviews = adoptsProvisionalPreviews
        self.hasCaptureAccess = hasCaptureAccess
        self.maximumRetainedBytes = max(0, maximumRetainedBytes)
        self.streamFactory = streamFactory
        self.sleep = sleep
        coordinator.register(self)
    }

    isolated deinit {
        coordinator.retireCapture(swiping: usesStrictCoverage)
    }

    var hasPendingFirstFrames: Bool {
        sources.values.contains { !$0.published && $0.status != .failed && $0.status != .completed }
    }

    var cachedByteCount: Int {
        previewCache.values.reduce(0) { $0 + $1.frame.surface.allocationSize }
    }

    var usesStrictCoverage: Bool {
        consumer == .workspaceSwipe
    }

    func reconcile(
        represented: Set<WindowHandle>,
        visible: [OverviewPreviewRequest],
        prioritizing selectedHandle: WindowHandle? = nil,
        retainingUnrepresentedPreviews: Bool = false,
        firstFrameOnly: Bool = false,
        firstFrameHandles: Set<WindowHandle> = []
    ) {
        isPresenting = true
        stopsAfterFirstFrame = firstFrameOnly
        for handle in Array(previewCache.keys)
            where (!retainingUnrepresentedPreviews && !represented.contains(handle))
            || previewCache[handle]?.token != handle.token
        {
            removeCachedPreview(for: handle)
            onPreview(handle, nil)
        }
        var requests = OverviewThumbnailSizing.collectRequests(
            represented: represented, visible: visible, selectedHandle: selectedHandle, sourceOrder: &sourceOrder
        )
        if usesStrictCoverage { discardInsufficientPreviews(for: requests.values) }
        adoptSharedPreviews(for: &requests) { firstFrameOnly || firstFrameHandles.contains($0) }
        retireStaleSources(for: requests, firstFrameOnly: firstFrameOnly, firstFrameHandles: firstFrameHandles)
        guard !requests.isEmpty, hasCaptureAccess() else {
            for source in sources.values { retire(source) }
            sources.removeAll()
            onReadinessChange()
            return
        }
        var added = false
        for key in sourceOrder {
            guard sources[key] == nil, let request = requests[key] else { continue }
            nextSourceId &+= 1
            let source = Source(id: nextSourceId, generation: generation, request: request)
            source.stopsAfterFirstFrame = firstFrameOnly || firstFrameHandles.contains(request.handle)
            sources[key] = source
            added = true
        }
        for key in sourceOrder.reversed() {
            guard let source = sources[key] else { continue }
            let use = coordinator.nextUse()
            source.lastRequestedUse = use
            previewCache[source.request.handle]?.lastRequestedUse = use
            completeFirstFrame(source)
        }
        if added { onCaptureStarted() }
        startQueuedSources()
        onReadinessChange()
    }

    private func retireStaleSources(
        for requests: [ObjectIdentifier: OverviewPreviewRequest],
        firstFrameOnly: Bool,
        firstFrameHandles: Set<WindowHandle>
    ) {
        for (key, source) in sources {
            let request = requests[key]
            let live = request.map { !firstFrameOnly && !firstFrameHandles.contains($0.handle) } ?? false
            guard let request, request.token == source.request.token, !(live && source.status == .completed),
                  !usesStrictCoverage || request == source.request && source.status != .failed
            else {
                retire(source)
                sources.removeValue(forKey: key)
                continue
            }
            if usesStrictCoverage || firstFrameOnly || live { source.stopsAfterFirstFrame = !live }
        }
    }

    func remove(handle: WindowHandle) {
        let key = ObjectIdentifier(handle)
        let source = sources.removeValue(forKey: key)
        if let source { retire(source) }
        sourceOrder.removeAll { $0 == key }
        removeCachedPreview(for: handle)
        onPreview(handle, nil)
        if usesStrictCoverage, let source, source.status == .running, source.stopsAfterFirstFrame, !source.published {
            startQueuedSources()
        }
        onReadinessChange()
    }

    func clear() {
        generation &+= 1
        isPresenting = false
        for source in sources.values { retire(source) }
        sources.removeAll()
        sourceOrder.removeAll()
        coordinator.trimRetainedPreviews()
    }

    private func retire(_ source: Source) {
        source.firstFrameReservation = nil
        source.output?.invalidate()
        if starts[source.id] != nil {
            starts[source.id]?.cancel()
        } else {
            source.control?.stop()
            source.control = nil
        }
    }
}

extension OverviewThumbnailCapture {
    private func startQueuedSources() {
        var occupied = starts.count
        if usesStrictCoverage {
            for source in sources.values
                where source.status == .running && source.stopsAfterFirstFrame && !source.published
            {
                occupied += 1
            }
        }
        for key in sourceOrder {
            guard occupied < Self.concurrentStartsLimit else { return }
            guard let source = sources[key], source.status == .queued else { continue }
            if usesStrictCoverage, !reserveFirstFrame(for: source) {
                source.status = .failed
                continue
            }
            guard isCurrent(source) else { continue }
            occupied += 1
            source.status = .starting
            start(source, key: key)
        }
    }

    private func reserveFirstFrame(for source: Source) -> Bool {
        guard !source.stopsAfterFirstFrame || !coordinator.isUnderMemoryPressure else { return false }
        let request = source.request
        let (pixels, tooManyPixels) = request.pixelWidth.multipliedReportingOverflow(by: request.pixelHeight)
        let (bytes, tooManyBytes) = pixels.multipliedReportingOverflow(by: MemoryLayout<UInt32>.stride)
        guard !tooManyPixels, !tooManyBytes,
              let reservation = coordinator.reserve(
                  bytes: bytes, prioritizingPresentation: !source.stopsAfterFirstFrame
              )
        else { return false }
        source.firstFrameReservation = reservation
        return true
    }

    func suspendSpeculativeSources() {
        guard usesStrictCoverage else { return }
        for (key, source) in sources where source.stopsAfterFirstFrame {
            retire(source)
            sources.removeValue(forKey: key)
        }
        onReadinessChange()
    }

    private func start(_ source: Source, key: ObjectIdentifier) {
        let sourceId = source.id
        let output = OverviewPreviewStream(
            onReady: { [weak self] in
                Task { @MainActor [weak self] in self?.publish(key: key, sourceId: sourceId) }
            },
            onFailure: { [weak self] in
                Task { @MainActor [weak self] in self?.streamFailed(key: key, sourceId: sourceId) }
            }
        )
        source.output = output
        starts[source.id] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let control = try await makeControl(request: source.request, output: output)
                try Task.checkCancellation()
                source.control = control
                try await control.start()
                guard starts[sourceId] != nil else {
                    control.stop()
                    return
                }
                finishStarting(source, failed: false)
            } catch {
                guard starts[sourceId] != nil else { return }
                if !(error is CancellationError) {
                    ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error)
                }
                finishStarting(source, failed: true)
            }
        }
        Task { @MainActor [weak self, sleep] in
            do {
                try await sleep(Self.startTimeout)
            } catch {
                return
            }
            self?.expireStart(of: source, key: key)
        }
    }

    private func expireStart(of source: Source, key: ObjectIdentifier) {
        let start = starts[source.id]
        if start == nil {
            guard usesStrictCoverage, source.stopsAfterFirstFrame, !source.published,
                  source.status == .running, isCurrent(source)
            else { return }
        }
        start?.cancel()
        finishStarting(source, failed: true)
        if sources[key] === source { sources.removeValue(forKey: key) }
    }

    private func finishStarting(_ source: Source, failed: Bool) {
        starts.removeValue(forKey: source.id)
        if isCurrent(source), !failed, source.status != .failed, source.status != .completed {
            source.status = .running
        } else {
            source.firstFrameReservation = nil
            source.output?.invalidate()
            source.control?.stop()
            source.control = nil
            if source.status != .completed { source.status = .failed }
        }
        startQueuedSources()
        if isCurrent(source) { onReadinessChange() }
    }

    private func isCurrent(_ source: Source) -> Bool {
        source.generation == generation && sources[ObjectIdentifier(source.request.handle)] === source &&
            source.request.handle.token == source.request.token
    }

    private func publish(key: ObjectIdentifier, sourceId: UInt64) {
        guard let source = sources[key], source.id == sourceId,
              isCurrent(source), source.status != .failed,
              let frame = source.output?.take()
        else { return }
        if usesStrictCoverage {
            guard frame.covers(source.request) else {
                finishRefusedFirstFrame(source)
                return
            }
            source.firstFrameReservation = nil
        }
        if usesStrictCoverage || coordinator.enforcesBudget {
            guard coordinator.admitPreview(
                frame, replacing: source.request.handle, in: self,
                prioritizingPresentation: !source.stopsAfterFirstFrame
            ) else {
                finishRefusedFirstFrame(source)
                return
            }
        } else {
            coordinator.invalidateBudgetEstimate()
        }
        previewCache[source.request.handle] = CachedPreview(
            frame: frame,
            token: source.request.token,
            lastRequestedUse: source.lastRequestedUse,
            capturedAt: coordinator.nextUse()
        )
        if !source.published {
            source.published = true
        }
        onPreview(source.request.handle, frame)
        completeFirstFrame(source)
        if usesStrictCoverage, source.status == .completed { startQueuedSources() }
        onReadinessChange()
    }

    private func finishRefusedFirstFrame(_ source: Source) {
        guard source.stopsAfterFirstFrame, !source.published else { return }
        retire(source)
        source.status = .failed
        startQueuedSources()
        onReadinessChange()
    }

    private func completeFirstFrame(_ source: Source) {
        guard source.stopsAfterFirstFrame, source.published, source.status != .completed else { return }
        retire(source)
        source.status = .completed
    }

    private func streamFailed(key: ObjectIdentifier, sourceId: UInt64) {
        guard let source = sources[key], source.id == sourceId, isCurrent(source) else { return }
        source.firstFrameReservation = nil
        source.output?.invalidate()
        source.status = .failed
        if source.stopsAfterFirstFrame { source.control?.stop() }
        source.control = nil
        if usesStrictCoverage { startQueuedSources() }
        onReadinessChange()
    }

    private func makeControl(
        request: OverviewPreviewRequest,
        output: OverviewPreviewStream
    ) async throws -> any OverviewPreviewStreamControl {
        if let streamFactory { return try await streamFactory(request, output) }
        let discovery = await coordinator.window(for: request.token)
        try Task.checkCancellation()
        guard let window = discovery.window, request.token == request.handle.token else {
            throw CancellationError()
        }
        return try OverviewNativePreviewStream(window: window, request: request, output: output)
    }

    func notePreviewUse(_ handle: WindowHandle, use: UInt64) {
        sources[ObjectIdentifier(handle)]?.lastRequestedUse = use
    }

    func remove(token: WindowToken) {
        let handles = Set(previewCache.compactMap { handle, cached in
            cached.token == token || handle.token == token ? handle : nil
        }).union(sources.values.compactMap { source in
            source.request.token == token || source.request.handle.token == token ? source.request.handle : nil
        })
        for handle in handles { remove(handle: handle) }
    }
}

extension OverviewThumbnailCapture {
    var pinsAllRetainedPreviews: Bool {
        isPresenting && !usesStrictCoverage
    }

    var budgetUsage: PreviewCaptureCoordinator.BudgetUsage {
        coordinator.budgetUsage
    }

    func reserveSnapshot(bytes: Int) -> PreviewCaptureCoordinator.Reservation? {
        coordinator.reserve(bytes: bytes, prioritizingPresentation: true)
    }

    func pinPresentation(_ frames: [OverviewPreviewFrame]) -> PreviewCaptureCoordinator.Presentation? {
        coordinator.pinPresentation(frames)
    }

    func preview(for handle: WindowHandle) -> OverviewPreviewFrame? {
        guard let cached = previewCache[handle], cached.token == handle.token else {
            return adoptsProvisionalPreviews ? adoptSharedPreview(for: handle, satisfying: nil) : nil
        }
        return touch(cached, for: handle)
    }

    func preview(satisfying request: OverviewPreviewRequest) -> OverviewPreviewFrame? {
        guard request.token == request.handle.token else { return nil }
        if let cached = previewCache[request.handle], cached.token == request.token, cached.frame.covers(request) {
            return touch(cached, for: request.handle)
        }
        return adoptSharedPreview(for: request.handle, satisfying: request)
    }

    func discardInsufficientPreviews(for requests: some Sequence<OverviewPreviewRequest>) {
        for request in requests {
            guard request.token == request.handle.token, let cached = previewCache[request.handle],
                  cached.token != request.token || !cached.frame.covers(request)
            else { continue }
            removeCachedPreview(for: request.handle)
        }
    }

    private func touch(_ cached: CachedPreview, for handle: WindowHandle) -> OverviewPreviewFrame {
        let use = coordinator.nextUse()
        previewCache[handle]?.lastRequestedUse = use
        notePreviewUse(handle, use: use)
        return cached.frame
    }

    func forEachRetainedPreview(_ body: (WindowHandle, OverviewPreviewFrame, UInt64) -> Void) {
        for (handle, cached) in previewCache {
            body(handle, cached.frame, cached.lastRequestedUse)
        }
    }

    func retainedPreview(matching token: WindowToken) -> PreviewCaptureCoordinator.SharedPreview? {
        previewCache.first { $0.key.token == token && $0.value.token == token }.map {
            PreviewCaptureCoordinator.SharedPreview(frame: $0.value.frame, capturedAt: $0.value.capturedAt)
        }
    }

    func evictRetainedPreview(for handle: WindowHandle) {
        removeCachedPreview(for: handle)
        onPreview(handle, nil)
    }

    func adoptSharedPreviews(
        for requests: inout [ObjectIdentifier: OverviewPreviewRequest],
        droppingSatisfied: (WindowHandle) -> Bool
    ) {
        for (key, request) in requests {
            if let cached = previewCache[request.handle], cached.token == request.token {
                if usesStrictCoverage, droppingSatisfied(request.handle), cached.frame.covers(request) {
                    requests.removeValue(forKey: key)
                }
                continue
            }
            guard let frame = adoptSharedPreview(
                for: request.handle,
                satisfying: adoptsProvisionalPreviews && !usesStrictCoverage ? nil : request
            ) else { continue }
            onPreview(request.handle, frame)
            if droppingSatisfied(request.handle), frame.covers(request) { requests.removeValue(forKey: key) }
        }
    }

    private func adoptSharedPreview(
        for handle: WindowHandle,
        satisfying request: OverviewPreviewRequest?
    ) -> OverviewPreviewFrame? {
        guard let shared = coordinator.sharedPreview(for: handle.token, excluding: self, satisfying: request) else {
            return nil
        }
        previewCache[handle] = CachedPreview(
            frame: shared.frame,
            token: handle.token,
            lastRequestedUse: coordinator.nextUse(),
            capturedAt: shared.capturedAt
        )
        return shared.frame
    }

    func releaseCache(reason: CacheReleaseReason = .explicitRelease) {
        guard !isPresenting || usesStrictCoverage && reason == .memoryPressure else { return }
        let handles = Array(previewCache.keys)
        previewCache.removeAll()
        for handle in handles { onPreview(handle, nil) }
    }

    func removeCachedPreview(for handle: WindowHandle) {
        _ = previewCache.removeValue(forKey: handle)
    }
}

extension OverviewThumbnailCapture {
    enum CacheReleaseReason {
        case memoryPressure, shutdown, explicitRelease
    }
}

struct OverviewPreviewRequest: Equatable {
    let handle: WindowHandle
    let token: WindowToken
    let pixelWidth: Int
    let pixelHeight: Int

    init(handle: WindowHandle, pixelWidth: Int, pixelHeight: Int) {
        self.handle = handle
        token = handle.token
        self.pixelWidth = max(1, pixelWidth)
        self.pixelHeight = max(1, pixelHeight)
    }
}

struct OverviewPreviewProjection {
    let layout: OverviewLayout
    let viewportFrame: CGRect
    let backingScaleFactor: CGFloat
}

enum OverviewThumbnailSizing {
    static func captureRequests(projections: [OverviewPreviewProjection]) -> [OverviewPreviewRequest] {
        var requests: [OverviewPreviewRequest] = []
        var positions: [WindowHandle: Int] = [:]

        for projection in projections {
            let visibleContent = OverviewRenderGeometry.visibleContentRect(
                bounds: projection.viewportFrame,
                scrollOffset: projection.layout.scrollOffset
            )
            let scale = max(projection.backingScaleFactor, 1)
            for section in projection.layout.workspaceSections {
                for window in section.windows {
                    guard window.isDisplayed,
                          window.overviewFrame.size.hasFinitePositiveDimensions(),
                          section.clipFrame(for: window).isEmpty || section.clipFrame(for: window)
                              .intersects(window.overviewFrame),
                          OverviewRenderGeometry.shouldRender(
                              frame: window.overviewFrame,
                              visibleContentRect: visibleContent
                          )
                    else { continue }
                    let width = max(1, Int(ceil(window.overviewFrame.width * scale)))
                    let height = max(1, Int(ceil(window.overviewFrame.height * scale)))
                    if let position = positions[window.handle] {
                        let previous = requests[position]
                        requests[position] = OverviewPreviewRequest(
                            handle: window.handle,
                            pixelWidth: max(previous.pixelWidth, width),
                            pixelHeight: max(previous.pixelHeight, height)
                        )
                    } else {
                        positions[window.handle] = requests.count
                        requests.append(OverviewPreviewRequest(
                            handle: window.handle,
                            pixelWidth: width,
                            pixelHeight: height
                        ))
                    }
                }
            }
        }
        return requests
    }

    static func collectRequests(
        represented: Set<WindowHandle>,
        visible: [OverviewPreviewRequest],
        selectedHandle: WindowHandle?,
        sourceOrder: inout [ObjectIdentifier]
    ) -> [ObjectIdentifier: OverviewPreviewRequest] {
        var requests: [ObjectIdentifier: OverviewPreviewRequest] = [:]
        sourceOrder.removeAll(keepingCapacity: true)
        for index in visible.indices {
            let request = visible[index]
            guard represented.contains(request.handle), request.token == request.handle.token else { continue }
            let key = ObjectIdentifier(request.handle)
            if let previous = requests[key] {
                requests[key] = OverviewPreviewRequest(
                    handle: request.handle,
                    pixelWidth: max(previous.pixelWidth, request.pixelWidth),
                    pixelHeight: max(previous.pixelHeight, request.pixelHeight)
                )
            } else {
                requests[key] = request
                sourceOrder.append(key)
            }
        }
        if let selectedHandle,
           let index = sourceOrder.firstIndex(of: ObjectIdentifier(selectedHandle)), index != 0
        {
            sourceOrder.insert(sourceOrder.remove(at: index), at: 0)
        }
        return requests
    }
}

@MainActor
final class OverviewWallpaperCache {
    private struct Key: Hashable {
        let url: URL
        let maxPixelSize: Int
    }

    private final class Capture {
        let frame: CGRect
        var unavailable = false
        var thumbnails: [Int: CGImage] = [:]
        var pending: Task<Void, Never>?
        var requestedSize = 0

        deinit { pending?.cancel() }

        init(frame: CGRect) {
            self.frame = frame
        }
    }

    private var images: [Key: CGImage] = [:]
    private var urlsByDisplay: [CGDirectDisplayID: URL] = [:]
    private var capturesByDisplay: [CGDirectDisplayID: Capture] = [:]
    var captureWallpaper: ((CGRect) -> CGImage?)?
    var loadWallpaper: @MainActor (CGRect) async -> CGImage? = { frame in
        guard ScreenCapturePermissionMonitor.shared.isGranted else { return nil }
        return await SkyLight.shared.captureWallpaper(in: frame)
    }

    var onCapture: (() -> Void)?
    var desktopImageURL: (CGDirectDisplayID) -> URL? = { displayId in
        NSScreen.screens.first { $0.displayId == displayId }
            .flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
    }

    static func bucketedPixelSize(_ pixelSize: CGFloat) -> Int {
        let sizes = [64, 512, 1024, 2048, 4096]
        return sizes.first { CGFloat($0) >= pixelSize } ?? 4096
    }

    init(captureWallpaper: ((CGRect) -> CGImage?)? = nil) {
        self.captureWallpaper = captureWallpaper
    }

    func image(for displayId: CGDirectDisplayID, maxPixelSize: Int, frame: CGRect? = nil) -> CGImage? {
        let frame = frame ?? CGDisplayBounds(displayId)
        if let image = capturedImage(for: displayId, frame: frame, maxPixelSize: maxPixelSize) {
            return image
        }
        guard !isPending(for: displayId) else { return nil }
        return fileImage(for: displayId, maxPixelSize: maxPixelSize)
    }

    func isPending(for displayId: CGDirectDisplayID) -> Bool {
        capturesByDisplay[displayId]?.pending != nil
    }

    func hasCapturedImage(for displayId: CGDirectDisplayID, maxPixelSize: Int, frame: CGRect) -> Bool {
        guard let capture = capturesByDisplay[displayId], capture.frame == frame else { return false }
        return capture.thumbnails.keys.contains { $0 >= maxPixelSize }
    }

    func capturedImage(for displayId: CGDirectDisplayID, frame: CGRect, maxPixelSize: Int) -> CGImage? {
        guard !frame.isEmpty else { return nil }
        if capturesByDisplay[displayId]?.frame != frame {
            capturesByDisplay[displayId] = Capture(frame: frame)
        }
        guard let capture = capturesByDisplay[displayId] else { return nil }
        if let thumbnail = capture.thumbnails[maxPixelSize] { return thumbnail }
        if let source = capture.thumbnails.filter({ $0.key > maxPixelSize }).min(by: { $0.key < $1.key })?.value,
           let thumbnail = Self.thumbnail(source, maxPixelSize: maxPixelSize)
        {
            capture.thumbnails[maxPixelSize] = thumbnail
            return thumbnail
        }
        guard !capture.unavailable else { return nil }
        if let captureWallpaper {
            return store(captureWallpaper(frame), in: capture, maxPixelSize: maxPixelSize)
        }
        capture.requestedSize = max(maxPixelSize, capture.requestedSize)
        if capture.pending == nil {
            capture.pending = Task { [weak self, weak capture, loadWallpaper] in
                guard !Task.isCancelled else { return }
                let image = await loadWallpaper(frame)
                guard !Task.isCancelled, let self, let capture else { return }
                capture.pending = nil
                _ = store(image, in: capture, maxPixelSize: capture.requestedSize)
                onCapture?()
            }
        }
        return nil
    }

    private func store(_ image: CGImage?, in capture: Capture, maxPixelSize: Int) -> CGImage? {
        let frame = capture.frame
        guard let image,
              image.width >= Int(ceil(frame.width)), image.height >= Int(ceil(frame.height)),
              let thumbnail = Self.thumbnail(image, maxPixelSize: maxPixelSize)
        else {
            capture.unavailable = true
            return nil
        }
        capture.thumbnails[maxPixelSize] = thumbnail
        return thumbnail
    }

    private static func thumbnail(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        let scale = min(1, CGFloat(maxPixelSize) / CGFloat(max(image.width, image.height)))
        guard scale < 1 else { return image }
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private func fileImage(for displayId: CGDirectDisplayID, maxPixelSize: Int) -> CGImage? {
        let url = desktopImageURL(displayId)
        let previousURL = urlsByDisplay[displayId]
        urlsByDisplay[displayId] = url
        if let previousURL, previousURL != url, !urlsByDisplay.values.contains(previousURL) {
            images = images.filter { $0.key.url != previousURL }
        }
        guard let url else { return nil }
        let key = Key(url: url, maxPixelSize: maxPixelSize)
        if let cached = images[key] { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        images[key] = image
        return image
    }

    func clear() {
        images.removeAll()
        urlsByDisplay.removeAll()
        capturesByDisplay.removeAll()
    }
}
