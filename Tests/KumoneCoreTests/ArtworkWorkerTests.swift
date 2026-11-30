import AppKit
import CryptoKit
import Foundation
import Testing
@testable import KumoneCore

@Suite("Artwork workers")
struct ArtworkWorkerTests {
    // Hold actual decode calls on the worker threads so the test observes
    // overlap and the ceiling directly, independent of image size or timing.
    private final class Decoder: @unchecked Sendable {
        private let condition = NSCondition()
        private var running = 0
        private var peak = 0
        private var released = false

        var maximum: Int { condition.withLock { peak } }

        func decode(_ data: Data, limit: Int) -> CGImage? {
            condition.lock()
            running += 1
            peak = max(peak, running)
            let deadline = Date().addingTimeInterval(10)
            while !released && condition.wait(until: deadline) {}
            running -= 1
            condition.unlock()
            return NSBitmapImageRep(data: data)?.cgImage
        }

        func release() {
            condition.withLock {
                released = true
                condition.broadcast()
            }
        }
    }

    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5XkAAAAASUVORK5CYII=")!
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".tmp/image-workers-\(UUID())")
    }

    @Test func fourWorkersDecodeConcurrentlyAndDropCancelledResults() async throws {
        let root = directory
        defer { try? FileManager.default.removeItem(at: root) }
        let decoder = Decoder()
        defer { decoder.release() }
        let bytes = png
        let cache = ImageCache(directory: root, decodePixels: { decoder.decode($0, limit: $1) }, offlineArtwork: { _ in bytes })
        let urls = (0..<8).map { URL(string: "https://fixture.test/\($0)")! }
        let tasks = urls.map { url in Task { await cache.cgImage(for: url) } }
        for _ in 0..<400 where decoder.maximum < 4 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(decoder.maximum == 4)

        // ImageIO itself does not accept a cancellation token. A decoder
        // already in progress must never retain its output for an absent row.
        for task in tasks.prefix(7) { task.cancel() }
        for task in tasks.prefix(7) { #expect(await task.value == nil) }
        decoder.release()
        let remaining = try #require(await tasks[7].value)
        #expect(cache.cachedCGImage(for: urls[7]) === remaining)
        #expect(urls.prefix(7).allSatisfy { cache.cachedCGImage(for: $0) == nil })
        #expect(decoder.maximum == 4)
    }

    @Test func newSubscriberGetsPixelsWhileThePreviousSubscriberCancels() async throws {
        let root = directory
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = png
        let (decodes, started) = AsyncStream<Void>.makeStream()
        var events = decodes.makeAsyncIterator()
        let decoder = Decoder()
        defer { decoder.release() }
        let cache = ImageCache(directory: root, decodePixels: { data, limit in
            started.yield(())
            return decoder.decode(data, limit: limit)
        }, offlineArtwork: { _ in bytes })
        let url = URL(string: "https://fixture.test/shared")!
        let previous = Task { await cache.cgImage(for: url) }
        _ = await events.next()
        // Both orders are valid: join the live decode, or start a fresh one
        // after the final cancellation. The surviving subscriber needs pixels.
        let current = Task { await cache.cgImage(for: url) }
        previous.cancel()
        decoder.release()
        #expect(await previous.value == nil)
        let result = try #require(await current.value)
        #expect(cache.cachedCGImage(for: url) === result)
    }

    enum OldestEntry: CaseIterable { case intact, missing, replacedByDirectory }

    @Test(arguments: OldestEntry.allCases)
    func initialScanDefersEvictionAndRetiresFailedEntries(oldest: OldestEntry) throws {
        let root = directory
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let untouched = root.appendingPathComponent("user-notes")
        try png.write(to: untouched)
        let urls = (0..<3).map { URL(string: "https://fixture.test/\($0)")! }
        let files = urls.map { url in
            let hash = Insecure.MD5.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
            return root.appendingPathComponent(hash)
        }
        for (i, file) in files.enumerated() {
            try png.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i))], ofItemAtPath: file.path)
        }
        // Two files fit even after reclaiming the ten-percent headroom.
        let queue = DispatchQueue(label: "tests.artwork.prune")
        let disk = ArtworkDiskCache(directory: root, capacity: png.count * 5 / 2, pruneQueue: queue)
        queue.suspend()
        do {
            defer { queue.resume() }
            #expect(disk.snapshot().files == Set(files.map(\.lastPathComponent)))
            #expect(FileManager.default.fileExists(atPath: files[0].path))
            if oldest != .intact {
                try FileManager.default.removeItem(at: files[0])
                if oldest == .replacedByDirectory {
                    try FileManager.default.createDirectory(at: files[0], withIntermediateDirectories: false)
                }
            }
        }
        queue.sync {}
        #expect(disk.snapshot().files == Set(files.dropFirst().map(\.lastPathComponent)))
        #expect(FileManager.default.fileExists(atPath: files[0].path) == (oldest == .replacedByDirectory))
        #expect(try Data(contentsOf: untouched) == png)
    }

    @Test func firstWriteCreatesDirectoriesAndClearRemovesAbandonedStagingFiles() throws {
        let root = directory
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheDirectory = root.appendingPathComponent("images")
        let disk = ArtworkDiskCache(directory: cacheDirectory, capacity: png.count * 2)
        let name = String(repeating: "a", count: 32)
        disk.write(png, name: name, generation: 0, isNeeded: { true })
        #expect(disk.read(name) == png)
        let orphan = root.appendingPathComponent(".artwork-images-\(UUID())")
        let legacy = root.appendingPathComponent(".artwork-\(UUID())")
        let unrelated = root.appendingPathComponent(".artwork-other-\(UUID())")
        for file in [orphan, legacy, unrelated] { try png.write(to: file) }
        try disk.clear(generation: 1)
        #expect(disk.snapshot().files.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        // A custom cache cannot claim unscoped staging files in a shared parent.
        #expect(try Data(contentsOf: legacy) == png)
        #expect(try Data(contentsOf: unrelated) == png)
    }

    @Test func protectedArtworkRemainsReadableAndCountsTowardCapacity() throws {
        let root = directory
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let protected = root.appendingPathComponent(String(repeating: "a", count: 32))
        // An immutable file cannot be unlinked even by its owning user.
        try (png + png).write(to: protected)
        try manager.setAttributes([.immutable: true], ofItemAtPath: protected.path)
        defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: protected.path) }
        let queue = DispatchQueue(label: "tests.artwork.protected")
        let disk = ArtworkDiskCache(directory: root, capacity: png.count, pruneQueue: queue)
        _ = disk.snapshot()
        queue.sync {}
        #expect(disk.snapshot().files == [protected.lastPathComponent])
        #expect(disk.read(protected.lastPathComponent) == png + png)
        let fresh = String(repeating: "b", count: 32)
        disk.write(png, name: fresh, generation: 0, isNeeded: { true })
        queue.sync {}
        #expect(disk.snapshot().files == [protected.lastPathComponent])
        #expect(disk.read(fresh) == nil)
        #expect(try disk.usage().bytes == Int64(png.count * 2))
    }
}
