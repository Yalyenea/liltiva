import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import QuartzCore
import SwiftUI

/// Two-tier (memory + disk) image cache with in-flight request coalescing.
actor ImageCache {
    static let shared = ImageCache()
    typealias CachedImageHandler = @MainActor @Sendable (PlatformImage) -> Void

    private static let artworkSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        // Successful responses already have an atomic, URL-keyed disk copy.
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private nonisolated(unsafe) let memory = NSCache<NSString, DecodedImage>()
    private let memoryPressure: DispatchSourceMemoryPressure
    nonisolated let directory: URL
    private let directoryPath: String
    private let session: URLSession
    private let offlineArtwork: @Sendable (URL) async -> Data?
    private var generation: UInt64 = 0
    private var artworkRevision: UInt64 = 0
    private var memoryRetentionEnabled = true
    private var memoryGeneration: UInt64 = 0
    private final class DecodedImage {
        let image: PlatformImage
        let byteCount: Int
        let extent: Int

        init(_ pixels: CGImage) {
            image = PlatformImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
            byteCount = pixels.bytesPerRow * pixels.height
            extent = max(pixels.width, pixels.height)
        }
    }

    private struct Request {
        let generation: UInt64
        let task: Task<DecodedImage?, Never>
    }

    private struct DirectoryRevision: Equatable {
        let inode: ino_t
        let modifiedSeconds: time_t
        let modifiedNanoseconds: Int
        let statusSeconds: time_t
        let statusNanoseconds: Int
    }

    private var inflight: [String: Request] = [:]

    init(directory: URL = KumonePaths.imageCache, session: URLSession = ImageCache.artworkSession,
         offlineArtwork: @escaping @Sendable (URL) async -> Data? = { await ImageCache.loadOfflineArtwork(for: $0) }) {
        self.directory = directory
        directoryPath = directory.path
        self.session = session
        self.offlineArtwork = offlineArtwork
        // Keep many small row thumbnails, but bound decoded cover storage.
        // Disk originals remain available when an evicted cover is revisited.
        memory.countLimit = 2_000
        memory.totalCostLimit = 24 * 1024 * 1024
        let cache = memory
        memoryPressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility))
        memoryPressure.setEventHandler { cache.removeAllObjects() }
        memoryPressure.resume()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { memoryPressure.cancel() }

    private static func loadOfflineArtwork(for url: URL) async -> Data? {
        guard let scope = await MainActor.run(body: { AccountStore.shared.offlineScope }) else { return nil }
        return await OfflineMetadataStore.shared.artwork(url: url, scope: scope)
    }

    /// Use local artwork when it supplies the requested pixels. Surface
    /// smaller previews while fetching the full requested resolution.
    func image(for url: URL, onCachedImage: CachedImageHandler? = nil) async -> PlatformImage? {
        let address = url.absoluteString
        let memoryKey = address as NSString
        if let cached = memory.object(forKey: memoryKey) {
            return cached.image
        }
        guard !Task.isCancelled else { return nil }
        let key = Self.cacheKey(for: address)
        let limit = Self.thumbnailLimit(for: url)
        let requestGeneration = generation
        let requestMemoryGeneration = memoryGeneration
        let fileURL = directory.appendingPathComponent(key)
        let previewRevision = artworkRevision
        let previewDirectoryRevision: DirectoryRevision?
        let noVariantFound: Bool
        weak var displayedPreview: PlatformImage?
        do {
            let diskHit = inflight[key] == nil ? diskImage(at: fileURL, limit: limit) : nil
            previewDirectoryRevision = diskHit == nil ? directoryRevision() : nil
            let variant = diskHit == nil ? cachedVariant(for: url, limit: limit) : (decoded: nil, existingFile: false)
            if let decoded = diskHit ?? variant.decoded.flatMap({ $0.extent >= limit ? $0 : nil }) {
                if memoryRetentionEnabled {
                    memory.setObject(decoded, forKey: memoryKey, cost: decoded.byteCount)
                }
                // Publish the local hit before yielding so another view can
                // reuse its pixels instead of decoding the same cover again.
                if let onCachedImage { await onCachedImage(decoded.image) }
                return Task.isCancelled ? nil : decoded.image
            }
            noVariantFound = variant.decoded == nil && !variant.existingFile
            if let onCachedImage, let preview = variant.decoded?.image {
                displayedPreview = preview
                await onCachedImage(preview)
            }
        }
        guard !Task.isCancelled else { return nil }
        // Delivering the preview hops to MainActor; another caller may have
        // completed the exact request while this actor was suspended.
        if let cached = memory.object(forKey: memoryKey) { return cached.image }
        let result: DecodedImage?
        if let existing = inflight[key], existing.generation == generation {
            result = await existing.task.value
        } else {
            let task = Task<DecodedImage?, Never> { [self] in
                // Another request could have written the file during the
                // preview callback and then had its memory entry evicted.
                if artworkRevision != previewRevision, let image = diskImage(at: fileURL, limit: limit) {
                    return image
                }
                if let data = await offlineArtwork(url),
                   let image = Self.decode(data, limit: limit) { return image }
                guard let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                      let image = Self.decode(data, limit: limit) else { return nil }
                if generation == requestGeneration {
                    try? data.write(to: fileURL, options: .atomic)
                    artworkRevision &+= 1
                }
                return image
            }
            if generation == requestGeneration {
                inflight[key] = Request(generation: requestGeneration, task: task)
            }
            result = await task.value
            if inflight[key]?.generation == requestGeneration { inflight[key] = nil }
            if generation == requestGeneration, memoryRetentionEnabled,
               memoryGeneration == requestMemoryGeneration, let result {
                memory.setObject(result, forKey: memoryKey, cost: result.byteCount)
                artworkRevision &+= 1
            }
        }
        // Do not store a smaller fallback under the requested size: a later
        // online request must still be able to fetch the full-resolution image.
        if let result { return result.image }
        // The view owns preview pixels. A finished load can reuse them while
        // the cache contents are unchanged without keeping them alive.
        if artworkRevision == previewRevision, let previewDirectoryRevision,
           previewDirectoryRevision == directoryRevision() {
            if let displayedPreview { return displayedPreview }
            if noVariantFound { return nil }
        }
        return cachedVariant(for: url, limit: limit).decoded?.image
    }

    private func diskImage(at file: URL, limit: Int) -> DecodedImage? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return Self.decode(data, limit: limit)
    }

    private static func thumbnailLimit(for url: URL) -> Int {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "param" })?.value else { return 1_024 }
        let dimensions = value.split(separator: "y", omittingEmptySubsequences: false)
        guard dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
              width > 0, height > 0 else { return 1_024 }
        // Covers have no full-resolution editing use in this app. Preserve
        // Retina artwork while preventing oversized URLs from allocating originals.
        return min(max(width, height), 2_048)
    }

    /// A CDN size hint is not a decode limit: offline artwork and older cache
    /// variants can contain the original cover. Decode thumbnails on this
    /// actor before SwiftUI displays them, with a bounded pixel allocation.
    private static func decode(_ data: Data, limit: Int) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        return DecodedImage(image)
    }

    private static func preview(_ decoded: DecodedImage, limit: Int) -> DecodedImage? {
        guard decoded.extent > limit else { return decoded }
        guard let pixels = decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = max(1, pixels.width * limit / decoded.extent)
        let height = max(1, pixels.height * limit / decoded.extent)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let thumbnail = context.makeImage() else { return nil }
        return DecodedImage(thumbnail)
    }

    private static let variantSizes = [1024, 768, 640, 512, 400, 384, 320, 256, 160, 128, 120, 96, 80, 64, 48]
        .map { "\($0)y\($0)" }

    private func cachedVariant(for url: URL, limit: Int) -> (decoded: DecodedImage?, existingFile: Bool) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, items.contains(where: { $0.name == "param" }) else { return (nil, false) }
        let otherItems = items.filter { $0.name != "param" }
        components.queryItems = otherItems.isEmpty ? nil : otherItems
        let fragment = components.percentEncodedFragment.map { "#" + $0 } ?? ""
        components.fragment = nil
        guard let base = components.url?.absoluteString else { return (nil, false) }
        let prefix = base + (otherItems.isEmpty ? "?param=" : "&param=")
        let requested = url.absoluteString
        var existingFile = false
        // Sizes used by app surfaces, including existing on-disk caches from
        // before cross-size fallback. Serialize the rest of the URL only once.
        if let original = cachedVariant(at: base + fragment, limit: limit, existingFile: &existingFile) {
            return (original, existingFile)
        }
        for size in Self.variantSizes {
            let candidate = prefix + size + fragment
            guard candidate != requested else { continue }
            if let image = cachedVariant(at: candidate, limit: limit, existingFile: &existingFile) {
                return (image, existingFile)
            }
        }
        return (nil, existingFile)
    }

    private func cachedVariant(at address: String, limit: Int, existingFile: inout Bool) -> DecodedImage? {
        if let image = memory.object(forKey: address as NSString),
           let preview = Self.preview(image, limit: limit) { return preview }
        let key = Self.cacheKey(for: address)
        let path = directoryPath + "/" + key
        // Avoid creating a file URL and a Foundation read error for each
        // absent size while looking for an older on-disk variant.
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        existingFile = true
        return diskImage(at: URL(fileURLWithPath: path, isDirectory: false), limit: limit)
    }

    private func directoryRevision() -> DirectoryRevision? {
        // A second process can add artwork while this request waits. Reuse
        // the search only while the directory and its entries are unchanged.
        var info = stat()
        guard stat(directoryPath, &info) == 0 else { return nil }
        return DirectoryRevision(inode: info.st_ino,
                                 modifiedSeconds: info.st_mtimespec.tv_sec,
                                 modifiedNanoseconds: info.st_mtimespec.tv_nsec,
                                 statusSeconds: info.st_ctimespec.tv_sec,
                                 statusNanoseconds: info.st_ctimespec.tv_nsec)
    }

    func usage() throws -> CacheUsage {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = files.reduce(Int64(0)) { total, file in
            total + Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return CacheUsage(bytes: bytes)
    }

    /// Existing views may finish loading their image, but requests started
    /// before the clear cannot refill either disk or memory caches afterwards.
    func clear() throws {
        generation += 1
        artworkRevision &+= 1
        inflight.removeAll()
        memory.removeAllObjects()
        if FileManager.default.fileExists(atPath: directory.path) {
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw OfflineAudioError.invalidResource }
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Active views own their pixels; evict unused covers before another
    /// full-window surface allocates its rendering buffers. Earlier requests
    /// must not immediately fill the memory cache again.
    func trimMemory() {
        memoryGeneration += 1
        memory.removeAllObjects()
    }

    /// Keep shared loads and disk files available while browsing is covered
    /// or the window is hidden, without retaining their decoded images.
    func setMemoryRetentionEnabled(_ enabled: Bool) {
        guard memoryRetentionEnabled != enabled else { return }
        memoryRetentionEnabled = enabled
        // Loads started before hiding or while hidden must not refill memory
        // when they finish after the window returns.
        memoryGeneration += 1
        if !enabled {
            memory.removeAllObjects()
        }
    }

    /// Synchronous in-memory lookup — safe off the actor (`NSCache` is
    /// thread-safe). Returns nil unless the image is resident in memory; use
    /// `image(for:)` for disk/network loads.
    nonisolated func cachedImage(for url: URL) -> PlatformImage? {
        // Hashing is only necessary for disk filenames, not hot row lookups.
        memory.object(forKey: url.absoluteString as NSString)?.image
    }

    private static let hex = Array("0123456789abcdef".utf8)

    private static func cacheKey(for address: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(address.utf8))
        // Keep the existing filenames while avoiding a formatter per byte.
        return String(unsafeUninitializedCapacity: 32) { bytes in
            for (index, byte) in digest.enumerated() {
                bytes[index * 2] = hex[Int(byte >> 4)]
                bytes[index * 2 + 1] = hex[Int(byte & 0xf)]
            }
            return 32
        }
    }
}

/// Keep pixels bound to their source, even while SwiftUI reuses a view for a
/// different URL or a cancelled request finishes after the next one starts.
struct CachedImageState {
    private(set) var url: URL?
    private var image: PlatformImage?

    init(url: URL? = nil, image: PlatformImage? = nil) {
        self.url = url
        self.image = image
    }

    func image(for url: URL?) -> PlatformImage? {
        guard let url, self.url == url else { return nil }
        return image
    }

    mutating func finish(_ image: PlatformImage?, for url: URL) {
        guard self.url == url else { return }
        self.image = image
    }
}

/// Browsing covers can be released once the playback page finishes covering them.
enum CachedImageScope {
    case window
    case browsing
}

private struct CachedImageScopeKey: EnvironmentKey {
    static let defaultValue = CachedImageScope.window
}

extension EnvironmentValues {
    var cachedImageScope: CachedImageScope {
        get { self[CachedImageScopeKey.self] }
        set { self[CachedImageScopeKey.self] = newValue }
    }
}

/// Own decoded pixels outside SwiftUI's hidden-window update cycle.
@MainActor
final class CachedImageStorage: ObservableObject {
    // Pixels are rendered by the native layer. Publishing their arrival to
    // SwiftUI would lay out a scrolling card again without changing its size.
    fileprivate let pixelState: CurrentValueSubject<CachedImageState, Never>
    var state: CachedImageState { pixelState.value }
    @Published private(set) var isOnScreen: Bool
    private(set) var generation: UInt64 = 0
    private var visibilitySubscription: AnyCancellable?
    private var windowAllowsDisplay: Bool
    private var isPresented: Bool

    init(url: URL?, scope: CachedImageScope = .window, visibility: MainWindowVisibility? = nil,
         initiallyPresented: Bool = true) {
        let visibility = visibility ?? .shared
        let windowAllowsDisplay = visibility.isOnScreen && (scope == .window || visibility.isBrowsingVisible)
        self.windowAllowsDisplay = windowAllowsDisplay
        isPresented = initiallyPresented
        let onScreen = windowAllowsDisplay && initiallyPresented
        isOnScreen = onScreen
        pixelState = CurrentValueSubject(onScreen
            ? CachedImageState(url: url, image: url.flatMap { ImageCache.shared.cachedImage(for: $0) })
            : CachedImageState())
        visibilitySubscription = visibility.$isOnScreen
            .combineLatest(visibility.$isBrowsingVisible)
            .map { onScreen, browsing in onScreen && (scope == .window || browsing) }
            .removeDuplicates()
            .sink { [weak self] windowAllowsDisplay in
                guard let self else { return }
                self.windowAllowsDisplay = windowAllowsDisplay
                self.updateOnScreen()
            }
    }

    func setPresented(_ presented: Bool) {
        guard presented != isPresented else { return }
        isPresented = presented
        updateOnScreen()
    }

    private func updateOnScreen() {
        let onScreen = windowAllowsDisplay && isPresented
        guard onScreen != isOnScreen else { return }
        if !onScreen {
            // A quick hide and return can land in one SwiftUI update. The
            // generation changes the task ID and invalidates old results.
            generation += 1
        }
        // Tell the layer to stop rendering before publishing empty storage,
        // otherwise it can attach cached pixels while the card is leaving.
        isOnScreen = onScreen
        if !onScreen { pixelState.send(CachedImageState()) }
    }

    func reset(for url: URL? = nil, image: PlatformImage? = nil) {
        let nextURL = isOnScreen ? url : nil
        let nextImage = isOnScreen ? image : nil
        guard state.url != nextURL || state.image(for: nextURL) !== nextImage else { return }
        pixelState.send(CachedImageState(url: nextURL, image: nextImage))
    }

    func finish(_ image: PlatformImage?, for url: URL, generation: UInt64? = nil) {
        guard isOnScreen, generation == nil || generation == self.generation,
              state.url == url, state.image(for: url) !== image else { return }
        pixelState.send(CachedImageState(url: url, image: image))
    }
}

/// AsyncImage replacement backed by `ImageCache`, with a crossfade reveal.
struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL?
    var animated: Bool = true
    let releasesOnDisappear: Bool
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.cachedImageScope) private var scope

    init(url: URL?, animated: Bool = true, releasesOnDisappear: Bool = false,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.animated = animated
        self.releasesOnDisappear = releasesOnDisappear
        self.placeholder = placeholder
    }

    @ViewBuilder var body: some View {
        if let url {
            CachedImageContent(url: url, animated: animated, scope: scope,
                               releasesOnDisappear: releasesOnDisappear, placeholder: placeholder)
        } else {
            // A missing cover needs only the placeholder, including on reused rows.
            placeholder()
        }
    }
}

/// Resolve the page's scope before constructing its persistent pixel owner.
/// Playback controls and panels keep the window scope even above a covered page.
private struct CachedImageContent<Placeholder: View>: View {
    let url: URL
    let animated: Bool
    let releasesOnDisappear: Bool
    @ViewBuilder var placeholder: () -> Placeholder

    @StateObject private var imageStorage: CachedImageStorage

    private struct RequestID: Equatable {
        let url: URL
        let isOnScreen: Bool
        let generation: UInt64
    }

    init(url: URL, animated: Bool, scope: CachedImageScope, releasesOnDisappear: Bool,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.animated = animated
        self.releasesOnDisappear = releasesOnDisappear
        self.placeholder = placeholder
        // Seed inside the object so StateObject's initial closure captures no
        // image that could outlive the storage's explicit release on hide.
        _imageStorage = StateObject(wrappedValue: CachedImageStorage(
            url: url, scope: scope, initiallyPresented: !releasesOnDisappear))
    }

    var body: some View {
        ZStack {
            placeholder()
            CachedImagePixels(storage: imageStorage, url: url, animated: animated)
        }
        .onAppear(perform: releasesOnDisappear ? { imageStorage.setPresented(true) } : nil)
        .onDisappear(perform: releasesOnDisappear ? { imageStorage.setPresented(false) } : nil)
        .task(id: RequestID(url: url, isOnScreen: imageStorage.isOnScreen, generation: imageStorage.generation)) {
            guard imageStorage.isOnScreen else {
                imageStorage.reset()
                return
            }
            let generation = imageStorage.generation
            // Synchronous memory hit first — no actor hop, no placeholder frame.
            let memoryHit = ImageCache.shared.cachedImage(for: url)
            if imageStorage.state.url != url || memoryHit != nil {
                imageStorage.reset(for: url, image: memoryHit)
            }
            guard memoryHit == nil else { return }
            let cached = await ImageCache.shared.image(for: url) { preview in
                guard !Task.isCancelled else { return }
                imageStorage.finish(preview, for: url, generation: generation)
            }
            guard !Task.isCancelled, let cached else { return }
            imageStorage.finish(cached, for: url, generation: generation)
        }
    }
}

/// SwiftUI may retain an old Image display list while its window is hidden.
/// Keep pixel ownership in a native layer that clears on visibility directly.
private struct CachedImagePixels: NSViewRepresentable {
    let storage: CachedImageStorage
    let url: URL?
    let animated: Bool

    func makeNSView(context: Context) -> CachedImageLayerView {
        let view = CachedImageLayerView()
        view.update(storage: storage, url: url, animated: animated)
        return view
    }

    func updateNSView(_ view: CachedImageLayerView, context: Context) {
        view.update(storage: storage, url: url, animated: animated)
    }

    static func dismantleNSView(_ view: CachedImageLayerView, coordinator: ()) {
        view.releaseContent()
    }
}

final class CachedImageLayerView: NSView {
    private weak var storage: CachedImageStorage?
    private weak var displayedImage: PlatformImage?
    private var subscription: AnyCancellable?
    private var url: URL?
    private var animated = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layerContentsPlacement = .scaleProportionallyToFill
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // Images decorate buttons and rows; their host must not intercept input.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(storage: CachedImageStorage, url: URL?, animated: Bool) {
        if self.url != url { clearPixels() }
        self.url = url
        self.animated = animated
        if self.storage !== storage {
            self.storage = storage
            subscription = storage.pixelState.combineLatest(storage.$isOnScreen)
                .sink { [weak self] state, onScreen in
                    // Published values arrive before storage's properties change.
                    self?.render(state: state, onScreen: onScreen)
                }
        } else {
            render(state: storage.state, onScreen: storage.isOnScreen)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let storage, window != nil {
            render(state: storage.state, onScreen: storage.isOnScreen)
        } else {
            clearPixels()
        }
    }

    private func render(state: CachedImageState, onScreen: Bool) {
        guard onScreen, window != nil, let url,
              let image = state.image(for: url) ?? ImageCache.shared.cachedImage(for: url) else {
            clearPixels()
            return
        }
        guard displayedImage !== image, let layer else { return }
        let isReveal = layer.contents == nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        layer.contentsGravity = .resizeAspectFill
        CATransaction.commit()
        displayedImage = image
        // Cached images appear immediately. Only an asynchronous first reveal
        // fades in; upgrading a preview preserves the already visible cover.
        if isReveal, animated, ImageCache.shared.cachedImage(for: url) == nil,
           !Platform.isReduceMotionEnabled {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.22
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(fade, forKey: "reveal")
        }
    }

    private func clearPixels() {
        displayedImage = nil
        guard let layer, layer.contents != nil || layer.animationKeys()?.isEmpty == false else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.contents = nil
        CATransaction.commit()
    }

    func releaseContent() {
        subscription = nil
        storage = nil
        clearPixels()
    }
}

extension CachedAsyncImage where Placeholder == AnyView {
    /// Default placeholder: a quiet neutral fill with a music note.
    init(url: URL?, animated: Bool = true) {
        self.init(url: url, animated: animated) {
            AnyView(
                ZStack {
                    Rectangle().fill(.quaternary.opacity(0.5))
                    Image(systemName: "music.note")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.quaternary)
                }
            )
        }
    }
}
