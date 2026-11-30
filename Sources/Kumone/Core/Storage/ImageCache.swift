import Combine
import CryptoKit
import Foundation
import ImageIO
import os
import QuartzCore
import SwiftUI

/// Two-tier artwork cache. The actor coordinates subscribers; blocking file
/// operations and ImageIO run on a bounded pool outside its executor.
actor ImageCache {
    static let shared = ImageCache()
    typealias CachedImageHandler = @MainActor @Sendable (PlatformImage) -> Void

    private static let artworkSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Liltiva.Artwork"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    private static func background<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            workers.addOperation { continuation.resume(returning: work()) }
        }
    }

    private final class DecodedImage: @unchecked Sendable {
        let pixels: CGImage
        private let platformImage = OSAllocatedUnfairLock(initialState: Optional<PlatformImage>.none)
        var image: PlatformImage {
            // Native rows consume only CGImage. Build the AppKit wrapper once
            // if a SwiftUI or media-framework consumer actually asks for it.
            platformImage.withLock { cached in
                if let cached { return cached }
                let image = PlatformImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
                cached = image
                return image
            }
        }
        var byteCount: Int { pixels.bytesPerRow * pixels.height }
        var extent: Int { max(pixels.width, pixels.height) }

        init(_ pixels: CGImage) {
            self.pixels = pixels
        }
    }

    private enum Delivery {
        case preview(DecodedImage)
        case finished(DecodedImage?)
    }

    private final class Request: @unchecked Sendable {
        let generation: UInt64
        let memoryGeneration: UInt64
        // onCancel runs synchronously, including while the actor is busy.
        // A worker finishing concurrently sees the last subscriber leave.
        let active: OSAllocatedUnfairLock<Set<UInt64>>
        var isNeeded: Bool { active.withLock { !$0.isEmpty } }

        func join(_ id: UInt64) -> Bool {
            active.withLock {
                guard !$0.isEmpty else { return false }
                return $0.insert(id).inserted
            }
        }

        // The remaining state is confined to the ImageCache actor.
        var subscribers: [UInt64: AsyncStream<Delivery>.Continuation] = [:]
        var preview: DecodedImage?
        var task: Task<Void, Never>?

        init(generation: UInt64, memoryGeneration: UInt64, subscriber: UInt64) {
            self.generation = generation
            self.memoryGeneration = memoryGeneration
            active = OSAllocatedUnfairLock(initialState: [subscriber])
        }
    }

    private nonisolated(unsafe) let memory = NSCache<NSString, DecodedImage>()
    private let memoryPressure: DispatchSourceMemoryPressure
    nonisolated let directory: URL
    private let disk: ArtworkDiskCache
    private let session: URLSession
    private let offlineArtwork: @Sendable (URL) async -> Data?
    private let decodePixels: @Sendable (Data, Int) -> CGImage?
    private var inflight: [URL: Request] = [:]
    private var generation: UInt64 = 0
    private var memoryGeneration: UInt64 = 0
    private var memoryRevision: UInt64 = 0
    private var memoryRetentionEnabled = true
    private var subscriberID: UInt64 = 0
    private var clearing: Task<Void, Error>?

    init(directory: URL = KumonePaths.imageCache, session: URLSession = ImageCache.artworkSession,
         diskCapacity: Int = 300 * 1_024 * 1_024,
         decodePixels: @escaping @Sendable (Data, Int) -> CGImage? = { ImageCache.decode($0, limit: $1) },
         offlineArtwork: @escaping @Sendable (URL) async -> Data? = { await ImageCache.loadOfflineArtwork(for: $0) }) {
        self.directory = directory
        disk = ArtworkDiskCache(directory: directory, capacity: diskCapacity)
        self.session = session
        self.offlineArtwork = offlineArtwork
        self.decodePixels = decodePixels
        memory.countLimit = 2_000
        memory.totalCostLimit = 24 * 1_024 * 1_024
        let cache = memory
        memoryPressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .global(qos: .utility))
        memoryPressure.setEventHandler { cache.removeAllObjects() }
        memoryPressure.resume()
    }

    deinit { memoryPressure.cancel() }

    private static func loadOfflineArtwork(for url: URL) async -> Data? {
        guard let scope = AccountStore.artworkOfflineScope else { return nil }
        let data = await background {
            try? Data(contentsOf: OfflineMetadataStore.shared.artworkURL(url, scope: scope), options: .mappedIfSafe)
        }
        return scope == AccountStore.artworkOfflineScope ? data : nil
    }

    nonisolated func cachedCGImage(for url: URL) -> CGImage? {
        memory.object(forKey: url.absoluteString as NSString)?.pixels
    }

    nonisolated func cachedImage(for url: URL) -> PlatformImage? {
        memory.object(forKey: url.absoluteString as NSString)?.image
    }

    func cgImage(for url: URL, onCachedImage: (@MainActor @Sendable (CGImage) -> Void)? = nil) async -> CGImage? {
        guard let onCachedImage else { return await decoded(for: url, onPreview: nil)?.pixels }
        return await decoded(for: url) { image in onCachedImage(image.pixels) }?.pixels
    }

    func image(for url: URL, onCachedImage: CachedImageHandler? = nil) async -> PlatformImage? {
        guard let onCachedImage else { return await decoded(for: url, onPreview: nil)?.image }
        return await decoded(for: url) { image in onCachedImage(image.image) }?.image
    }

    private func decoded(for url: URL, onPreview: (@MainActor @Sendable (DecodedImage) -> Void)?) async -> DecodedImage? {
        guard !Task.isCancelled else { return nil }
        if let hit = memory.object(forKey: url.absoluteString as NSString) { return hit }
        subscriberID &+= 1
        let id = subscriberID
        let request: Request
        if let shared = inflight[url], shared.join(id) {
            request = shared
        } else {
            request = Request(generation: generation, memoryGeneration: memoryGeneration, subscriber: id)
            inflight[url] = request
        }
        let (stream, continuation) = AsyncStream<Delivery>.makeStream(bufferingPolicy: .bufferingNewest(2))
        request.subscribers[id] = continuation
        if let preview = request.preview { continuation.yield(.preview(preview)) }
        if request.task == nil {
            let pendingClear = clearing
            request.task = Task.detached(priority: Task.currentPriority) { [self] in
                _ = await pendingClear?.result
                let (image, cacheable) = await load(url, request: request)
                await finish(image, cacheable: cacheable, url: url, request: request)
            }
        }

        return await withTaskCancellationHandler {
            for await delivery in stream {
                guard !Task.isCancelled else { break }
                switch delivery {
                case let .preview(image): await onPreview?(image)
                case let .finished(image): return image
                }
            }
            return nil
        } onCancel: {
            _ = request.active.withLock { $0.remove(id) }
            continuation.finish()
            Task { await self.unsubscribe(id, url: url, request: request) }
        }
    }

    private func unsubscribe(_ id: UInt64, url: URL, request: Request) {
        request.subscribers.removeValue(forKey: id)
        guard !request.isNeeded else { return }
        request.task?.cancel()
        if inflight[url] === request { inflight.removeValue(forKey: url) }
    }

    private func publish(_ image: DecodedImage, request: Request) {
        request.preview = image
        for subscriber in request.subscribers.values { subscriber.yield(.preview(image)) }
    }

    private func finish(_ image: DecodedImage?, cacheable: Bool, url: URL, request: Request) {
        if inflight[url] === request { inflight.removeValue(forKey: url) }
        if cacheable, let image, memoryRetentionEnabled, generation == request.generation,
           memoryGeneration == request.memoryGeneration, request.isNeeded {
            // Cancellation after this check can return while NSCache evicts old images.
            memory.setObject(image, forKey: url.absoluteString as NSString, cost: image.byteCount)
            if request.isNeeded {
                memoryRevision &+= 1
            } else {
                // finish is actor-isolated: another request cannot have replaced this entry.
                memory.removeObject(forKey: url.absoluteString as NSString)
            }
        }
        for subscriber in request.subscribers.values {
            subscriber.yield(.finished(image))
            subscriber.finish()
        }
        request.subscribers.removeAll()
        request.preview = nil
        request.task = nil
    }

    private nonisolated func load(_ url: URL, request: Request) async -> (DecodedImage?, Bool) {
        guard request.isNeeded else { return (nil, false) }
        let size = Self.thumbnailSize(for: url)
        let limit = max(size.width, size.height)
        @Sendable func fits(_ image: DecodedImage) -> Bool { image.pixels.width >= size.width && image.pixels.height >= size.height }
        let before = await memoryRevision
        let local = await Self.background { self.localImage(url, limit: limit, request: request) }
        if let image = local.image {
            await publish(image, request: request)
            if local.exact || fits(image) { return (image, true) }
        }
        guard request.isNeeded else { return (nil, false) }
        if let data = await offlineArtwork(url),
           let image = await Self.background({ self.decodedData(data, limit: limit, request: request) }) {
            return (image, true)
        }
        guard request.isNeeded else { return (nil, false) }
        if let (data, response) = try? await session.data(from: url),
           (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
           let image = await Self.background({
               guard let image = self.decodedData(data, limit: limit, request: request) else { return nil as DecodedImage? }
               self.disk.write(data, name: Self.cacheKey(for: url.absoluteString), generation: request.generation,
                               isNeeded: { request.isNeeded })
               return image
           }) { return (image, true) }

        // A different size may have arrived while HTTP was pending, even from
        // outside this process. Preserve the displayed preview if nothing changed.
        guard request.isNeeded else { return (nil, false) }
        let memoryChanged = await memoryRevision != before
        return await Self.background {
            if !memoryChanged && self.disk.directoryRevision() == local.revision { return (local.image, false) }
            let latest = self.localImage(url, limit: limit, request: request)
            return (latest.image, latest.exact || latest.image.map(fits) == true)
        }
    }

    private nonisolated func decodedData(_ data: Data, limit: Int, request: Request) -> DecodedImage? {
        guard request.isNeeded, let pixels = decodePixels(data, limit), request.isNeeded else { return nil }
        return DecodedImage(pixels)
    }

    private nonisolated func localImage(_ url: URL, limit: Int, request: Request)
        -> (image: DecodedImage?, exact: Bool, revision: ArtworkDiskCache.Revision?) {
        guard request.isNeeded else { return (nil, false, nil) }
        let index = disk.snapshot()
        let address = url.absoluteString
        func read(_ address: String) -> DecodedImage? {
            guard !index.files.isEmpty else { return nil }
            let key = Self.cacheKey(for: address)
            guard index.files.contains(key), let data = disk.read(key) else { return nil }
            return decodedData(data, limit: limit, request: request)
        }
        if let exact = read(address) { return (exact, true, index.revision) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, items.contains(where: { $0.name == "param" }) else {
            return (nil, false, index.revision)
        }
        let remaining = items.filter { $0.name != "param" }
        components.queryItems = remaining.isEmpty ? nil : remaining
        let fragment = components.percentEncodedFragment.map { "#" + $0 } ?? ""
        components.fragment = nil
        guard let base = components.string else { return (nil, false, index.revision) }
        let prefix = base + (remaining.isEmpty ? "?param=" : "&param=")
        func variant(_ candidate: String) -> DecodedImage? {
            guard candidate != address, request.isNeeded else { return nil }
            if let cached = memory.object(forKey: candidate as NSString), let image = Self.preview(cached, limit: limit) {
                return image
            }
            return read(candidate)
        }
        if let image = variant(base + fragment) { return (image, false, index.revision) }
        for size in Self.variantSizes {
            if let image = variant(prefix + size + fragment) { return (image, false, index.revision) }
        }
        return (nil, false, index.revision)
    }

    private static func thumbnailSize(for url: URL) -> (width: Int, height: Int) {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "param" })?.value
        guard let dimensions = value?.split(separator: "y", omittingEmptySubsequences: false),
              dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
              width > 0, height > 0 else { return (1_024, 1_024) }
        // Preserve the aspect ratio of oversized hints without allocating an
        // original. Both axes must supply enough pixels for a local variant.
        let scale = min(1, 2_048 / Double(max(width, height)))
        return (max(1, Int(Double(width) * scale)), max(1, Int(Double(height) * scale)))
    }

    private static func decode(_ data: Data, limit: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        return image
    }

    private static func preview(_ decoded: DecodedImage, limit: Int) -> DecodedImage? {
        guard decoded.extent > limit else { return decoded }
        let pixels = decoded.pixels
        let width = max(1, pixels.width * limit / decoded.extent)
        let height = max(1, pixels.height * limit / decoded.extent)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: pixels.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let thumbnail = context.makeImage() else { return nil }
        return DecodedImage(thumbnail)
    }

    private static let variantSizes = [1024, 768, 640, 512, 400, 384, 320, 256, 160, 128, 120, 96, 80, 64, 48]
        .map { "\($0)y\($0)" }

    func usage() async throws -> CacheUsage {
        _ = await clearing?.result
        return try await Self.background { [disk] in Result { try disk.usage() } }.get()
    }

    func clear() async throws {
        generation &+= 1
        let next = generation
        inflight.removeAll()
        memory.removeAllObjects()
        let previous = clearing
        let clear = Task.detached { [disk] in
            _ = await previous?.result
            try await Self.background { Result { try disk.clear(generation: next) } }.get()
        }
        clearing = clear
        defer { if generation == next { clearing = nil } }
        try await clear.value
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
    private(set) var arrivedAsynchronously = false

    init(url: URL? = nil, image: PlatformImage? = nil, arrivedAsynchronously: Bool = false) {
        self.arrivedAsynchronously = arrivedAsynchronously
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
        arrivedAsynchronously = true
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
        pixelState.send(CachedImageState(url: url, image: image, arrivedAsynchronously: true))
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
            subscription = nil
            subscription = storage.pixelState.combineLatest(storage.$isOnScreen)
                .sink { [weak self] state, onScreen in
                    // Published values arrive before storage's properties change.
                    guard let self else { return }
                    self.render(state: state, onScreen: onScreen, animateArrival: self.subscription != nil)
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

    private func render(state: CachedImageState, onScreen: Bool, animateArrival: Bool = false) {
        guard onScreen, window != nil, let url else {
            clearPixels()
            return
        }
        // While this URL is loading, its delivery owns the reveal. A SwiftUI
        // update between cache insertion and delivery must not bypass the fade.
        guard let image = state.url == url ? state.image(for: url) : ImageCache.shared.cachedImage(for: url) else {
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
        if isReveal, animated, animateArrival, state.url == url, state.arrivedAsynchronously,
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
