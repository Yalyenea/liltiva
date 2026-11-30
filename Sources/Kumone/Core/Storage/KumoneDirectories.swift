import Foundation

/// The app's on-disk homes, so every store spells the `Kumone/…` folder once.
/// Keep this directory after rebranding; saved playback URLs also refer to it.
enum KumoneDirectories {
    /// `~/Library/Application Support/Kumone/<sub>`, created on first use.
    static func applicationSupport(_ sub: String? = nil) -> URL {
        directory(in: KumonePaths.applicationSupport, sub: sub)
    }

    /// `~/Library/Caches/Kumone/<sub>`, created on first use.
    static func caches(_ sub: String? = nil) -> URL {
        directory(in: KumonePaths.mediaCache, sub: sub)
    }

    private static func directory(in base: URL, sub: String?) -> URL {
        let url = sub.map { base.appendingPathComponent($0, isDirectory: true) } ?? base
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
