import AppKit
import Combine
import SwiftUI

@MainActor
final class FloatingPlayerController: ObservableObject {
    static let shared = FloatingPlayerController()
    @Published private(set) var isPresented = false
    private var panel: FloatingPlayerPanel?

    private init() {}

    func toggle() {
        if isPresented {
            close()
            return
        }
        let panel = FloatingPlayerPanel()
        self.panel = panel
        panel.orderFrontRegardless()
        isPresented = true
    }

    func close() {
        guard let panel else { return }
        // Detach the hosting tree to stop player observation and artwork loading.
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        self.panel = nil
        isPresented = false
    }
}

private final class FloatingPlayerPanel: NSPanel {
    private struct ResizeDrag {
        let edge: FloatingPlayerResizeEdge
        let frame: CGRect
        let pointerX: CGFloat
        let displayBounds: CGRect
    }

    private static let positionKey = "floatingPlayer.position"
    private static let pinKey = "floatingPlayer.pinned"
    private static let widthKey = "floatingPlayer.width"
    private static let minimumWidth: CGFloat = 320
    private let settings = SettingsManager.shared
    private var preferredPosition: FloatingPlayerPosition?
    private var preferredWidth: CGFloat
    private var resizeDrag: ResizeDrag?
    private var sizeObservation: AnyCancellable?
    private var transparencyObservation: AnyCancellable?

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    init() {
        let savedWidth = CGFloat(UserDefaults.standard.double(forKey: Self.widthKey))
        preferredWidth = savedWidth.isFinite && savedWidth >= Self.minimumWidth ? savedWidth : FloatingPlayerView.defaultWidth
        let size = FloatingPlayerView.panelSize(for: settings.floatingPlayerSize, width: preferredWidth)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = String(localized: "悬浮播放器")
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        isExcludedFromWindowsMenu = true
        let pinned = UserDefaults.standard.bool(forKey: Self.pinKey)
        level = pinned ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary,
                              .stationary, .ignoresCycle]
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false

        let view = FloatingPlayerView(player: .shared, size: settings.floatingPlayerSize,
                                      width: preferredWidth, isPinned: pinned) { [weak self] pinned in
            self?.level = pinned ? .floating : .normal
            UserDefaults.standard.set(pinned, forKey: FloatingPlayerPanel.pinKey)
        }
        let host = FloatingPlayerHost(rootView: view)
        host.sizingOptions = []
        contentView = host

        if let data = UserDefaults.standard.data(forKey: Self.positionKey) {
            preferredPosition = try? PropertyListDecoder().decode(FloatingPlayerPosition.self, from: data)
        }
        restorePosition()
        sizeObservation = settings.$floatingPlayerSize.removeDuplicates().dropFirst()
            // Resize after the menu or settings update so AppKit and SwiftUI lay out the same size.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                guard let self else { return }
                self.restorePosition(for: size, fallbackScreen: self.screen)
            }
        transparencyObservation = settings.$floatingPlayerTransparency.removeDuplicates().sink { [weak self] value in
            self?.alphaValue = value.opacity
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override func close() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        let isControlClick = event.type == .leftMouseDown && event.modifierFlags.contains(.control)
        guard event.type == .rightMouseDown || isControlClick, let contentView else {
            if !handleResizeEvent(event) { super.sendEvent(event) }
            return
        }

        // Intercept at the panel so the menu works over both native drag areas and SwiftUI controls.
        let menu = NSMenu()
        menu.addItem(appearanceMenu(String(localized: "大小"), choices: FloatingPlayerSize.allCases,
                                   selected: settings.floatingPlayerSize, title: \.displayName))
        menu.addItem(appearanceMenu(String(localized: "透明度"), choices: FloatingPlayerTransparency.allCases,
                                   selected: settings.floatingPlayerTransparency, title: \.displayName))
        NSMenu.popUpContextMenu(menu, with: event, for: contentView)
    }

    private func handleResizeEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            let location = event.locationInWindow
            let bounds = CGRect(origin: .zero, size: frame.size)
            guard let edge = FloatingPlayerResizeEdge.allCases.first(where: { $0.region(in: bounds).contains(location) }),
                  let screen else { return false }
            resizeDrag = ResizeDrag(edge: edge, frame: frame, pointerX: convertPoint(toScreen: location).x,
                                    displayBounds: screen.visibleFrame)
        case .leftMouseDragged:
            guard let resizeDrag else { return false }
            resize(using: resizeDrag, pointerX: convertPoint(toScreen: event.locationInWindow).x)
        case .leftMouseUp:
            guard let resizeDrag else { return false }
            self.resizeDrag = nil
            if frame.width != resizeDrag.frame.width {
                // Save in 100% coordinates and keep the preference if a screen edge blocked the drag.
                preferredWidth = frame.width / settings.floatingPlayerSize.scale
                UserDefaults.standard.set(Double(preferredWidth), forKey: Self.widthKey)
                rememberPosition()
            }
        default:
            return false
        }
        return true
    }

    private func resize(using drag: ResizeDrag, pointerX: CGFloat) {
        let size = settings.floatingPlayerSize
        let frame = drag.edge.resizedFrame(drag.frame, by: pointerX - drag.pointerX,
                                           minimumWidth: Self.minimumWidth * size.scale, in: drag.displayBounds)
        applyFrame(frame, for: size)
    }

    private func appearanceMenu<Value: Equatable>(_ name: String, choices: [Value], selected: Value,
                                                    title: KeyPath<Value, String>) -> NSMenuItem {
        let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: name)
        for choice in choices {
            let option = NSMenuItem(title: choice[keyPath: title], action: #selector(changeAppearance(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = choice
            option.state = choice == selected ? .on : .off
            submenu.addItem(option)
        }
        item.submenu = submenu
        return item
    }

    @objc private func changeAppearance(_ item: NSMenuItem) {
        switch item.representedObject {
        case let size as FloatingPlayerSize: settings.floatingPlayerSize = size
        case let transparency as FloatingPlayerTransparency: settings.floatingPlayerTransparency = transparency
        default: break
        }
    }

    static func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    @objc private func screenParametersChanged(_ notification: Notification) { restorePosition() }

    private func restorePosition(for size: FloatingPlayerSize? = nil, fallbackScreen: NSScreen? = nil) {
        resizeDrag = nil
        let size = size ?? settings.floatingPlayerSize
        let savedScreen = preferredPosition.flatMap { position in
            NSScreen.screens.first { $0.floatingPlayerDisplayID == position.displayID }
        }
        guard let screen = savedScreen ?? fallbackScreen ?? Self.screen(at: NSEvent.mouseLocation) ?? NSScreen.screens.first else {
            let panelSize = FloatingPlayerView.panelSize(for: size, width: preferredWidth)
            applyFrame(CGRect(origin: frame.origin, size: panelSize), for: size)
            return
        }
        let bounds = screen.visibleFrame
        let panelSize = panelSize(for: size, in: bounds)
        let origin = preferredPosition?.origin(in: bounds, size: panelSize)
            ?? NSPoint(x: bounds.maxX - panelSize.width - 16, y: bounds.minY + 16)
        position(at: origin, size: size, panelSize: panelSize, in: bounds)
    }

    func move(to origin: NSPoint, on screen: NSScreen) {
        let size = settings.floatingPlayerSize
        let bounds = screen.visibleFrame
        position(at: origin, size: size, panelSize: panelSize(for: size, in: bounds), in: bounds)
    }

    private func panelSize(for size: FloatingPlayerSize, in bounds: CGRect) -> CGSize {
        FloatingPlayerView.panelSize(for: size, width: min(preferredWidth, bounds.width / size.scale))
    }

    private func position(at origin: CGPoint, size: FloatingPlayerSize, panelSize: CGSize, in bounds: CGRect) {
        // Fit the preferred width when moving to a smaller display and restore it on a wider one.
        let origin = FloatingPlayerPosition.clamp(origin, to: bounds, size: panelSize)
        applyFrame(CGRect(origin: origin, size: panelSize), for: size)
    }

    private func applyFrame(_ frame: CGRect, for size: FloatingPlayerSize) {
        if let host = contentView as? FloatingPlayerHost {
            let width = frame.width / size.scale
            var view = host.rootView
            if view.width != width || view.size != size {
                view.width = width
                view.size = size
                host.rootView = view
            }
        }
        setFrame(frame, display: true)
    }

    func rememberPosition() {
        // Use the actual dropped frame. NSWindow.screen before ordering a newly
        // created panel can still point to the display of the opening window.
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = Self.screen(at: center), let id = screen.floatingPlayerDisplayID else { return }
        let position = FloatingPlayerPosition(displayID: id, origin: frame.origin, in: screen.visibleFrame)
        preferredPosition = position
        if let data = try? PropertyListEncoder().encode(position) {
            UserDefaults.standard.set(data, forKey: Self.positionKey)
        }
    }
}

private extension NSScreen {
    var floatingPlayerDisplayID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct FloatingPlayerPosition: Codable {
    let displayID: String
    private let offset: CGPoint

    init(displayID: String, origin: CGPoint, in bounds: CGRect) {
        self.displayID = displayID
        offset = CGPoint(x: origin.x - bounds.minX, y: origin.y - bounds.minY)
    }

    func origin(in bounds: CGRect, size: CGSize) -> CGPoint {
        Self.clamp(CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y), to: bounds, size: size)
    }

    static func clamp(_ origin: CGPoint, to bounds: CGRect, size: CGSize) -> CGPoint {
        CGPoint(x: max(bounds.minX, min(origin.x, bounds.maxX - size.width)),
                y: max(bounds.minY, min(origin.y, bounds.maxY - size.height)))
    }
}

private final class FloatingPlayerHost: NSHostingView<FloatingPlayerView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        for edge in FloatingPlayerResizeEdge.allCases {
            addCursorRect(edge.region(in: bounds), cursor: .columnResize)
        }
    }
}

enum FloatingPlayerResizeEdge: CaseIterable {
    case left, right

    func region(in bounds: CGRect) -> CGRect {
        // Keep the resize strip clear of the controls and the scrubber along the bottom.
        let width: CGFloat = 6
        return CGRect(x: self == .left ? bounds.minX : bounds.maxX - width,
                      y: bounds.midY - 12, width: width, height: 24)
    }

    func resizedFrame(_ frame: CGRect, by delta: CGFloat, minimumWidth: CGFloat, in bounds: CGRect) -> CGRect {
        let isLeft = self == .left
        let fixedX = isLeft ? frame.maxX : frame.minX
        let limit = isLeft ? fixedX - bounds.minX : bounds.maxX - fixedX
        let width = min(max(frame.width + (isLeft ? -delta : delta), minimumWidth), limit)
        return CGRect(x: isLeft ? fixedX - width : fixedX, y: frame.minY, width: width, height: frame.height)
    }
}

private struct FloatingPlayerView: View {
    static let defaultWidth: CGFloat = 372
    private static let standardHeight: CGFloat = 62

    @ObservedObject var player: PlayerService
    @ObservedObject private var lyricsCursor = PlayerService.shared.lyricsCursor
    var size: FloatingPlayerSize
    var width: CGFloat
    @State var isPinned: Bool
    let setPinned: (Bool) -> Void
    @State private var scrubbingTime: TimeInterval?
    @State private var isHovering = false
    @State private var isArtworkHovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    static func panelSize(for size: FloatingPlayerSize, width: CGFloat) -> CGSize {
        CGSize(width: width * size.scale, height: standardHeight * size.scale)
    }

    var body: some View {
        let panelSize = Self.panelSize(for: size, width: width)
        let cornerRadius: CGFloat = 14
        let outline = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // Lay out at the chosen width before scaling so every control stays in proportion.
        content
            .frame(width: width, height: Self.standardHeight)
            .background { FloatingPlayerDragArea(artistNames: nil) }
            .background(.regularMaterial, in: outline)
            .overlay {
                FloatingPlayerProgressBorder(outline: outline, clock: player.clock,
                                             duration: player.duration, scrubbingTime: scrubbingTime)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                // Keep seeking horizontal even as the progress indicator wraps around the window.
                ScrubberLane(showsTrack: false, onScrub: { scrubbingTime = $0 })
                    .environmentObject(player)
                    .id(player.currentTrack?.id)
                    .padding(.horizontal, cornerRadius)
            }
            .clipShape(outline)
            .scaleEffect(size.scale, anchor: .topLeading)
            .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
            .onHover { isHovering = $0 }
    }

    private var content: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                artwork
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: player.currentTrack?.name ?? String(localized: "未在播放"))
                        .font(.system(size: 13, weight: .semibold))
                    FloatingPlayerTime(clock: player.clock, duration: player.duration, scrubbingTime: scrubbingTime)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay { FloatingPlayerDragArea(artistNames: player.currentTrack?.artistNames) }
                .accessibilityElement(children: .combine)
            }

            ZStack(alignment: .trailing) {
                if !isHovering, !voiceOverEnabled, let currentLyric {
                    Text(verbatim: currentLyric)
                        .font(.system(size: 12, weight: .medium))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .padding(.trailing, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    transportControls
                }
            }
            // Reserve enough room for both presentations and keep the song info still on hover.
            .frame(width: width / 2, alignment: .trailing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
    }

    private var currentLyric: String? {
        guard let lyrics = player.lyrics, !lyrics.isInstrumental,
              let index = lyricsCursor.activeIndex, lyrics.lines.indices.contains(index) else { return nil }
        let text = lyrics.lines[index].text
        return text.isEmpty ? nil : text
    }

    private var artwork: some View {
        let track = player.currentTrack
        let url = track?.album.picUrl?.resizedImageURL(128)
        return FloatingPlayerArtwork(url: url)
            .id(url)
            .accessibilityHidden(true)
            .overlay { FloatingPlayerDragArea(artistNames: track?.artistNames) }
            .overlay {
                if (isArtworkHovered || voiceOverEnabled), let track {
                    LikeButton(trackID: track.id, size: 13, diameter: 26)
                        .environmentObject(AccountStore.shared)
                        .background(.regularMaterial, in: Circle())
                }
            }
            .onHover { isArtworkHovered = $0 }
    }

    private var transportControls: some View {
        HStack(spacing: 3) {
            PlayerIconButton(icon: "backward.end.fill", size: 13, diameter: 26,
                             disabled: !player.hasCurrentTrack || player.isFMMode) { player.previous() }
                .accessibilityLabel("上一首")
                .help("上一首")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .offset(x: player.isPlaying ? 0 : 1)
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Theme.accent, in: Circle())
            }
            .buttonStyle(.pressable)
            .disabled(!player.hasCurrentTrack)
            .opacity(player.hasCurrentTrack ? 1 : 0.35)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            .help(player.isPlaying ? "暂停" : "播放")
            PlayerIconButton(icon: "forward.end.fill", size: 13, diameter: 26,
                             disabled: !player.hasCurrentTrack) { player.next() }
                .accessibilityLabel("下一首")
                .help("下一首")
            PlayerIconButton(icon: isPinned ? "pin.fill" : "pin", size: 12, diameter: 24,
                             isActive: isPinned) {
                isPinned.toggle()
                setPinned(isPinned)
            }
            .accessibilityLabel(isPinned ? "取消置顶悬浮播放器" : "置顶悬浮播放器")
            .accessibilityAddTraits(isPinned ? .isSelected : [])
            .help(isPinned ? "取消置顶悬浮播放器" : "置顶悬浮播放器")
            PlayerIconButton(icon: "xmark", size: 10, diameter: 22) {
                FloatingPlayerController.shared.close()
            }
            .accessibilityLabel("关闭悬浮播放器")
            .help("关闭悬浮播放器")
        }
    }
}

private struct FloatingPlayerProgressBorder: View {
    let outline: RoundedRectangle
    @ObservedObject var clock: PlaybackClock
    let duration: TimeInterval
    let scrubbingTime: TimeInterval?

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max((scrubbingTime ?? clock.progress) / duration, 0), 1)
    }

    var body: some View {
        let lineWidth: CGFloat = 2
        outline.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
            .overlay {
                // Mirror the outline's starting point to fill across the bottom from left to right.
                outline.inset(by: lineWidth / 2)
                    .trim(from: 0, to: fraction)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .scaleEffect(x: -1)
            }
            .accessibilityHidden(true)
    }
}

private struct FloatingPlayerTime: View {
    @ObservedObject var clock: PlaybackClock
    let duration: TimeInterval
    let scrubbingTime: TimeInterval?

    var body: some View {
        Text(verbatim: "\(Formatters.duration(scrubbingTime ?? clock.progress)) / \(Formatters.duration(duration))")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

private struct FloatingPlayerArtwork: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").foregroundStyle(.secondary)
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task {
            // The regular cached image view follows main-window visibility.
            // This panel has its own lifetime even while that window is minimized.
            guard let url else { return }
            let result = await ImageCache.shared.image(for: url) { preview in
                guard !Task.isCancelled else { return }
                image = preview
            }
            guard !Task.isCancelled, let result else { return }
            image = result
        }
    }
}

private struct FloatingPlayerDragArea: NSViewRepresentable {
    let artistNames: String?

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.toolTip = artistNames
    }

    final class DragView: NSView {
        private var anchor: NSPoint?
        private var didMove = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            didMove = false
            if event.clickCount == 2 {
                anchor = nil
                _ = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
            } else {
                anchor = event.locationInWindow
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let anchor, let panel = window as? FloatingPlayerPanel else { return }
            let pointer = panel.convertPoint(toScreen: event.locationInWindow)
            guard let screen = FloatingPlayerPanel.screen(at: pointer) ?? panel.screen else { return }
            panel.move(to: NSPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y), on: screen)
            didMove = true
        }

        override func mouseUp(with event: NSEvent) {
            if didMove { (window as? FloatingPlayerPanel)?.rememberPosition() }
            anchor = nil
        }
    }
}
