import AppKit
import SwiftUI

final class PlaylistGridItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("playlistGridSong")
    var card: PlaylistGridCardView { view as! PlaylistGridCardView }

    override func loadView() { view = PlaylistGridCardView() }

    override var isSelected: Bool {
        didSet { if isViewLoaded { card.keyboardSelected = isSelected } }
    }

    func bind(_ song: NativeTrackPresentation, at index: Int, activate: @escaping (Int) -> Void,
              openArtist: @escaping (Int) -> Void) {
        card.bind(song, at: index, activate: activate, openArtist: openArtist)
        card.keyboardSelected = isSelected
    }

    func releaseContent(releaseText: Bool = false) {
        if isViewLoaded { card.clear(releaseText: releaseText) }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        releaseContent()
    }
}

final class PlaylistGridCardView: NSView {
    private static let speakerImage = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: String(localized: "正在播放"))
    private static let playImage = NSImage(systemSymbolName: "play.fill", accessibilityDescription: String(localized: "播放"))
    private static let checkedImage = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
    private static let uncheckedImage = NSImage(systemSymbolName: "circle", accessibilityDescription: nil)

    let artwork = NativeTrackArtworkView()
    private let title = NativeTrackTextField()
    private let artists = NativeTrackArtistView()
    private let extra = NativeTrackTextField()
    private let reason = NativeTrackTextField()
    private let speaker = NSImageView()
    private let selectionMark = NSImageView()
    private let play = NSButton()
    private var presentation: NativeTrackPresentation?
    private var trackIndex: Int?
    private var activate: ((Int) -> Void)?
    var trackID: Int? { presentation?.track.id }

    var hovered = false { didSet { if hovered != oldValue { updateInteraction() } } }
    var keyboardSelected = false { didSet { if keyboardSelected != oldValue { updateInteraction() } } }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // The card only positions its cover, text textures and controls.
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        artwork.placeholderSymbolSize = 28
        artwork.layer?.cornerRadius = Theme.Radius.standard
        artwork.layer?.cornerCurve = .continuous
        artwork.layer?.masksToBounds = true
        title.font = .systemFont(ofSize: 13, weight: .medium)
        extra.font = .systemFont(ofSize: 10)
        extra.textColor = .secondaryLabelColor
        reason.font = .systemFont(ofSize: 10, weight: .medium)
        reason.alignment = .center
        reason.layer?.cornerRadius = 7
        speaker.image = Self.speakerImage
        speaker.contentTintColor = NSColor(Theme.accent)
        play.image = Self.playImage
        play.imagePosition = .imageOnly
        play.bezelStyle = .circular
        play.isBordered = false
        play.wantsLayer = true
        play.layer?.backgroundColor = NSColor(Theme.accent).cgColor
        play.layer?.cornerRadius = 15
        play.contentTintColor = .white
        play.target = self
        play.action = #selector(activateTrack)
        play.setAccessibilityLabel(String(localized: "播放"))
        selectionMark.wantsLayer = true
        selectionMark.layer?.cornerRadius = 10
        selectionMark.imageScaling = .scaleProportionallyUpOrDown
        selectionMark.setAccessibilityElement(false)
        [artwork, speaker, title, artists, extra, reason, play, selectionMark].forEach(addSubview)
        updateBadgeColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBadgeColors()
    }

    private func updateBadgeColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            reason.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor
            selectionMark.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    func bind(_ song: NativeTrackPresentation, at index: Int, activate: @escaping (Int) -> Void,
              openArtist: @escaping (Int) -> Void) {
        self.activate = activate
        trackIndex = index
        guard presentation != song else { return }
        let old = presentation
        presentation = song
        if old?.track.album.picUrl != song.track.album.picUrl {
            artwork.bind(song.track.album.picUrl?.resizedImageURL(320))
        }
        if old?.track.artists != song.track.artists { artists.bind(song.track.artists, open: openArtist) }
        title.stringValue = song.track.name
        title.textColor = song.isCurrent ? NSColor(Theme.accent) : .labelColor
        speaker.isHidden = !(song.isCurrent && song.isPlaying)
        extra.stringValue = song.trailingText ?? ""
        extra.isHidden = song.trailingText == nil
        reason.stringValue = song.unavailableReason ?? ""
        reason.isHidden = song.unavailableReason == nil
        artwork.alphaValue = reason.isHidden ? 1 : 0.45
        selectionMark.isHidden = !song.isSelecting
        if song.isSelecting {
            selectionMark.image = song.isSelected ? Self.checkedImage : Self.uncheckedImage
            selectionMark.contentTintColor = song.isSelected ? NSColor(Theme.accent) : .secondaryLabelColor
        }
        setAccessibilityRole(song.isSelecting ? .checkBox : .group)
        setAccessibilityLabel("\(song.track.name), \(song.track.artistNames)")
        setAccessibilityValue(song.isSelecting ? NSNumber(value: song.isSelected) : nil)
        setAccessibilityIdentifier(song.isSelecting ? "select-download-\(song.track.id)" : "playlist-grid-track-\(song.track.id)")
        // Returning from a hidden page can reuse the same strings after their pixels were released.
        if old == nil {
            for field in [title, artists, extra, reason] where !field.stringValue.isEmpty { field.needsDisplay = true }
        }
        updateInteraction()
        needsLayout = true
    }

    private func updateInteraction() {
        let selected = presentation?.isSelecting == true ? presentation?.isSelected == true : keyboardSelected
        artwork.layer?.borderWidth = selected ? 2 : 0
        artwork.layer?.borderColor = NSColor(Theme.accent).cgColor
        play.isHidden = !hovered || presentation?.isSelecting == true || presentation?.isPlayable != true
        setAccessibilitySelected(selected)
    }

    func clear(releaseText: Bool) {
        artwork.reset()
        if releaseText { [title, artists, extra, reason].forEach { $0.releaseTextPixels() } }
        presentation = nil
        trackIndex = nil
        activate = nil
        hovered = false
        keyboardSelected = false
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        artwork.frame = NSRect(x: 0, y: 0, width: w, height: w)
        let leading: CGFloat = speaker.isHidden ? 0 : 16
        speaker.frame = NSRect(x: 0, y: w + 8, width: 13, height: 13)
        title.frame = NSRect(x: leading, y: w + 5, width: max(0, w - leading), height: 18)
        artists.frame = NSRect(x: 0, y: w + 23, width: w, height: 17)
        extra.frame = NSRect(x: 0, y: w + 40, width: w, height: 15)
        selectionMark.frame = NSRect(x: 7, y: 7, width: 20, height: 20)
        play.frame = NSRect(x: max(0, w - 37), y: max(0, w - 37), width: 30, height: 30)
        if !reason.isHidden {
            let reasonWidth = max(0, min(w - 12, ceil(reason.intrinsicContentSize.width) + 10))
            reason.frame = NSRect(x: max(0, w - reasonWidth - 6), y: 6, width: reasonWidth, height: 17)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if presentation?.isSelecting != true,
           hit === play || hit === artists || hit.isDescendant(of: artists) { return hit }
        // The collection owns selection, double-clicks and context menus over the rest of the card.
        return nil
    }

    @objc private func activateTrack() {
        if let trackIndex { activate?(trackIndex) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard trackIndex != nil else { return false }
        activateTrack()
        return true
    }
}
