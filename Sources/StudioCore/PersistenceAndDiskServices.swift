import Foundation

// MARK: - Studio Setups Persistence Store

public final class SetupStore: @unchecked Sendable {
    private struct PersistedSetupsPayload: Codable {
        var activeSetupID: UUID?
        var setups: [StudioSetup]
    }

    private let lock = NSLock()
    private let baseDirectoryURL: URL
    private let setupsFileURL: URL
    private let ghostImagesDirectoryURL: URL
    private var payload: PersistedSetupsPayload

    public init(directoryURL: URL? = nil) {
        let dir = directoryURL ?? Self.defaultApplicationSupportDirectory()
        self.baseDirectoryURL = dir
        self.setupsFileURL = dir.appendingPathComponent("setups.json", isDirectory: false)
        self.ghostImagesDirectoryURL = dir.appendingPathComponent("GhostFrames", isDirectory: true)

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.ghostImagesDirectoryURL, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: self.setupsFileURL),
           let decoded = try? Self.makeDecoder().decode(PersistedSetupsPayload.self, from: data) {
            self.payload = decoded
        } else {
            self.payload = PersistedSetupsPayload(activeSetupID: nil, setups: [])
        }
    }

    public var setups: [StudioSetup] {
        lock.lock()
        defer { lock.unlock() }
        return payload.setups
    }

    public var activeSetupID: UUID? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return payload.activeSetupID
        }
        set {
            lock.lock()
            payload.activeSetupID = newValue
            persistLocked()
            lock.unlock()
        }
    }

    public var activeSetup: StudioSetup? {
        lock.lock()
        defer { lock.unlock() }
        guard let activeID = payload.activeSetupID else { return nil }
        return payload.setups.first(where: { $0.id == activeID })
    }

    public func saveOrUpdate(_ setup: StudioSetup, makeActive: Bool = true) {
        lock.lock()
        var updated = setup
        updated.updatedAt = Date()
        if let idx = payload.setups.firstIndex(where: { $0.id == setup.id }) {
            payload.setups[idx] = updated
        } else {
            payload.setups.append(updated)
        }
        if makeActive {
            payload.activeSetupID = updated.id
        }
        persistLocked()
        lock.unlock()
    }

    public func deleteSetup(id: UUID) {
        lock.lock()
        if let existing = payload.setups.first(where: { $0.id == id }),
           let ghostPath = existing.referenceGhostImagePath {
            try? FileManager.default.removeItem(atPath: ghostPath)
        }
        payload.setups.removeAll(where: { $0.id == id })
        if payload.activeSetupID == id {
            payload.activeSetupID = payload.setups.first?.id
        }
        persistLocked()
        lock.unlock()
    }

    @discardableResult
    public func saveReferenceGhostImageData(
        _ imageData: Data,
        forSetupID setupID: UUID,
        fileExtension: String = "png"
    ) throws -> StudioSetup? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = payload.setups.firstIndex(where: { $0.id == setupID }) else {
            return nil
        }
        try FileManager.default.createDirectory(at: ghostImagesDirectoryURL, withIntermediateDirectories: true)
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty ? "png" : fileExtension
        let imageURL = ghostImagesDirectoryURL.appendingPathComponent("ghost_\(setupID.uuidString).\(cleanExt)")
        try imageData.write(to: imageURL, options: .atomic)

        payload.setups[idx].referenceGhostImagePath = imageURL.path
        payload.setups[idx].ghostOverlayEnabled = true
        payload.setups[idx].updatedAt = Date()
        persistLocked()
        return payload.setups[idx]
    }

    @discardableResult
    public func clearReferenceGhostImage(forSetupID setupID: UUID) -> StudioSetup? {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = payload.setups.firstIndex(where: { $0.id == setupID }) else {
            return nil
        }
        if let existingPath = payload.setups[idx].referenceGhostImagePath {
            try? FileManager.default.removeItem(atPath: existingPath)
        }
        payload.setups[idx].referenceGhostImagePath = nil
        payload.setups[idx].ghostOverlayEnabled = false
        payload.setups[idx].updatedAt = Date()
        persistLocked()
        return payload.setups[idx]
    }

    private func persistLocked() {
        if let encoded = try? Self.makeEncoder().encode(payload) {
            try? encoded.write(to: setupsFileURL, options: .atomic)
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    public static func defaultApplicationSupportDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return appSupport.appendingPathComponent("iPhoneStudio", isDirectory: true)
    }
}

// MARK: - Completed Takes Store

public final class TakesStore: @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private var records: [CompletedTakeRecord]
    private var latestTakeID: UUID?

    public init(directoryURL: URL? = nil) {
        let dir = directoryURL ?? SetupStore.defaultApplicationSupportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("completed_takes.json", isDirectory: false)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? dec.decode([CompletedTakeRecord].self, from: data) {
            self.records = decoded.sorted(by: { $0.createdAt > $1.createdAt })
            self.latestTakeID = self.records.first?.id
        } else {
            self.records = []
            self.latestTakeID = nil
        }
    }

    public var recentTakes: [CompletedTakeRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    public var latestTake: CompletedTakeRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let id = latestTakeID else { return nil }
        return records.first(where: { $0.id == id })
    }

    public func dismissLatestTakeBanner() {
        lock.lock()
        latestTakeID = nil
        lock.unlock()
    }

    public func recordCompletedTake(_ take: CompletedTakeRecord) {
        lock.lock()
        records.removeAll(where: { $0.id == take.id })
        records.insert(take, at: 0)
        latestTakeID = take.id
        persistLocked()
        lock.unlock()
    }

    public func removeTake(id: UUID, moveFilesToTrash: Bool = false) throws {
        lock.lock()
        let matching = records.first(where: { $0.id == id })
        records.removeAll(where: { $0.id == id })
        if latestTakeID == id {
            latestTakeID = nil
        }
        persistLocked()
        lock.unlock()

        if moveFilesToTrash, let take = matching {
            try Self.trashOrDeleteFileIfPresent(atPath: take.outputFileURLPath)
            if let fullFramePath = take.fullFrameFileURLPath {
                try Self.trashOrDeleteFileIfPresent(atPath: fullFramePath)
            }
            for stem in take.stemFilePaths {
                try Self.trashOrDeleteFileIfPresent(atPath: stem.filePath)
            }
        }
    }

    private static func trashOrDeleteFileIfPresent(atPath path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func persistLocked() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let encoded = try? enc.encode(records) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Persistent Incomplete Takes Journal (Retry / Defer / Delete)

public final class IncompleteTakesJournal: @unchecked Sendable {
    private let lock = NSLock()
    private let journalFileURL: URL
    private var entriesByID: [UUID: IncompleteTakeEntry]

    public init(directoryURL: URL? = nil) {
        let dir = directoryURL ?? SetupStore.defaultApplicationSupportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.journalFileURL = dir.appendingPathComponent("incomplete_takes_journal.json", isDirectory: false)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: self.journalFileURL),
           let list = try? dec.decode([IncompleteTakeEntry].self, from: data) {
            var map: [UUID: IncompleteTakeEntry] = [:]
            for item in list {
                map[item.id] = item
            }
            self.entriesByID = map
        } else {
            self.entriesByID = [:]
        }
    }

    public var entries: [IncompleteTakeEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entriesByID.values.sorted(by: { $0.startedAt > $1.startedAt })
    }

    public func entry(forID id: UUID) -> IncompleteTakeEntry? {
        lock.lock()
        defer { lock.unlock() }
        return entriesByID[id]
    }

    public func retryableEntries(forPeerDeviceID deviceID: String) -> [IncompleteTakeEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entriesByID.values
            .filter { item in
                guard item.sourceDeviceID == deviceID else { return false }
                switch item.status {
                case .interrupted, .retrying, .failed:
                    return true
                case .deferred:
                    return false
                }
            }
            .sorted(by: { $0.startedAt < $1.startedAt })
    }

    public func upsert(_ entry: IncompleteTakeEntry) {
        lock.lock()
        entriesByID[entry.id] = entry
        persistLocked()
        lock.unlock()
    }

    public func updateTransferProgress(
        id: UUID,
        transferredBytes: Int64,
        expectedBytes: Int64? = nil,
        localPartialVideoPath: String? = nil
    ) {
        lock.lock()
        guard var current = entriesByID[id] else {
            lock.unlock()
            return
        }
        current.transferredBytes = max(0, transferredBytes)
        if let expected = expectedBytes {
            current.expectedBytes = max(0, expected)
        }
        if let localPath = localPartialVideoPath {
            current.localPartialVideoPath = localPath
        }
        entriesByID[id] = current
        persistLocked()
        lock.unlock()
    }

    @discardableResult
    public func markInterrupted(id: UUID) -> IncompleteTakeEntry? {
        mutateStatus(id: id, status: .interrupted)
    }

    @discardableResult
    public func markRetrying(id: UUID) -> IncompleteTakeEntry? {
        mutateStatus(id: id, status: .retrying)
    }

    @discardableResult
    public func markDeferred(id: UUID) -> IncompleteTakeEntry? {
        mutateStatus(id: id, status: .deferred)
    }

    @discardableResult
    public func markFailed(id: UUID, reason: String) -> IncompleteTakeEntry? {
        mutateStatus(id: id, status: .failed(reason: reason))
    }

    public func markCompletedAndRemove(id: UUID) {
        lock.lock()
        entriesByID.removeValue(forKey: id)
        persistLocked()
        lock.unlock()
    }

    public func deleteEntry(id: UUID, removePartialFiles: Bool = true) {
        lock.lock()
        let removed = entriesByID.removeValue(forKey: id)
        persistLocked()
        lock.unlock()

        guard removePartialFiles, let item = removed else { return }
        if let partialPath = item.localPartialVideoPath,
           FileManager.default.fileExists(atPath: partialPath) {
            try? FileManager.default.removeItem(atPath: partialPath)
        }
        if let audioPath = item.localMasterAudioPath,
           FileManager.default.fileExists(atPath: audioPath) {
            try? FileManager.default.removeItem(atPath: audioPath)
        }
        for stem in item.stemPaths where FileManager.default.fileExists(atPath: stem.filePath) {
            try? FileManager.default.removeItem(atPath: stem.filePath)
        }
    }

    private func mutateStatus(id: UUID, status: IncompleteTakeStatus) -> IncompleteTakeEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard var current = entriesByID[id] else { return nil }
        current.status = status
        entriesByID[id] = current
        persistLocked()
        return current
    }

    private func persistLocked() {
        let sorted = entriesByID.values.sorted(by: { $0.startedAt > $1.startedAt })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let encoded = try? enc.encode(sorted) {
            try? encoded.write(to: journalFileURL, options: .atomic)
        }
    }
}

// MARK: - Disk Free-Space Monitor

public enum DiskSpaceStatus: Codable, Equatable, Sendable {
    case healthy(availableBytes: Int64)
    case lowSpaceWarning(availableBytes: Int64, thresholdBytes: Int64)
    case criticalInsufficientSpace(availableBytes: Int64, thresholdBytes: Int64)

    public var availableBytes: Int64 {
        switch self {
        case .healthy(let b),
             .lowSpaceWarning(let b, _),
             .criticalInsufficientSpace(let b, _):
            return b
        }
    }

    public var canContinueRecording: Bool {
        if case .criticalInsufficientSpace = self {
            return false
        }
        return true
    }
}

public final class DiskSpaceMonitor: @unchecked Sendable {
    public typealias CapacityQueryClosure = @Sendable (URL) throws -> Int64

    public let warningThresholdBytes: Int64
    public let criticalStopThresholdBytes: Int64
    private let capacityQuery: CapacityQueryClosure

    public init(
        warningThresholdBytes: Int64 = 2_000_000_000,   // 2.0 GB
        criticalStopThresholdBytes: Int64 = 500_000_000, // 500 MB
        capacityQuery: CapacityQueryClosure? = nil
    ) {
        let safeCritical = max(10_000_000, criticalStopThresholdBytes)
        self.criticalStopThresholdBytes = safeCritical
        self.warningThresholdBytes = max(safeCritical, warningThresholdBytes)
        self.capacityQuery = capacityQuery ?? { url in
            try DiskSpaceMonitor.queryVolumeAvailableCapacity(at: url)
        }
    }

    public func evaluateStatus(forDirectoryURL directoryURL: URL) -> DiskSpaceStatus {
        let targetURL = Self.existingAncestorURL(for: directoryURL)
        let available = (try? capacityQuery(targetURL)) ?? 0
        if available <= criticalStopThresholdBytes {
            return .criticalInsufficientSpace(availableBytes: available, thresholdBytes: criticalStopThresholdBytes)
        } else if available <= warningThresholdBytes {
            return .lowSpaceWarning(availableBytes: available, thresholdBytes: warningThresholdBytes)
        }
        return .healthy(availableBytes: available)
    }

    public func canAccommodateTransfer(expectedBytes: Int64, inDirectoryURL directoryURL: URL) -> Bool {
        let status = evaluateStatus(forDirectoryURL: directoryURL)
        return status.availableBytes > (expectedBytes + criticalStopThresholdBytes)
    }

    public static func queryVolumeAvailableCapacity(at url: URL) throws -> Int64 {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        let values = try url.resourceValues(forKeys: keys)
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let standard = values.volumeAvailableCapacity {
            return Int64(standard)
        }
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        if let freeNumber = attrs[.systemFreeSize] as? NSNumber {
            return freeNumber.int64Value
        }
        return 0
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useTB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private static func existingAncestorURL(for url: URL) -> URL {
        var candidate = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: candidate.path) && candidate.path != "/" {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        return candidate
    }
}
