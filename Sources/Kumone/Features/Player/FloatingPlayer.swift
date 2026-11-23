import AppKit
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
    private static let positionKey = "floatingPlayer.position"
    private static let pinKey = "floatingPlayer.pinned"
    private var preferredPosition: FloatingPlayerPosition?

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 372, height: 62),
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

        let view = FloatingPlayerView(player: .shared, isPinned: pinned) { [weak self] pinned in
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
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    override func close() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        super.close()
    }

    static func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    @objc private func screenParametersChanged(_ notification: Notification) { restorePosition() }

    private func restorePosition() {
        let savedScreen = preferredPosition.flatMap { position in
            NSScreen.screens.first { $0.floatingPlayerDisplayID == position.displayID }
        }
        guard let screen = savedScreen ?? Self.screen(at: NSEvent.mouseLocation) ?? NSScreen.screens.first else { return }
        let bounds = screen.visibleFrame
        let origin = preferredPosition?.origin(in: bounds, size: frame.size)
            ?? NSPoint(x: bounds.maxX - frame.width - 16, y: bounds.minY + 16)
        move(to: origin, on: screen)
    }

    func move(to origin: NSPoint, on screen: NSScreen) {
        // A display may sit left of or below the primary display. Clamp against
        // its actual visible origin so the controls clear the Dock and menu bar.
        setFrameOrigin(FloatingPlayerPosition.clamp(origin, to: screen.visibleFrame, size: frame.size))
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
}

private struct FloatingPlayerView: View {
    @ObservedObject var player: PlayerService
    @State var isPinned: Bool
    let setPinned: (Bool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 10) {
                let url = player.currentTrack?.album.picUrl?.resizedImageURL(128)
                FloatingPlayerArtwork(url: url)
                    .id(url)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: player.currentTrack?.name ?? String(localized: "未在播放"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: player.currentTrack?.artistNames ?? "Liltiva")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .overlay { FloatingPlayerDragArea() }
            .accessibilityElement(children: .combine)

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
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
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
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        private var anchor = NSPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            anchor = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let panel = window as? FloatingPlayerPanel else { return }
            let pointer = panel.convertPoint(toScreen: event.locationInWindow)
            guard let screen = FloatingPlayerPanel.screen(at: pointer) ?? panel.screen else { return }
            panel.move(to: NSPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y), on: screen)
        }

        override func mouseUp(with event: NSEvent) {
            (window as? FloatingPlayerPanel)?.rememberPosition()
        }
    }
}
