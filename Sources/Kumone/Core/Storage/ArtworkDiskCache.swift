import Darwin
import Foundation

/// Image data is read and staged concurrently. Only the directory index and
/// final renames share a lock, so clear cannot race an older request's commit.
final class ArtworkDiskCache: @unchecked Sendable {
    struct Revision: Equatable {
        let inode: ino_t
        let seconds: time_t
        let nanoseconds: Int
        let statusSeconds: time_t
        let statusNanoseconds: Int
    }

    private struct Entry: Equatable {
        var lastUse: Date
        let bytes: Int
    }

    let directory: URL
    private let capacity: Int
    private let lock = NSLock()
    private let pruneQueue: DispatchQueue
    private var pruning = false
    private var generation: UInt64 = 0
    private var revision: Revision?
    private var filenames = Set<String>()
    private var entries: [String: Entry] = [:]
    private var blockedEvictions = Set<String>()
    private var bytes = 0

    init(directory: URL, capacity: Int,
         pruneQueue: DispatchQueue = DispatchQueue(label: "Liltiva.Artwork.Prune", qos: .background)) {
        self.directory = directory
        self.capacity = capacity
        self.pruneQueue = pruneQueue
    }

    func directoryRevision() -> Revision? {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return Revision(inode: info.st_ino, seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec,
                        statusSeconds: info.st_ctimespec.tv_sec, statusNanoseconds: info.st_ctimespec.tv_nsec)
    }

    /// Return a copy-on-write snapshot. A whole variant search takes one
    /// directory stat, regardless of the number of missing artwork sizes.
    func snapshot() -> (files: Set<String>, revision: Revision?) {
        lock.withLock {
            refreshIndex()
            return (filenames, revision)
        }
    }

    func read(_ name: String) -> Data? {
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let now = Date()
        let updateDate = lock.withLock {
            guard let previous = entries[name]?.lastUse else { return false }
            entries[name]?.lastUse = now
            return floor(now.timeIntervalSince1970 / 3_600) != floor(previous.timeIntervalSince1970 / 3_600)
        }
        if updateDate {
            try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        return data
    }

    func write(_ data: Data, name: String, generation: UInt64, isNeeded: () -> Bool) {
        guard data.count <= capacity,
              (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else { return }
        // Use a sibling on the same volume: staging must not invalidate the
        // directory's name index or become visible to readers before commit.
        let staged = directory.deletingLastPathComponent().appendingPathComponent(stagingPrefix + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        guard (try? data.write(to: staged, options: .withoutOverwriting)) != nil else { return }
        lock.withLock {
            guard self.generation == generation else { return }
            refreshIndex()
            guard revision != nil, isNeeded(), rename(staged.path, directory.appendingPathComponent(name).path) == 0 else { return }
            bytes += data.count - (entries[name]?.bytes ?? 0)
            entries[name] = Entry(lastUse: Date(), bytes: data.count)
            filenames.insert(name)
            blockedEvictions.remove(name)
            revision = directoryRevision()
            schedulePruneIfNeeded()
        }
    }

    /// Rebuild only after an external directory mutation. Prefetched metadata
    /// also seeds the LRU for artwork created by earlier app versions.
    private func refreshIndex() {
        var current = directoryRevision()
        if current == nil {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            current = directoryRevision()
        }
        guard current != revision || current == nil else { return }
        blockedEvictions.removeAll()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard current != nil, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
            revision = nil
            filenames.removeAll()
            entries.removeAll()
            bytes = 0
            return
        }
        var next: [String: Entry] = [:]
        var total = 0
        for file in files {
            let name = file.lastPathComponent
            guard name.utf8.count == 32, name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true, let size = info.fileSize else { continue }
            let lastUse = max(info.contentModificationDate ?? .distantPast, entries[name]?.lastUse ?? .distantPast)
            next[name] = Entry(lastUse: lastUse, bytes: size)
            total += size
        }
        entries = next
        filenames = Set(next.keys)
        bytes = total
        revision = current
        schedulePruneIfNeeded()
    }

    /// Called with the index lock held. One background pass also covers writes
    /// arriving while it sorts, without keeping readers behind a batch of unlinks.
    private func schedulePruneIfNeeded() {
        guard bytes > capacity, blockedEvictions.count < entries.count, !pruning else { return }
        pruning = true
        pruneQueue.async { self.prune() }
    }

    private func prune() {
        let (candidates, generation) = {
            let (snapshot, blocked, generation) = lock.withLock {
                (bytes > capacity ? entries : [:], blockedEvictions, self.generation)
            }
            let candidates = snapshot.lazy.filter { !blocked.contains($0.key) }.sorted { $0.value.lastUse < $1.value.lastUse }
            return (candidates, generation)
        }()
        let target = capacity - capacity / 10
        for (name, entry) in candidates {
            let finished = lock.withLock {
                guard self.generation == generation, bytes > target else { return true }
                // A concurrent hit or replacement makes this LRU candidate stale.
                guard entries[name] == entry else { return false }
                let knownRevision = revision == directoryRevision()
                let path = directory.appendingPathComponent(name).path
                if unlink(path) != 0, errno != ENOENT {
                    var info = stat()
                    let exists = lstat(path, &info) == 0
                    if exists ? info.st_mode & S_IFMT == S_IFREG : errno != ENOENT {
                        // A protected file still consumes space and is readable. Retry
                        // only after a directory rescan or a successful replacement.
                        blockedEvictions.insert(name)
                        return false
                    }
                }
                bytes -= entry.bytes
                entries.removeValue(forKey: name)
                filenames.remove(name)
                if knownRevision { revision = directoryRevision() }
                return false
            }
            if finished { break }
        }
        lock.withLock {
            pruning = false
            schedulePruneIfNeeded()
        }
    }

    private var stagingPrefix: String { ".artwork-" + directory.lastPathComponent + "-" }

    func clear(generation: UInt64) throws {
        try lock.withLock {
            self.generation = generation
            let manager = FileManager.default
            if manager.fileExists(atPath: directory.path) {
                let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard info.isDirectory == true, info.isSymbolicLink != true else { throw OfflineAudioError.invalidResource }
                try manager.removeItem(at: directory)
            }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            // A killed process can leave staged siblings behind. Match UUIDs
            // exactly so sibling caches and unrelated hidden files are preserved.
            let parent = directory.deletingLastPathComponent()
            let ownsLegacyStaging = directory.standardizedFileURL == KumonePaths.imageCache.standardizedFileURL
            for name in try manager.contentsOfDirectory(atPath: parent.path) {
                let prefix = name.hasPrefix(stagingPrefix) ? stagingPrefix : ".artwork-"
                guard (prefix == stagingPrefix || ownsLegacyStaging), name.hasPrefix(prefix),
                      UUID(uuidString: String(name.dropFirst(prefix.count))) != nil else { continue }
                if unlink(parent.appendingPathComponent(name).path) != 0, errno != ENOENT {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            revision = directoryRevision()
            entries.removeAll()
            filenames.removeAll()
            blockedEvictions.removeAll()
            bytes = 0
        }
    }

    func usage() throws -> CacheUsage {
        try lock.withLock {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            return CacheUsage(bytes: files.reduce(Int64(0)) {
                $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            })
        }
    }
}
