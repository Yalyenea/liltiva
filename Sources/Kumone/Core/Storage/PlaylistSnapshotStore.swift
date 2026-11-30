import Darwin
import Foundation

struct PlaylistSnapshot: Codable {
    var detail: PlaylistDetail
    var privileges: [Int: TrackPrivilege]
    var savedAt: Date = .now

    var isComplete: Bool {
        detail.hasCompleteMembership(for: detail.tracks)
    }

    func needsBackgroundRefresh(summary: PlaylistSummary?, now: Date = .now) -> Bool {
        guard isComplete else { return true }
        if let summary {
            guard summary.trackCount == detail.trackCount, summary.name == detail.name else { return true }
            if let updated = summary.updateTime, updated > 0, detail.updateTime > 0 {
                return updated != detail.updateTime
            }
        }
        let age = now.timeIntervalSince(savedAt)
        return age < 0 || age >= 5 * 60
    }

    mutating func remove(_ ids: Set<Int>) {
        detail.removeTracks(ids)
        for id in ids { privileges[id] = nil }
    }

    mutating func replaceRecommendation(_ trackID: Int, with replacement: Track) {
        guard detail.trackIds.contains(where: { $0.id == trackID })
                || detail.tracks.contains(where: { $0.id == trackID }) else { return }
        let previousCount = detail.trackIds.count
        // Collapse only the collision created by replacing this song. Other
        // repeated playlist entries retain their original positions.
        func replacing<T>(_ entries: [T], id: (T) -> Int, with new: T) -> [T] {
            var keptReplacement = false
            return entries.compactMap { entry in
                let current = id(entry)
                guard current == trackID || current == replacement.id else { return entry }
                guard !keptReplacement else { return nil }
                keptReplacement = true
                return current == trackID ? new : entry
            }
        }
        detail.trackIds = replacing(detail.trackIds, id: { $0.id }, with: TrackIDRef(id: replacement.id))
        detail.trackCount = max(0, detail.trackCount - (previousCount - detail.trackIds.count))
        detail.tracks = replacing(detail.tracks, id: { $0.id }, with: replacement)
        privileges[trackID] = nil
        if let privilege = replacement.embeddedPrivilege { privileges[replacement.id] = privilege }
    }
}

/// Library metadata is app data, independent of evictable audio and artwork.
actor PlaylistSnapshotStore {
    static let shared = PlaylistSnapshotStore(directory: KumonePaths.applicationSupport.appendingPathComponent("playlists"))
    let directory: URL
    private let disk = SnapshotFiles()
    private var pending: [URL: (UUID, Task<Void, Never>)] = [:]
    private var refreshes: [URL: (token: UUID, background: Bool)] = [:]
    private var foregroundRefreshes: [URL: Set<UUID>] = [:]
    private var removedTracks: [URL: Set<Int>] = [:]
    private var recommendationReplacements: [URL: [Int: Track]] = [:]

    init(directory: URL) {
        self.directory = directory
    }

    // Register each operation before suspending. A mutation and its read/write
    // are one transaction for this URL, while other playlists can make progress.
    private func withFile<T>(_ url: URL, _ operation: @escaping (SnapshotFiles) throws -> T) async throws -> T {
        let previous = pending[url]?.1
        let task = Task.detached(priority: Task.currentPriority) { [disk] in
            await previous?.value
            return try operation(disk)
        }
        let id = UUID()
        pending[url] = (id, Task { _ = await task.result })
        defer { if pending[url]?.0 == id { pending[url] = nil } }
        return try await task.value
    }

    func load(id: Int, scope: String, cacheResult: Bool = true) async -> PlaylistSnapshot? {
        let url = file(id: id, scope: scope)
        return try? await withFile(url) { $0.load(id: id, at: url, cacheResult: cacheResult) }
    }

    /// An opened playlist takes priority over a background library refresh.
    func beginRefresh(id: Int, scope: String, background: Bool) -> UUID? {
        let url = file(id: id, scope: scope)
        if background, foregroundRefreshes[url]?.isEmpty == false { return nil }
        let token = UUID()
        if !background { foregroundRefreshes[url, default: []].insert(token) }
        refreshes[url] = (token, background)
        removedTracks[url] = []
        recommendationReplacements[url] = [:]
        return token
    }

    func isCurrent(id: Int, scope: String, token: UUID) -> Bool {
        refreshes[file(id: id, scope: scope)]?.token == token
    }

    func finishRefresh(id: Int, scope: String, token: UUID) {
        let url = file(id: id, scope: scope)
        foregroundRefreshes[url]?.remove(token)
        if foregroundRefreshes[url]?.isEmpty == true { foregroundRefreshes[url] = nil }
        guard refreshes[url]?.token == token else { return }
        refreshes[url] = nil
        removedTracks[url] = nil
        recommendationReplacements[url] = nil
    }

    func save(_ snapshot: PlaylistSnapshot, scope: String, token: UUID) async throws {
        let url = file(id: snapshot.detail.id, scope: scope)
        guard let refresh = refreshes[url], refresh.token == token else { return }
        let replacements = recommendationReplacements[url] ?? [:]
        let removed = removedTracks[url] ?? []
        try await withFile(url) { disk in
            var snapshot = snapshot
            for (id, replacement) in replacements { snapshot.replaceRecommendation(id, with: replacement) }
            if !removed.isEmpty { snapshot.remove(removed) }
            try disk.write(snapshot, to: url, cacheResult: !refresh.background)
        }
    }

    func remove(trackID: Int, playlistID: Int, scope: String) async throws {
        let url = file(id: playlistID, scope: scope)
        if refreshes[url] != nil { removedTracks[url, default: []].insert(trackID) }
        try await withFile(url) { disk in
            guard var snapshot = disk.load(id: playlistID, at: url) else { return }
            snapshot.remove([trackID])
            try disk.write(snapshot, to: url)
        }
    }

    func replaceRecommendation(trackID: Int, with replacement: Track, playlistID: Int, scope: String) async throws {
        let url = file(id: playlistID, scope: scope)
        if refreshes[url] != nil {
            for (id, previous) in recommendationReplacements[url] ?? [:] where previous.id == trackID {
                recommendationReplacements[url]?[id] = replacement
            }
            recommendationReplacements[url, default: [:]][trackID] = replacement
        }
        try await withFile(url) { disk in
            guard var snapshot = disk.load(id: playlistID, at: url) else { return }
            snapshot.replaceRecommendation(trackID, with: replacement)
            try disk.write(snapshot, to: url)
        }
    }

    private func file(id: Int, scope: String) -> URL {
        directory.appendingPathComponent(OfflineMetadataStore.key(scope), isDirectory: true)
            .appendingPathComponent("\(id).json")
    }
}

// NSCache handles concurrent entries. The store serializes all access to an
// individual URL, including the version check and atomic disk replacement.
private final class SnapshotFiles: @unchecked Sendable {
    private struct FileVersion: Equatable {
        let fileNumber: UInt64
        let modifiedAt: Date
        let bytes: Int

        init?(at url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let fileNumber = attributes[.systemFileNumber] as? UInt64,
                  let modifiedAt = attributes[.modificationDate] as? Date,
                  let bytes = attributes[.size] as? Int else { return nil }
            self.fileNumber = fileNumber
            self.modifiedAt = modifiedAt
            self.bytes = bytes
        }
    }
    private final class CachedSnapshot {
        let value: PlaylistSnapshot
        let fileVersion: FileVersion

        init(_ value: PlaylistSnapshot, fileVersion: FileVersion) {
            self.value = value
            self.fileVersion = fileVersion
        }
    }
    private let recentSnapshots = NSCache<NSURL, CachedSnapshot>()
    private let maximumCachedBytes = 24 * 1024 * 1024

    init() {
        recentSnapshots.countLimit = 2
        recentSnapshots.totalCostLimit = maximumCachedBytes
    }

    func load(id: Int, at url: URL, cacheResult: Bool = true) -> PlaylistSnapshot? {
        let key = url as NSURL
        let cached = recentSnapshots.object(forKey: key)
        let version = cacheResult || cached != nil ? FileVersion(at: url) : nil
        if let cached {
            if cached.fileVersion == version { return cached.value }
            // The file can disappear or be atomically replaced after a cache hit.
            recentSnapshots.removeObject(forKey: key)
        }
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? Self.decode(data),
              snapshot.detail.id == id else { return nil }
        if cacheResult, version == FileVersion(at: url) { cache(snapshot, at: key, version: version) }
        return snapshot
    }

    // Earlier versions stored plain JSON at the same URL. The magic selects
    // the on-disk schema without rewriting files during an offline read.
    private static let magic = Data("LPS1".utf8)
    private struct Archive: Codable {
        var detail: PlaylistDetail
        var privileges: [TrackPrivilege]
        var savedAt: Date
    }

    private static func decode(_ data: Data) throws -> PlaylistSnapshot {
        guard data.starts(with: magic) else {
            return try JSONDecoder().decode(PlaylistSnapshot.self, from: data)
        }
        let payload = data.dropFirst(magic.count)
        let json = try (payload as NSData).decompressed(using: .lzfse) as Data
        let archive = try JSONDecoder().decode(Archive.self, from: json)
        let privileges = Dictionary(archive.privileges.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return PlaylistSnapshot(detail: archive.detail, privileges: privileges, savedAt: archive.savedAt)
    }

    func write(_ snapshot: PlaylistSnapshot, to url: URL, cacheResult: Bool = true) throws {
        try DownloadFileProtection.prepareDirectory(url.deletingLastPathComponent())
        let archive = Archive(detail: snapshot.detail, privileges: Array(snapshot.privileges.values), savedAt: snapshot.savedAt)
        let encoder = JSONEncoder()
        encoder.userInfo[Track.compactSnapshotCoding] = true
        let json = try encoder.encode(archive)
        let payload = try (json as NSData).compressed(using: .lzfse) as Data
        let data = Self.magic + payload
        // Capture the version of our own inode before publishing it. An
        // external replacement just after rename must invalidate this value.
        let staged = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .withoutOverwriting)
        try DownloadFileProtection.protect(staged)
        let version = FileVersion(at: staged)
        guard rename(staged.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        // A library-wide refresh updates existing entries without displacing
        // the playlists in use on the detail page or during playback.
        let key = url as NSURL
        if cacheResult || recentSnapshots.object(forKey: key) != nil {
            cache(snapshot, at: key, version: version)
        }
    }

    private func cache(_ snapshot: PlaylistSnapshot, at key: NSURL, version: FileVersion?) {
        guard let version else {
            recentSnapshots.removeObject(forKey: key)
            return
        }
        // Approximate array, dictionary, artist and string backing storage.
        // Encoded bytes have already been released and are not resident here.
        let cost = snapshot.detail.tracks.count * (MemoryLayout<Track>.stride + 256)
            + snapshot.detail.trackIds.count * MemoryLayout<TrackIDRef>.stride
            + snapshot.privileges.count * (MemoryLayout<Int>.stride + MemoryLayout<TrackPrivilege>.stride)
        if cost <= maximumCachedBytes {
            recentSnapshots.setObject(CachedSnapshot(snapshot, fileVersion: version), forKey: key, cost: cost)
        } else {
            recentSnapshots.removeObject(forKey: key)
        }
    }
}
