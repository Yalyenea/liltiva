import AppKit
import CoreText

/// The view owns exactly one cache waiter. A reused cell can paint a memory hit
/// immediately and an old async result can never overwrite its new cover.
@MainActor
final class NativeTrackArtworkView: NSView {
    private(set) var representedURL: URL?
    private(set) var loadTask: Task<Void, Never>?
    private var generation: UInt = 0
    private let placeholder = CALayer()
    var placeholderSymbolSize: CGFloat = 0 {
        didSet {
            guard oldValue != placeholderSymbolSize else { return }
            updatePlaceholder()
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.contentsGravity = .resizeAspectFill
        layer?.actions = ["contents": NSNull(), "backgroundColor": NSNull(), "borderWidth": NSNull(), "borderColor": NSNull()]
        placeholder.contentsGravity = .resizeAspect
        placeholder.actions = ["contents": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(placeholder)
        updatePlaceholder()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { loadTask?.cancel() }

    func bind(_ url: URL?) {
        guard representedURL != url else { return }
        loadTask?.cancel()
        loadTask = nil
        generation &+= 1
        representedURL = url
        guard let url else { display(nil); return }
        if let image = ImageCache.shared.cachedCGImage(for: url) {
            display(image)
            return
        }
        display(nil)
        loadTask = Task { [weak self, generation] in
            let image = await ImageCache.shared.cgImage(for: url) { [weak self] preview in
                // A delayed preview can belong to an earlier request for the same URL.
                guard let self, self.generation == generation, self.representedURL == url else { return }
                self.display(preview)
            }
            guard !Task.isCancelled, let self, self.generation == generation, self.representedURL == url else { return }
            self.display(image)
            self.loadTask = nil
        }
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        representedURL = nil
        display(nil)
    }

    private func display(_ image: CGImage?) {
        layer?.contents = image
        placeholder.isHidden = image != nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlaceholder()
    }

    private func updatePlaceholder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            guard placeholderSymbolSize > 0 else { placeholder.contents = nil; return }
            let palette = NSImage.SymbolConfiguration(paletteColors: [.tertiaryLabelColor])
            let size = NSImage.SymbolConfiguration(pointSize: placeholderSymbolSize, weight: .regular)
            placeholder.contents = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?
                .withSymbolConfiguration(size.applying(palette))
        }
    }

    override func layout() {
        super.layout()
        placeholder.frame = CGRect(x: bounds.midX - placeholderSymbolSize / 2, y: bounds.midY - placeholderSymbolSize / 2,
                                   width: placeholderSymbolSize, height: placeholderSymbolSize)
    }
}

/// A single truncating label for collaborations. Character measurement is
/// deferred until a click, so scrolling never lays out one button per artist.
@MainActor
final class NativeTrackArtistView: NativeTrackTextField {
    private var artists: [ArtistRef] = []
    private var links: [(range: NSRange, id: Int)] = []
    private var openArtist: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        font = .systemFont(ofSize: 11.5)
        textColor = .secondaryLabelColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func bind(_ artists: [ArtistRef], open: @escaping (Int) -> Void) {
        openArtist = open
        guard self.artists != artists else { return }
        self.artists = artists
        var names = ""
        var offset = 0
        links.removeAll(keepingCapacity: true)
        for artist in artists where !artist.name.isEmpty {
            if !names.isEmpty { names += " / "; offset += 3 }
            let length = artist.name.utf16.count
            if artist.id > 0 {
                links.append((NSRange(location: offset, length: length), artist.id))
            }
            names += artist.name
            offset += length
        }
        stringValue = names
        setAccessibilityRole(links.isEmpty ? .staticText : .link)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        artists.compactMap { artist in
            guard artist.id > 0, !artist.name.isEmpty else { return nil }
            return NSAccessibilityCustomAction(name: String(localized: "查看歌手：\(artist.name)")) { [weak self] in
                guard let open = self?.openArtist else { return false }
                open(artist.id)
                return true
            }
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let link = links.first, let openArtist else { return false }
        openArtist(link.id)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), let superview,
              artist(at: convert(point, from: superview)) != nil else { return nil }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        if let id = artist(at: convert(event.locationInWindow, from: nil)) {
            openArtist?(id)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func artist(at point: NSPoint) -> Int? {
        guard !links.isEmpty, let cell, let font else { return nil }
        let rect = cell.drawingRect(forBounds: bounds)
        let x = point.x - rect.minX
        guard x >= 0, x < rect.width else { return nil }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: stringValue, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if x > width { return nil }
        if width > rect.width {
            let ellipsis = NSAttributedString(string: "…", attributes: attributes)
            if x >= rect.width - ellipsis.size().width { return nil }
        }
        if artists.count == 1 { return links[0].id }
        let offset = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
        return links.first { NSLocationInRange(offset, $0.range) }?.id
    }
}
