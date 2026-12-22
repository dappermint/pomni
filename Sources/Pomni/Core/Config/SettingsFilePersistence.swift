// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation
import Observation

@MainActor
final class SettingsFilePersistence {
    nonisolated static let defaultDirectoryURL = PomniStoragePaths.live.configDirectory
    nonisolated static let fileName = "settings.yaml"
    nonisolated static let sizeLimit = 4 << 20

    let directoryURL: URL
    let fileURL: URL
    let defaultsURL: URL
    private var defaultsFingerprint: SettingsFileAccess.Fingerprint?
    let observation: SettingsFileObservation

    private let deferSaves: Bool
    private let monitorProvider: () -> [Monitor]
    @Observable fileprivate final class AcceptedFile {
        var document: SettingsDocument?
    }

    private let accepted = AcceptedFile()
    private var document: SettingsDocument? {
        accepted.document
    }

    var keySources: SettingsDocument.KeySources? {
        document?.keySources
    }

    private var fingerprint: SettingsFileAccess.Fingerprint?
    private var appliedExport: SettingsExport?
    private var pendingSave: SettingsExport?
    private var saveTask: Task<Void, Never>?
    private var writeBlockNotice: SettingsConfigNotice?
    private var onExternalChange: (@MainActor (SettingsFileLoadOutcome) -> Void)?
    private var onSaveNotice: (@MainActor (SettingsConfigNotice?) -> Void)?

    private(set) var isManaged = false

    init(
        directory: URL = SettingsFilePersistence.defaultDirectoryURL,
        startWatching: Bool = true,
        deferSaves: Bool = true,
        monitorProvider: @escaping () -> [Monitor] = Monitor.current
    ) {
        directoryURL = directory
        defaultsURL = directory.appendingPathComponent("defaults.yaml")
        fileURL = directory.appendingPathComponent(Self.fileName, isDirectory: false)
        self.deferSaves = deferSaves
        self.monitorProvider = monitorProvider
        observation = SettingsFileObservation(directoryURL: directoryURL, fileURL: fileURL)
        observation.onPossibleChange = { [weak self] _ in self?.handlePossibleSettingsFileChange() }
        if startWatching { observation.start() }
    }

    var settingsWritesBlocked: Bool {
        writeBlockNotice != nil
    }

    func recordAppliedExport(_ export: SettingsExport) {
        appliedExport = export
    }

    func retainFailedIPCState() {
        appliedExport?.ipcEnabled = false
    }

    func setExternalChangeHandler(_ handler: @escaping @MainActor (SettingsFileLoadOutcome) -> Void) {
        onExternalChange = handler
    }

    func setSaveNoticeHandler(_ handler: @escaping @MainActor (SettingsConfigNotice?) -> Void) {
        onSaveNotice = handler
    }

    func load() -> SettingsExport {
        loadOutcome().export ?? SettingsExport.defaults()
    }

    func loadOutcome() -> SettingsFileLoadOutcome {
        do {
            try SettingsFileAccess.ensureDirectoryExists(at: directoryURL)
            let target = try SettingsFileAccess.settingsTarget(for: fileURL)
            guard FileManager.default.fileExists(atPath: target.path) else { return try createDefaults(at: target) }
            return try read(at: target, initial: true)
        } catch {
            let notice = SettingsConfigNotice.persistenceWriteBlocked(reason: error.localizedDescription)
            writeBlockNotice = notice
            Log.config.error("Failed to load \(fileURL.path): \(error.localizedDescription)")
            return SettingsFileLoadOutcome(export: SettingsExport.defaults(), notice: notice)
        }
    }

    func createSettingsFileIfMissing() throws -> SettingsFileLoadOutcome? {
        try SettingsFileAccess.ensureDirectoryExists(at: directoryURL)
        let target = try SettingsFileAccess.settingsTarget(for: fileURL)
        guard !FileManager.default.fileExists(atPath: target.path) else { return nil }
        return try createDefaults(at: target)
    }

    private func createDefaults(at target: URL) throws -> SettingsFileLoadOutcome {
        refreshObservation(nil)
        let candidate = try SettingsDocument(.record([:]), inherited: readDefaults())
        try Self.validate(candidate.export, monitorProvider: monitorProvider)
        try SettingsFileAccess.createAtomically(candidate.data, at: target)
        accept(candidate, at: target)
        return SettingsFileLoadOutcome(export: candidate.export, notice: nil)
    }

    private func readDefaults() throws -> SettingsValue? {
        defaultsFingerprint = SettingsFileAccess.currentFingerprint(at: defaultsURL)
        return try Self.defaults(at: defaultsURL)
    }

    static func defaults(at url: URL) throws -> SettingsValue? {
        do {
            let target = try SettingsFileAccess.settingsTarget(for: url)
            guard FileManager.default.fileExists(atPath: target.path) else { return nil }
            let data = try SettingsFileAccess.readContents(at: target, maximumBytes: sizeLimit).data
            return try SettingsDocument(data).value
        } catch {
            let detail = error.localizedDescription.replacingOccurrences(of: fileName, with: url.lastPathComponent)
            throw SettingsFileError(message: "\(url.lastPathComponent): \(detail)")
        }
    }

    private func refreshObservation(_ current: SettingsFileAccess.Fingerprint?) {
        observation.refresh(files: [
            fileURL: current,
            defaultsURL: SettingsFileAccess.currentFingerprint(at: defaultsURL)
        ])
    }

    private func accept(
        _ candidate: SettingsDocument, at target: URL, readFingerprint: SettingsFileAccess.Fingerprint? = nil
    ) {
        accepted.document = candidate
        appliedExport = candidate.export
        writeBlockNotice = nil
        fingerprint = readFingerprint ?? SettingsFileAccess.currentFingerprint(at: fileURL)
        isManaged = !Self.isWritable(target)
        refreshObservation(fingerprint)
    }

    private static func isWritable(_ target: URL) -> Bool {
        let manager = FileManager.default
        return manager.isWritableFile(atPath: target.path)
            && manager.isWritableFile(atPath: target.deletingLastPathComponent().path)
    }
}

extension SettingsFilePersistence {
    func save(_ export: SettingsExport) {
        do {
            try write(export)
            onSaveNotice?(nil)
        } catch {
            reject(error)
        }
    }

    func saveImmediately(_ export: SettingsExport, staged: Bool = false) throws {
        if staged { flushNow() }
        if isManaged, export != appliedExport { throw SettingsFilePersistenceError.managed(fileURL.path) }
        try write(export)
    }

    func scheduleSave(_ export: @autoclosure () -> SettingsExport) {
        guard !isManaged else { return }
        let next = export()
        guard deferSaves else {
            save(next)
            return
        }
        pendingSave = next
        guard saveTask == nil else { return }
        saveTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            saveTask = nil
            if let pending = pendingSave {
                pendingSave = nil
                save(pending)
            }
        }
    }

    @discardableResult
    func flushNow() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        guard let pending = pendingSave else { return true }
        pendingSave = nil
        save(pending)
        return appliedExport == pending
    }

    private func write(_ export: SettingsExport) throws {
        guard !isManaged else { return }
        if let reason = writeBlockNotice?.blockingReason { throw SettingsFilePersistenceError.writesBlocked(reason) }
        let base = appliedExport ?? document?.export ?? .defaults()
        guard document == nil || export != base else { return }
        try SettingsFileAccess.ensureDirectoryExists(at: directoryURL)
        let target = try SettingsFileAccess.settingsTarget(for: fileURL)
        let current = SettingsFileAccess.currentFingerprint(at: fileURL)
        guard current == fingerprint,
              SettingsFileAccess.currentFingerprint(at: defaultsURL) == defaultsFingerprint
        else {
            handlePossibleSettingsFileChange()
            throw SettingsFileError(
                message: "\(Self.fileName) changed on disk. Check the new contents, then try again."
            )
        }
        let candidate = try (document ?? SettingsDocument(.record([:]))).updating(from: base, to: export)
        try Self.validate(candidate.export, monitorProvider: monitorProvider)
        if current == nil {
            try SettingsFileAccess.createAtomically(candidate.data, at: target)
        } else {
            try SettingsFileAccess.writeAtomically(candidate.data, at: target)
        }
        accept(candidate, at: target)
        appliedExport = export
    }

    private func reject(_ error: Error) {
        Log.config.error("Failed to save \(fileURL.path): \(error.localizedDescription)")
        let notice: SettingsConfigNotice
        if error is POSIXError || error is CocoaError {
            notice = .persistenceWriteBlocked(reason: error.localizedDescription)
            writeBlockNotice = notice
        } else {
            notice = .invalidRejected(reason: error.localizedDescription)
        }
        if let appliedExport, onExternalChange != nil {
            onExternalChange?(SettingsFileLoadOutcome(export: appliedExport, notice: notice))
        } else {
            onSaveNotice?(notice)
        }
    }
}

extension SettingsFilePersistence {
    func reloadIfChanged() -> SettingsExport? {
        reloadOutcomeIfChanged()?.export
    }

    func reloadOutcomeIfChanged() -> SettingsFileLoadOutcome? {
        do {
            let target = try SettingsFileAccess.settingsTarget(for: fileURL)
            guard FileManager.default.fileExists(atPath: target.path) else {
                if document == nil, SettingsFileAccess.currentFingerprint(at: defaultsURL) != defaultsFingerprint {
                    return try createDefaults(at: target)
                }
                markMissing()
                return nil
            }
            return try read(at: target, initial: false)
        } catch {
            return SettingsFileLoadOutcome(export: nil, notice: .invalidRejected(reason: error.localizedDescription))
        }
    }

    func handlePossibleSettingsFileChange() {
        let current = SettingsFileAccess.currentFingerprint(at: fileURL)
        refreshObservation(current)
        guard current != fingerprint || SettingsFileAccess.currentFingerprint(at: defaultsURL) != defaultsFingerprint,
              let outcome = reloadOutcomeIfChanged() else { return }
        if outcome.export != nil {
            saveTask?.cancel()
            saveTask = nil
            pendingSave = nil
        }
        onExternalChange?(outcome)
    }

    private func read(at target: URL, initial: Bool) throws -> SettingsFileLoadOutcome {
        let contents = try SettingsFileAccess.readContents(at: target, maximumBytes: Self.sizeLimit)
        do {
            let candidate = try SettingsDocument(contents.data, inherited: readDefaults())
            try Self.validate(candidate.export, monitorProvider: monitorProvider)
            let changed = initial || document?.export != candidate.export
            accept(candidate, at: target, readFingerprint: contents.fingerprint)
            return SettingsFileLoadOutcome(export: changed ? candidate.export : nil, notice: nil)
        } catch {
            fingerprint = contents.fingerprint
            refreshObservation(fingerprint)
            let reason = error.localizedDescription
            writeBlockNotice = .persistenceWriteBlocked(reason: reason)
            Log.config.error("Rejected settings at \(fileURL.path): \(reason)")
            return SettingsFileLoadOutcome(export: nil, notice: .invalidRejected(reason: reason))
        }
    }

    private func markMissing() {
        fingerprint = nil
        guard document != nil, writeBlockNotice == nil else { return }
        let reason = "\(Self.fileName) is missing. Restore the file or create a new settings file."
        writeBlockNotice = .persistenceWriteBlocked(reason: reason)
        onSaveNotice?(.invalidRejected(reason: reason))
    }
}

extension SettingsFilePersistence {
    nonisolated static var fileURL: URL {
        defaultDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    static func validate(_ export: SettingsExport, monitorProvider: () -> [Monitor]) throws {
        try OverviewInputSettingsValidation.validate(
            mouseButton: export.overview.mouseButton,
            hotkeyBindings: export.hotkeyBindings
        )
        try GestureSettingsValidation.validate(export, monitorProvider: monitorProvider)
    }
}

@MainActor
final class SettingsFileObservation {
    private struct FileIdentity: Equatable {
        let deviceID: UInt64
        let inode: UInt64

        init(_ fingerprint: SettingsFileAccess.Fingerprint) {
            deviceID = fingerprint.deviceID
            inode = fingerprint.inode
        }

        init(_ status: stat) {
            deviceID = UInt64(status.st_dev)
            inode = UInt64(status.st_ino)
        }
    }

    private struct Watch {
        let source: DispatchSourceFileSystemObject
        let identity: FileIdentity
    }

    private let directoryURL: URL
    private let fileURL: URL
    var onPossibleChange: (@MainActor (URL) -> Void)?
    private var directoryWatches: [URL: Watch] = [:]
    private var fileWatches: [URL: Watch] = [:]
    private var filesInDirectory: [URL: Set<URL>] = [:]
    private var started = false

    var onEventProcessed: (@MainActor (URL) -> Void)?

    init(directoryURL: URL, fileURL: URL) {
        self.directoryURL = directoryURL
        self.fileURL = fileURL
    }

    isolated deinit {
        for watch in fileWatches.values { watch.source.cancel() }
        for watch in directoryWatches.values {
            watch.source.cancel()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        do {
            try SettingsFileAccess.ensureDirectoryExists(at: directoryURL)
        } catch {
            Log.config.error("Failed to create settings directory \(directoryURL.path): \(error.localizedDescription)")
        }
        refresh()
    }

    func refresh(for observedFingerprint: SettingsFileAccess.Fingerprint? = nil) {
        let fingerprint = observedFingerprint ?? SettingsFileAccess.currentFingerprint(at: fileURL)
        refresh(files: [fileURL: fingerprint])
    }

    func refresh(files: [URL: SettingsFileAccess.Fingerprint?]) {
        guard started else { return }
        var directories: [URL: Set<URL>] = [:]
        for (url, fingerprint) in files {
            for parent in SettingsFileObservationDirectories.paths(for: url) {
                directories[parent, default: []].insert(url)
            }
            refreshWatch(at: url, fingerprint: fingerprint, watches: &fileWatches)
        }
        for url in fileWatches.keys where !files.keys.contains(url) {
            fileWatches.removeValue(forKey: url)?.source.cancel()
        }
        for parent in directories.keys {
            refreshWatch(
                at: parent,
                fingerprint: SettingsFileAccess.currentFingerprint(at: parent),
                watches: &directoryWatches
            )
        }
        for parent in directoryWatches.keys where directories[parent] == nil {
            directoryWatches.removeValue(forKey: parent)?.source.cancel()
        }
        filesInDirectory = directories
    }

    func filesAffected(by url: URL) -> Set<URL> {
        filesInDirectory[url] ?? [url]
    }

    private func refreshWatch(at url: URL, fingerprint: SettingsFileAccess.Fingerprint?, watches: inout [URL: Watch]) {
        guard let fingerprint else {
            watches.removeValue(forKey: url)?.source.cancel()
            return
        }
        guard watches[url]?.identity != FileIdentity(fingerprint) else { return }
        watches.removeValue(forKey: url)?.source.cancel()
        watches[url] = makeWatch(at: url)
    }

    func stop() {
        started = false
        for watch in fileWatches.values { watch.source.cancel() }
        for watch in directoryWatches.values { watch.source.cancel() }
        fileWatches.removeAll()
        directoryWatches.removeAll()
        filesInDirectory.removeAll()
    }

    func isWatchingDirectory(at url: URL) -> Bool {
        guard let watch = directoryWatches.first(where: { $0.key.path == url.path })?.value,
              let fingerprint = SettingsFileAccess.currentFingerprint(at: url)
        else { return false }
        return watch.identity == FileIdentity(fingerprint)
    }

    private func makeWatch(at url: URL) -> Watch? {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            Log.config.error("Failed to watch settings path \(url.path).")
            return nil
        }
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0 else {
            close(descriptor)
            return nil
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            onPossibleChange?(url)
            onEventProcessed?(url)
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
        return Watch(source: source, identity: FileIdentity(status))
    }
}

enum SettingsFileObservationDirectories {
    enum LinkKind: Hashable, Sendable {
        case unavailable(Int32)
        case directory
        case link(String?)
        case other
    }

    struct LinkEntry: Hashable, Sendable {
        let url: URL
        let kind: LinkKind

        init(named component: String, in directory: URL) {
            let child = directory.appendingPathComponent(component, isDirectory: false)
            kind = Self.lookup(child)
            if case .directory = kind {
                url = directory.appendingPathComponent(component, isDirectory: true)
            } else {
                url = child
            }
        }

        private static func lookup(_ url: URL) -> LinkKind {
            url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return .unavailable(EINVAL) }
                var status = stat()
                guard Darwin.lstat(path, &status) == 0 else { return .unavailable(errno) }
                switch status.st_mode & S_IFMT {
                case S_IFDIR: return .directory
                case S_IFLNK: return .link(try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
                default: return .other
                }
            }
        }

        var isCurrent: Bool {
            Self.lookup(url) == kind
        }
    }

    static func paths(for fileURL: URL) -> Set<URL> {
        var walk = DirectoryWalk()
        return walk.directories(for: fileURL, linksOnly: false)
    }

    static func linkParents(for fileURLs: some Sequence<URL>) -> Set<URL> {
        Set(linkEntries(for: fileURLs).compactMap { parent, entries in
            entries.contains { $0.kind != .other } ? parent : nil
        })
    }

    static func linkEntries(for fileURLs: some Sequence<URL>) -> [URL: Set<LinkEntry>] {
        var walk = DirectoryWalk()
        for fileURL in fileURLs {
            _ = walk.directories(for: fileURL, linksOnly: true)
        }
        return walk.linkEntries
    }
}

private struct DirectoryWalk {
    private typealias Entry = SettingsFileObservationDirectories.LinkEntry

    private struct EntryKey: Hashable {
        let directory: URL
        let component: String
    }

    private var entries: [EntryKey: Entry] = [:]
    private(set) var linkEntries: [URL: Set<SettingsFileObservationDirectories.LinkEntry>] = [:]

    mutating func directories(for fileURL: URL, linksOnly: Bool) -> Set<URL> {
        var directory = URL(fileURLWithPath: "/", isDirectory: true)
        var directories: Set<URL> = linksOnly ? [] : [directory]
        var components = fileURL.pathComponents.reversed().map { $0 }
        var followedLinks = 0

        while let component = components.popLast() {
            switch component {
            case "/",
                 ".":
                continue
            case "..":
                directory.deleteLastPathComponent()
                continue
            default:
                break
            }

            let entry = entry(named: component, in: directory)
            switch entry.kind {
            case .unavailable:
                if linksOnly { linkEntries[directory, default: []].insert(entry) }
                return directories
            case let .link(target):
                if linksOnly { linkEntries[directory, default: []].insert(entry) }
                guard followedLinks < MAXSYMLINKS, let target else { return directories }
                followedLinks += 1
                if target.hasPrefix("/") {
                    directory = URL(fileURLWithPath: "/", isDirectory: true)
                }
                components.append(contentsOf: (target as NSString).pathComponents.reversed())
            case .directory:
                directory = entry.url
                if !linksOnly { directories.insert(directory) }
            case .other:
                if linksOnly, !components.isEmpty { linkEntries[directory, default: []].insert(entry) }
                return directories
            }
        }

        return directories
    }

    private mutating func entry(named component: String, in directory: URL) -> Entry {
        let key = EntryKey(directory: directory, component: component)
        if let entry = entries[key] { return entry }
        let entry = Entry(named: component, in: directory)
        entries[key] = entry
        return entry
    }
}

enum SettingsFileAccess {
    struct Fingerprint: Hashable, Sendable {
        let deviceID: UInt64
        let inode: UInt64
        let modificationTimeNanoseconds: Int64
        let statusChangeTimeNanoseconds: Int64
        let fileSize: UInt64
    }

    struct Contents {
        let data: Data
        let fingerprint: Fingerprint
    }

    private static let nanosecondsPerSecond: Int64 = 1_000_000_000

    static func ensureDirectoryExists(at directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    static func readContents(at targetURL: URL) throws -> Contents {
        let handle = try FileHandle(forReadingFrom: targetURL)
        defer {
            try? handle.close()
        }

        let data = try handle.readToEnd() ?? Data()

        var statBuffer = stat()
        guard Darwin.fstat(handle.fileDescriptor, &statBuffer) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        return Contents(
            data: data,
            fingerprint: Self.fingerprint(from: statBuffer)
        )
    }

    static func readContents(at targetURL: URL, maximumBytes: Int) throws -> Contents {
        let descriptor = targetURL.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard status.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EFTYPE) }
        guard status.st_size <= maximumBytes else { throw POSIXError(.EFBIG) }
        let original = fingerprint(from: status)
        var data = Data()
        data.reserveCapacity(Int(status.st_size))
        while let chunk = try handle.read(upToCount: max(1, Int(status.st_size) + 1 - data.count)), !chunk.isEmpty {
            guard chunk.count <= maximumBytes - data.count else { throw POSIXError(.EFBIG) }
            guard chunk.count <= Int(status.st_size) - data.count else { throw POSIXError(.ESTALE) }
            data.append(chunk)
        }
        guard Darwin.fstat(descriptor, &status) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard fingerprint(from: status) == original else { throw POSIXError(.ESTALE) }
        return Contents(data: data, fingerprint: original)
    }

    static func currentFingerprint(at fileURL: URL) -> Fingerprint? {
        try? fileFingerprint(at: fileURL)
    }

    static func fileFingerprint(at fileURL: URL, followingLinks: Bool = true) throws -> Fingerprint {
        var statBuffer = stat()
        let result = fileURL.withUnsafeFileSystemRepresentation { path -> CInt in
            guard let path else { return -1 }
            return Darwin.fstatat(AT_FDCWD, path, &statBuffer, followingLinks ? 0 : AT_SYMLINK_NOFOLLOW)
        }

        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Self.fingerprint(from: statBuffer)
    }

    private static func fingerprint(from statBuffer: stat) -> Fingerprint {
        Fingerprint(
            deviceID: UInt64(statBuffer.st_dev),
            inode: UInt64(statBuffer.st_ino),
            modificationTimeNanoseconds: nanoseconds(from: statBuffer.st_mtimespec),
            statusChangeTimeNanoseconds: nanoseconds(from: statBuffer.st_ctimespec),
            fileSize: UInt64(statBuffer.st_size)
        )
    }

    private static func nanoseconds(from timestamp: timespec) -> Int64 {
        Int64(timestamp.tv_sec) * nanosecondsPerSecond + Int64(timestamp.tv_nsec)
    }

    static func settingsTarget(for url: URL) throws -> URL {
        var fileStatus = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> CInt in
            guard let path else { return -1 }
            return Darwin.lstat(path, &fileStatus)
        }

        guard result == 0 else {
            let code = errno
            guard code != ENOENT else { return url }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }

        let fileType = fileStatus.st_mode & S_IFMT
        guard fileType == S_IFLNK else {
            guard fileType == S_IFREG else { throw POSIXError(.EFTYPE) }
            return url
        }

        let resolvedURL: URL
        do {
            resolvedURL = try canonicalURL(for: url)
        } catch let error as POSIXError where error.code == .ENOENT {
            throw SettingsFilePersistenceError.danglingSettingsSymlink(url.path)
        }
        var targetStatus = stat()
        let targetResult = resolvedURL.withUnsafeFileSystemRepresentation { path -> CInt in
            guard let path else { return -1 }
            return Darwin.lstat(path, &targetStatus)
        }

        guard targetResult == 0 else {
            let code = errno
            if code == ENOENT {
                throw SettingsFilePersistenceError.danglingSettingsSymlink(url.path)
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard targetStatus.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EFTYPE) }
        return resolvedURL
    }

    static func canonicalURL(for url: URL) throws -> URL {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw CocoaError(.fileReadInvalidFileName) }
            errno = 0
            guard let resolvedPath = Darwin.realpath(path, nil) else {
                let code = errno
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            defer { Darwin.free(resolvedPath) }
            return URL(
                fileURLWithFileSystemRepresentation: resolvedPath,
                isDirectory: false,
                relativeTo: nil
            )
        }
    }

    static func existingData(at targetURL: URL) throws -> Data? {
        var fileStatus = stat()
        let result = targetURL.withUnsafeFileSystemRepresentation { path -> CInt in
            guard let path else { return -1 }
            return Darwin.lstat(path, &fileStatus)
        }

        guard result == 0 else {
            let code = errno
            guard code == ENOENT else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            return nil
        }

        guard fileStatus.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EFTYPE) }
        return try readContents(at: targetURL).data
    }

    private static func writeExclusive(_ data: Data, to url: URL, synchronize: Bool = true) throws {
        let fileDescriptor = url.withUnsafeFileSystemRepresentation { path -> CInt in
            guard let path else { return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        }
        guard fileDescriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            if synchronize { try handle.synchronize() }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
    }

    static func createAtomically(_ data: Data, at targetURL: URL) throws {
        let temporary = targetURL.deletingLastPathComponent()
            .appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try writeExclusive(data, to: temporary)
        try FileManager.default.linkItem(at: temporary, to: targetURL)
    }

    static func writeAtomically(_ data: Data, at targetURL: URL) throws {
        try data.write(to: targetURL, options: .atomic)
    }

    private static func restrictToOwner(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path -> CInt in
            var status = stat()
            guard let path, fstatat(AT_FDCWD, path, &status, 0) == 0 else { return -1 }
            guard status.st_mode & (S_IRWXG | S_IRWXO) != 0 else { return 0 }
            return Darwin.chmod(path, status.st_mode & S_IRWXU)
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func replacePrivately(_ data: Data, at targetURL: URL) throws {
        let directory = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: S_IRWXU]
        )
        try restrictToOwner(directory)
        let temporary = directory.appendingPathComponent(".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try writeExclusive(data, to: temporary, synchronize: false)
            let renamed = temporary.withUnsafeFileSystemRepresentation { source in
                targetURL.withUnsafeFileSystemRepresentation { target in
                    guard let source, let target else { return CInt(-1) }
                    return Darwin.rename(source, target)
                }
            }
            guard renamed == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

enum SettingsFilePersistenceError: Error, Equatable, LocalizedError {
    case danglingSettingsSymlink(String)
    case writesBlocked(String)
    case managed(String)

    var errorDescription: String? {
        switch self {
        case let .danglingSettingsSymlink(path):
            "The settings symlink at \(path) points to a missing file; create its target or replace the symlink, then restart Pomni."
        case let .writesBlocked(reason):
            "Settings writes are blocked: \(reason)"
        case let .managed(path):
            "\(path) is read-only. Change it where it is generated, such as your nix configuration."
        }
    }
}

enum SettingsConfigNotice: Equatable {
    case persistenceWriteBlocked(reason: String)
    case invalidRejected(reason: String)

    var blockingReason: String? {
        switch self {
        case let .persistenceWriteBlocked(reason): reason
        case .invalidRejected: nil
        }
    }
}

struct SettingsFileLoadOutcome: Equatable {
    let export: SettingsExport?
    let notice: SettingsConfigNotice?
}

@MainActor
public enum SettingsCheck {
    public static func run(paths: [String]) throws {
        guard paths.count <= 1 else {
            throw SettingsFileError(message: "Usage: Pomni --check-config [path]")
        }
        let url = paths.first.map { URL(fileURLWithPath: $0) } ?? SettingsFilePersistence.fileURL
        let defaults = url.deletingLastPathComponent().appendingPathComponent("defaults.yaml")
        let inherited = url == defaults ? nil : try SettingsFilePersistence.defaults(at: defaults)
        let source = try SettingsFileAccess.readContents(at: url, maximumBytes: SettingsFilePersistence.sizeLimit)
        let document = try SettingsDocument(source.data, inherited: inherited)
        try SettingsFilePersistence.validate(document.export, monitorProvider: Monitor.current)
    }
}

struct PomniStoragePaths: Equatable {
    let configDirectory: URL
    let stateDirectory: URL

    static var live: PomniStoragePaths {
        resolve(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    var diagnosticsDirectory: URL {
        stateDirectory.appendingPathComponent("diagnostics", isDirectory: true)
    }

    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundleIdentifier: String? = nil
    ) -> PomniStoragePaths {
        let homeDirectory = homeDirectory.standardizedFileURL
        let directoryName = bundleIdentifier == "io.github.dappermint.Pomni.dev" ? "pomni-dev" : "pomni"
        return PomniStoragePaths(
            configDirectory: directory(
                environmentKey: "XDG_CONFIG_HOME",
                fallbackBase: homeDirectory.appendingPathComponent(".config", isDirectory: true),
                environment: environment,
                directoryName: directoryName
            ),
            stateDirectory: directory(
                environmentKey: "XDG_STATE_HOME",
                fallbackBase: homeDirectory.appendingPathComponent(".local/state", isDirectory: true),
                environment: environment,
                directoryName: directoryName
            )
        )
    }

    private static func directory(
        environmentKey: String,
        fallbackBase: URL,
        environment: [String: String],
        directoryName: String
    ) -> URL {
        baseDirectory(
            environmentKey: environmentKey,
            fallbackBase: fallbackBase,
            environment: environment
        )
        .appendingPathComponent(directoryName, isDirectory: true)
        .standardizedFileURL
    }

    private static func baseDirectory(
        environmentKey: String,
        fallbackBase: URL,
        environment: [String: String]
    ) -> URL {
        guard let path = environment[environmentKey], path.hasPrefix("/") else {
            return fallbackBase.standardizedFileURL
        }

        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }
}
