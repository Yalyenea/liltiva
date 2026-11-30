import Foundation

// Storage names are persistent data identifiers. Preserve them across the
// Liltiva rename so existing sessions, offline audio and caches stay reachable.
enum KumonePaths {
    // Some integration tests instantiate real rows, players and their shared
    // caches. Isolate their entire storage tree before any singleton opens it.
    #if DEBUG
    private static let testDirectory: URL? = {
        if let path = Bundle.main.object(forInfoDictionaryKey: "KumoneTestingDirectory") as? String {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        guard Bundle.allBundles.contains(where: { $0.bundleURL.lastPathComponent == "KumoneCoreTests.xctest" })
                || ProcessInfo.processInfo.processName == "swiftpm-testing-helper" else { return nil }
        let runs = URL(fileURLWithPath: "../../../../.tmp/unit-tests", isDirectory: true,
                       relativeTo: URL(fileURLWithPath: #filePath)).standardizedFileURL
        // Recover leftovers from interrupted runs. Never claim a caller-supplied
        // UI fixture, a symlink, or a recent directory used by another runner.
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let staleBefore = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
        if let children = try? FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: Array(keys)) {
            for child in children where UUID(uuidString: child.lastPathComponent) != nil {
                guard let info = try? child.resourceValues(forKeys: keys), info.isDirectory == true,
                      info.isSymbolicLink == false, let date = info.contentModificationDate, date < staleBefore else { continue }
                try? FileManager.default.removeItem(at: child)
            }
        }
        atexit {
            if let directory = KumonePaths.testDirectory { try? FileManager.default.removeItem(at: directory) }
        }
        return runs.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }()
    #else
    private static let testDirectory: URL? = nil
    #endif

    static var applicationSupport: URL {
        if let testDirectory { return testDirectory }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumone", isDirectory: true)
    }

    static var imageCache: URL {
        if let testDirectory { return testDirectory.appendingPathComponent("images", isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("im.missuo.Kumone/images", isDirectory: true)
    }

    static var isOfflineUITest: Bool {
        #if DEBUG
        return Bundle.main.object(forInfoDictionaryKey: "KumoneTestingDirectory") is String
            && Bundle.main.object(forInfoDictionaryKey: "KumoneOfflineUITest") as? Bool == true
        #else
        return false
        #endif
    }

    static var networkCache: URL {
        if let testDirectory { return testDirectory.appendingPathComponent("network-cache", isDirectory: true) }
        let identifier = "im.missuo.Kumone"
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true)
    }

    static var mediaCache: URL {
        if let testDirectory { return testDirectory.appendingPathComponent("media-cache", isDirectory: true) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kumone", isDirectory: true)
    }

    static var storageRoots: [URL] {
        if let testDirectory { return [testDirectory] }
        return [applicationSupport, networkCache]
    }
}
