// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import Pomni
import Synchronization
import XCTest

@MainActor
final class RuntimeStateStoreTests: XCTestCase {
    func testScreenRecordingPromptDeclinedDefaultsToFalseAndRoundTrips() throws {
        let directory = makeDirectory()
        let store = RuntimeStateStore(directory: directory, deferSaves: false)
        XCTAssertFalse(store.screenRecordingPromptDeclined)

        store.screenRecordingPromptDeclined = true

        XCTAssertEqual(try persistedState(store).screenRecordingPromptDeclined, true)
        XCTAssertTrue(RuntimeStateStore(directory: directory, deferSaves: false).screenRecordingPromptDeclined)
    }

    func testLegacyUnknownKeysAreIgnoredWhenDecoding() throws {
        let directory = makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {
          "updaterLastCheckedAt": 12345,
          "updaterSkippedReleaseTag": "v1.0.0",
          "communityLastCheckedAt": 67890,
          "communityUpdates": { "source": "github", "count": 2 },
          "commandPaletteLastMode": "windows",
          "quakeTerminalUseCustomFrame": true,
          "quakeTerminalCustomFrame": { "x": 1, "y": 2, "width": 300, "height": 200 },
          "screenRecordingPromptDeclined": true,
          "statusItemDisplay": 42
        }
        """
        let fileURL = directory.appendingPathComponent(RuntimeStateStore.fileName)
        try Data(json.utf8).write(to: fileURL)

        let store = RuntimeStateStore(directory: directory, deferSaves: false)
        XCTAssertTrue(store.screenRecordingPromptDeclined)
        XCTAssertEqual(store.statusItemDisplay, 42)
    }

    func testDeferredSavesCoalesceAndWriteOffMainThread() async throws {
        let directory = makeDirectory()
        let calls = Mutex<[(UInt32?, Bool)]>([])
        let store = RuntimeStateStore(directory: directory) { state, url in
            calls.withLock { $0.append((state.statusItemDisplay, Thread.isMainThread)) }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.statusItemDisplay = 1
        store.statusItemDisplay = 2
        store.statusItemDisplay = 3

        await store.waitForPendingSave()

        let writes = calls.withLock { $0 }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.0, 3)
        XCTAssertEqual(writes.first?.1, false)
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 3)
        let permissions = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions]
        XCTAssertEqual((permissions as? NSNumber)?.intValue, 0o600)
    }

    func testFailedDeferredSaveRemainsAvailableToExplicitFlush() async throws {
        let directory = makeDirectory()
        try Data("blocked".utf8).write(to: directory)
        let store = RuntimeStateStore(directory: directory)
        store.statusItemDisplay = 7
        await store.waitForPendingSave()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

        try FileManager.default.removeItem(at: directory)
        store.flushNow()

        XCTAssertEqual(try persistedState(store).statusItemDisplay, 7)
    }

    func testImmediateSaveRemainsSynchronousAndRetryableAfterFailure() throws {
        let directory = makeDirectory()
        try Data("blocked".utf8).write(to: directory)
        let store = RuntimeStateStore(directory: directory, deferSaves: false)
        store.statusItemDisplay = 7
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

        try FileManager.default.removeItem(at: directory)
        store.flushNow()
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 7)
        store.statusItemDisplay = 8
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 8)
    }

    func testUpdatesDuringWriteCoalesceToLatestSnapshot() async throws {
        let directory = makeDirectory()
        let writes = Mutex<[UInt32]>([])
        let releaseFirst = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream<Void>.makeStream()
        defer { releaseFirst.signal()
            continuation.finish()
        }
        var starts = started.makeAsyncIterator()
        let store = RuntimeStateStore(directory: directory) { state, url in
            let first = writes.withLock { values in
                values.append(state.statusItemDisplay ?? 0)
                return values.count == 1
            }
            if first {
                continuation.yield(())
                releaseFirst.wait()
            }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.statusItemDisplay = 1
        _ = await starts.next()
        store.statusItemDisplay = 2
        store.statusItemDisplay = 3
        releaseFirst.signal()
        await store.waitForPendingSave()

        XCTAssertEqual(writes.withLock { $0 }, [1, 3])
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 3)
    }

    func testOldAcknowledgmentCannotClearRestoredValueAfterSynchronousFlush() async throws {
        let directory = makeDirectory()
        let writes = Mutex<[UInt32]>([])
        let releaseFirst = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream<Void>.makeStream()
        defer { releaseFirst.signal()
            continuation.finish()
        }
        var starts = started.makeAsyncIterator()
        let store = RuntimeStateStore(directory: directory) { state, url in
            let first = writes.withLock { values in
                values.append(state.statusItemDisplay ?? 0)
                return values.count == 1
            }
            if first {
                continuation.yield(())
                releaseFirst.wait()
            }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.statusItemDisplay = 10
        _ = await starts.next()
        store.statusItemDisplay = 20
        releaseFirst.signal()
        store.flushNow()
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 20)
        store.statusItemDisplay = 10
        await store.waitForPendingSave()

        XCTAssertEqual(writes.withLock { $0 }, [10, 20, 10])
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 10)
    }

    func testFailureDoesNotDiscardNewerPendingSnapshot() async throws {
        let directory = makeDirectory()
        let attempts = Mutex<[UInt32]>([])
        let releaseFailure = DispatchSemaphore(value: 0)
        let (started, continuation) = AsyncStream<Void>.makeStream()
        defer { releaseFailure.signal()
            continuation.finish()
        }
        var starts = started.makeAsyncIterator()
        let store = RuntimeStateStore(directory: directory) { state, url in
            attempts.withLock { $0.append(state.statusItemDisplay ?? 0) }
            if state.statusItemDisplay == 99 {
                continuation.yield(())
                releaseFailure.wait()
                throw CocoaError(.fileWriteUnknown)
            }
            try RuntimeStateStore.writeState(state, to: url)
        }
        store.statusItemDisplay = 99
        _ = await starts.next()
        store.statusItemDisplay = 100
        releaseFailure.signal()
        await store.waitForPendingSave()

        XCTAssertEqual(attempts.withLock { $0 }, [99, 100])
        XCTAssertEqual(try persistedState(store).statusItemDisplay, 100)
    }

    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RuntimeStateStoreTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func persistedState(_ store: RuntimeStateStore) throws -> RuntimeState {
        try JSONDecoder().decode(RuntimeState.self, from: Data(contentsOf: store.fileURL))
    }
}
