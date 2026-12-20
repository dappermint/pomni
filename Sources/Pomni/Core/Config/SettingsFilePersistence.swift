// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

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
