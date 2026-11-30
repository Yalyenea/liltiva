import AppKit
import SwiftUI

/// Each native cell keeps its controls for its whole lifetime. Actions resolve the
/// current source through the coordinator so a reused row never captures an old queue.
@MainActor
final class TrackTableCellView: NSTableCellView {
    weak var coordinator: TrackTable.Coordinator?
    private(set) var presentation: NativeTrackPresentation?
    private var sourceIndex = -1

    var isHovered = false {
        didSet {
            guard isHovered != oldValue, let presentation else { return }
            updateActionVisibility(presentation)
            updateHighlight()
        }
    }

    private static let accent = NSColor(Theme.accent)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private let number = label(13, color: .tertiaryLabelColor)
    private let title = label(13, weight: .medium)
    private let subtitle = label(12, color: .tertiaryLabelColor)
    private let vip = label(8.5, weight: .bold, color: accent)
    private let reason = label(10, weight: .medium, color: .tertiaryLabelColor)
    private let trailing = label(11, color: .tertiaryLabelColor)
    private let album = label(13, color: .secondaryLabelColor)
    private let duration = label(13, color: .tertiaryLabelColor)
    let artwork = NativeTrackArtworkView()
    private let artists = NativeTrackArtistView()

    private let albumLink = NSButton()
    private let artworkLink = NSButton()
    private let indicator = NSButton()
    private let speaker = NSImageView()
    private let like = NSButton()
    private let download = DownloadButton()
    private let check = NSImageView()
    private let progressRing = CAShapeLayer()
    private let highlight = CALayer()

    private var titleWidth: CGFloat = 0
    private var subtitleWidth: CGFloat = 0
    private var reasonWidth: CGFloat = 0
    private var vipWidth: CGFloat = 0
    private var artistWidth: CGFloat = 0
    private var trailingWidth: CGFloat = 0
    private var durationWidth: CGFloat = 42

    private static func label(_ size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NativeTrackTextField {
        let field = NativeTrackTextField()
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The hover/selection tint is a color-only layer; an idle row owns no
        // full-width transparent backing bitmap.
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        highlight.cornerRadius = Theme.Radius.standard
        highlight.cornerCurve = .continuous
        highlight.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        highlight.isHidden = true
        layer?.addSublayer(highlight)
        setAccessibilityElement(true)
        number.font = Self.numberFont
        number.alignment = .center
        duration.font = Self.numberFont
        duration.alignment = .right
        vip.stringValue = "VIP"
        vipWidth = vip.naturalTextWidth + 6
        vip.alignment = .center
        vip.wantsLayer = true
        vip.layer?.borderColor = Self.accent.withAlphaComponent(0.8).cgColor
        vip.layer?.borderWidth = 1
        vip.layer?.cornerRadius = 3
        reason.alignment = .center
        reason.wantsLayer = true
        reason.layer?.cornerRadius = 4
        updateReasonBackground()
        artwork.wantsLayer = true
        artwork.layer?.cornerRadius = Theme.Radius.small
        artwork.layer?.cornerCurve = .continuous
        artwork.layer?.masksToBounds = true

        for (button, action) in [(albumLink, #selector(openAlbum)), (artworkLink, #selector(openAlbum)),
                                 (indicator, #selector(play)), (like, #selector(toggleLike)),
                                 (download, #selector(activateDownload))] {
            button.title = ""
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.focusRingType = .none
            button.target = self
            button.action = action
            button.setButtonType(.momentaryChange)
        }
        indicator.image = Self.symbol("play.fill", size: 11)
        indicator.contentTintColor = .labelColor
        indicator.setAccessibilityLabel(String(localized: "播放"))
        speaker.image = Self.symbol("speaker.wave.2.fill", size: 11)
        speaker.contentTintColor = Self.accent
        speaker.setAccessibilityElement(true)
        albumLink.setAccessibilityRole(.link)
        artworkLink.setAccessibilityRole(.link)
        download.wantsLayer = true
        progressRing.fillColor = nil
        progressRing.lineWidth = 1.6
        progressRing.lineCap = .round
        progressRing.strokeColor = Self.accent.cgColor
        // Byte updates should not schedule Core Animation tweens during scrolling.
        progressRing.actions = ["strokeEnd": NSNull(), "hidden": NSNull(), "position": NSNull(), "bounds": NSNull()]
        progressRing.path = CGPath(ellipseIn: CGRect(x: 1, y: 1, width: 14, height: 14), transform: nil)
        progressRing.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2))
        download.layer?.addSublayer(progressRing)
        download.contextMenu = { [weak self] in
            guard let self else { return nil }
            return self.coordinator?.source?.downloadMenu(at: self.sourceIndex)
        }
        for view in [number, artwork, title, subtitle, vip, reason, artists, trailing, album, duration,
                     check, speaker, indicator, like, download, artworkLink, albumLink] as [NSView] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func bind(_ state: NativeTrackPresentation, at index: Int) {
        sourceIndex = index
        guard presentation != state else { return }
        let old = presentation
        presentation = state
        if old?.track != state.track || old?.style != state.style || old?.index != state.index
            || old?.trailingText != state.trailingText {
            let track = state.track
            number.stringValue = String(state.index)
            title.stringValue = track.name
            subtitle.stringValue = track.subtitle.map { "(\($0))" } ?? ""
            trailing.stringValue = state.trailingText ?? ""
            album.stringValue = track.album.name
            duration.stringValue = Formatters.duration(track.duration)
            let albumLabel = String(localized: "打开专辑：\(track.album.name)")
            artworkLink.setAccessibilityLabel(albumLabel)
            albumLink.setAccessibilityLabel(albumLabel)
            artists.bind(track.artists) { [weak self] id in self?.coordinator?.source?.openArtist(id) }
            titleWidth = title.naturalTextWidth
            subtitleWidth = subtitle.naturalTextWidth
            artistWidth = artists.naturalTextWidth
            trailingWidth = trailing.naturalTextWidth
            durationWidth = max(42, duration.naturalTextWidth)
            let size = state.style == .playlistCompact ? 64 : 96
            artwork.bind(state.style == .albumTrack ? nil : track.album.picUrl?.resizedImageURL(size))
            download.setAccessibilityIdentifier("track-download-\(track.id)")
            download.setAccessibilityHelp(track.name)
            setAccessibilityLabel("\(state.track.name), \(state.track.artistNames)")
            needsLayout = true
        }
        if old == nil || old?.unavailableReason != state.unavailableReason {
            reason.stringValue = state.unavailableReason ?? ""
            reasonWidth = reason.naturalTextWidth + 10
            needsLayout = true
        }
        if old == nil || old?.isSelecting != state.isSelecting || old?.isSelected != state.isSelected {
            check.image = Self.symbol(state.isSelected ? "checkmark.circle.fill" : "circle", size: 20)
            check.contentTintColor = state.isSelected ? Self.accent : .secondaryLabelColor
            setAccessibilityRole(state.isSelecting ? .button : .group)
            setAccessibilityValue(state.isSelecting ? (state.isSelected ? String(localized: "已选择") : String(localized: "未选择")) : nil)
            setAccessibilityChildren(state.isSelecting ? [] : nil)
            updateHighlight()
            needsLayout = true
        }
        if old?.track.id != state.track.id || old?.isSelecting != state.isSelecting {
            setAccessibilityIdentifier(state.isSelecting ? "select-download-\(state.track.id)" : nil)
        }
        title.textColor = state.isCurrent ? Self.accent : .labelColor
        alphaValue = state.unavailableReason == nil ? 1 : 0.45
        updateActionVisibility(state)
        if old?.isPlaying != state.isPlaying {
            speaker.setAccessibilityLabel(state.isPlaying ? String(localized: "正在播放") : String(localized: "当前歌曲"))
        }
        if old?.isLiked != state.isLiked {
            like.image = Self.symbol(state.isLiked ? "heart.fill" : "heart")
            like.contentTintColor = state.isLiked ? Self.accent : .secondaryLabelColor
            like.setAccessibilityLabel(state.isLiked ? String(localized: "从「我喜欢」中移除") : String(localized: "添加到「我喜欢」"))
        }
        if old?.download != state.download { updateDownloadAction(state.download) }
        if old == nil || old?.download.status != state.download.status || old?.progress != state.progress {
            updateProgress(state)
        }
    }

    func releaseContent(releaseText: Bool = false) {
        presentation = nil
        sourceIndex = -1
        isHovered = false
        artwork.reset()
        highlight.isHidden = true
        if releaseText {
            for field in subviews.compactMap({ $0 as? NativeTrackTextField }) {
                field.releaseTextPixels()
                field.needsDisplay = true
            }
        }
        progressRing.removeAnimation(forKey: "spin")
        isHidden = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        releaseContent()
    }

    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String, size: CGFloat = 12) -> NSImage? {
        let key = "\(name)-\(size)"
        if let image = symbols[key] { return image }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        symbols[key] = image
        return image
    }

    private func updateActionVisibility(_ state: NativeTrackPresentation) {
        isHidden = false
        let showPlay = isHovered && state.isPlayable && !state.isSelecting
        speaker.isHidden = !state.isCurrent
        indicator.isHidden = state.isCurrent || !showPlay
        number.isHidden = state.isCurrent || showPlay
        like.isHidden = state.isSelecting || (!state.isLiked && !isHovered)
        download.isHidden = state.isSelecting || (!isHovered && !state.download.isDownloaded && state.download.status == nil)
    }

    private func updateDownloadAction(_ downloadState: TrackDownloadState.Value) {
        let active = downloadState.status?.isInProgress == true
        let downloaded = downloadState.isDownloaded && downloadState.status == nil
        download.image = Self.symbol(active ? "stop.fill" : (downloaded ? "arrow.down.circle.fill" : "arrow.down"),
                                     size: active ? 6.5 : 12)
        download.contentTintColor = downloaded ? .secondaryLabelColor : Self.accent
        let downloadTitle: String
        if active { downloadTitle = String(localized: "停止下载") }
        else if downloadState.status?.canResume == true { downloadTitle = String(localized: "继续下载") }
        else if downloaded { downloadTitle = String(localized: "移除下载") }
        else { downloadTitle = String(localized: "下载") }
        download.setAccessibilityLabel(downloadTitle)
        download.toolTip = downloadTitle
        progressRing.isHidden = !active
    }

    private func updateProgress(_ state: NativeTrackPresentation) {
        progressRing.strokeEnd = CGFloat(state.progress.map { min(1, max(0.025, $0)) } ?? 0.28)
        let spinning = state.download.status?.isInProgress == true && state.progress == nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if spinning, progressRing.animation(forKey: "spin") == nil {
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = -CGFloat.pi / 2
            rotation.toValue = 1.5 * CGFloat.pi
            rotation.duration = 1
            rotation.repeatCount = .infinity
            progressRing.add(rotation, forKey: "spin")
        } else if !spinning {
            progressRing.removeAnimation(forKey: "spin")
        }
    }

    @objc private func openAlbum() { coordinator?.source?.openAlbum(at: sourceIndex) }
    @objc private func play() { _ = coordinator?.source?.activate(at: sourceIndex) }
    @objc private func toggleLike() { coordinator?.source?.toggleLike(at: sourceIndex) }
    @objc private func activateDownload() { coordinator?.source?.download(at: sourceIndex, in: window) }

    override func accessibilityPerformPress() -> Bool {
        guard let state = presentation, let source = coordinator?.source else { return false }
        if state.isSelecting { source.toggleSelection(at: sourceIndex); return true }
        return source.activate(at: sourceIndex)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // During batch selection the table owns the entire row, including its links.
        if presentation?.isSelecting == true { return nil }
        return super.hitTest(point)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateHighlight() }

    private func updateHighlight() {
        let selected = presentation?.isSelected == true
        highlight.isHidden = !selected && !isHovered
        if !highlight.isHidden {
            let color = selected ? Self.accent : NSColor.labelColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                highlight.backgroundColor = color.withAlphaComponent(0.06).cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHighlight()
        updateReasonBackground()
    }

    private func updateReasonBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            reason.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.12).cgColor
        }
    }

    override func layout() {
        super.layout()
        guard let state = presentation else { return }
        highlight.frame = bounds.insetBy(dx: Theme.Layout.contentInset - 10, dy: 1)
        let width = bounds.width
        let compact = state.style == .playlistCompact
        let rowWidth = width - 2 * (Theme.Layout.contentInset - 10)
        let spacing: CGFloat = compact || rowWidth < 440 ? 8 : 12
        let center = bounds.midY.rounded(.down)
        func centered(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: x, y: center - height / 2, width: max(0, width), height: height)
        }

        var left = Theme.Layout.contentInset
        var right = width - left
        check.isHidden = !state.isSelecting
        if state.isSelecting {
            check.frame = centered(left, 24, 22)
            left += 32
        }
        let indexFrame = centered(left, 44, 22)
        speaker.frame = indexFrame
        indicator.frame = indexFrame
        number.frame = centered(left, 44, 17)
        left += 44 + spacing
        let showsCover = state.style != .albumTrack
        let hasAlbumLink = state.track.album.id > 0 && !state.track.album.name.isEmpty && !state.isSelecting
        artwork.isHidden = !showsCover
        artworkLink.isHidden = !showsCover || !hasAlbumLink
        if showsCover {
            let size: CGFloat = compact ? 32 : 42
            artwork.frame = centered(left, size, size)
            artworkLink.frame = artwork.frame
            left += size + spacing
        }
        duration.isHidden = compact && rowWidth < 410
        if !duration.isHidden {
            right -= durationWidth
            duration.frame = centered(right, durationWidth, 17)
            right -= 8
        }
        right -= 16
        like.frame = centered(right, 16, 24)
        right -= 32
        download.frame = centered(right, 24, 24)
        progressRing.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        progressRing.position = CGPoint(x: 12, y: 12)
        right -= spacing
        album.isHidden = !(rowWidth >= 620 && (state.style == .full || compact))
        albumLink.isHidden = album.isHidden || !hasAlbumLink
        if !album.isHidden {
            let albumWidth: CGFloat = compact ? min(180, rowWidth * 0.22) : 220
            right -= albumWidth
            album.frame = centered(right, albumWidth, 17)
            albumLink.frame = album.frame
            right -= spacing
        }

        let textWidth = max(0, right - left)
        let topY = center + (compact ? -1 : 0)
        let bottomY = center - (compact ? 15 : 17)
        vip.isHidden = state.track.fee != 1 || textWidth < 54
        reason.isHidden = reason.stringValue.isEmpty || rowWidth < 520 || textWidth < reasonWidth + 70
        let badgeWidth: CGFloat = (vip.isHidden ? 0 : vipWidth + 6) + (reason.isHidden ? 0 : reasonWidth + 6)
        var room = max(0, textWidth - badgeWidth)
        let followsTitle = !vip.isHidden || !reason.isHidden || (!subtitle.stringValue.isEmpty && rowWidth >= 440)
        let songWidth = followsTitle ? min(titleWidth, room) : room
        title.frame = CGRect(x: left, y: topY, width: songWidth, height: 17)
        room -= songWidth
        var x = left + songWidth
        subtitle.isHidden = subtitle.stringValue.isEmpty || rowWidth < 440 || room < 26
        if !subtitle.isHidden {
            let length = min(subtitleWidth, room - 6)
            subtitle.frame = CGRect(x: x + 6, y: topY, width: length, height: 16)
            x += length + 6
        }
        if !vip.isHidden {
            vip.frame = CGRect(x: x + 6, y: topY + 2, width: vipWidth, height: 13)
            x += vipWidth + 6
        }
        if !reason.isHidden {
            reason.frame = CGRect(x: x + 6, y: topY + 1, width: reasonWidth, height: 15)
        }
        let showsTrailing = !trailing.stringValue.isEmpty && rowWidth >= 440
        let namesWidth = showsTrailing ? min(textWidth, artistWidth) : textWidth
        artists.frame = CGRect(x: left, y: bottomY, width: namesWidth, height: 16)
        let remaining = max(0, textWidth - namesWidth - 6)
        trailing.isHidden = !showsTrailing || remaining < 12
        if !trailing.isHidden {
            trailing.frame = CGRect(x: left + namesWidth + 6, y: bottomY,
                                    width: min(trailingWidth, remaining), height: 16)
        }
    }

    private final class DownloadButton: NSButton {
        var contextMenu: (() -> NSMenu?)?
        override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }
    }
}
