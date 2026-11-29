import SwiftUI

struct PlaylistCardPreview {
    let destination: Destination
    let title: String
    let coverURL: URL?

    init(_ playlist: PlaylistSummary, coverPixels: Int = 384) {
        self.init(destination: .playlist(playlist.id), title: playlist.name,
                  coverURL: playlist.coverURL?.resizedImageURL(coverPixels))
    }

    init(destination: Destination, title: String, coverURL: URL?) {
        self.destination = destination
        self.title = title
        self.coverURL = coverURL
    }

    func matches(_ playlistID: Int) -> Bool {
        destination == .playlist(playlistID) || destination == .radarPlaylist(playlistID)
    }
}

private final class PlaylistCardFrame {
    var rect = CGRect.zero
}

extension EnvironmentValues {
    @Entry var playlistCardPreview: PlaylistCardPreview? = nil
    @Entry fileprivate var playlistCoverFlight: PlaylistCoverFlight? = nil
    @Entry fileprivate var playlistCardFrame: PlaylistCardFrame? = nil
    @Entry fileprivate var beginPlaylistCover: (PlaylistCardPreview, CGRect) -> Void = { _, _ in }
}

/// A card can contain badges, captions and a separate play button. Capture
/// only its artwork, in the coordinate space that survives the navigation push.
private struct PlaylistCoverSource: ViewModifier {
    @Environment(\.playlistCardFrame) private var location

    func body(content: Content) -> some View {
        if let location {
            content.onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(PlaylistCardTransition.space))
            } action: { location.rect = $0 }
        } else {
            content
        }
    }
}

extension View {
    func playlistCoverSource() -> some View { modifier(PlaylistCoverSource()) }
}

struct PlaylistCardLink<Label: View>: View {
    let preview: PlaylistCardPreview
    @ViewBuilder let label: (URL?) -> Label
    @Environment(\.openDestination) private var openDestination
    @Environment(\.beginPlaylistCover) private var beginCover
    // Scrolling updates the rect without invalidating the card's render tree.
    @State private var location = PlaylistCardFrame()

    var body: some View {
        Button {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                beginCover(preview, location.rect)
                openDestination(preview.destination)
            }
        } label: {
            label(preview.coverURL)
                .environment(\.playlistCardFrame, location)
        }
    }
}

/// AppKit hosts the loaded header in a table cell, outside the card's SwiftUI
/// tree. The stack overlay carries the cover between those two coordinate spaces.
struct PlaylistCardTransition: ViewModifier {
    static let space = "playlist-navigation"
    let destination: Destination?
    let accountScope: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var preview: PlaylistCardPreview?
    @State private var flight: PlaylistCoverFlight?

    func body(content: Content) -> some View {
        content
            .environment(\.playlistCardPreview, preview)
            .environment(\.playlistCoverFlight, flight)
            .environment(\.beginPlaylistCover) { preview, source in
                self.preview = preview
                flight = !reduceMotion && !source.isEmpty ? PlaylistCoverFlight(preview: preview, source: source) : nil
            }
            .overlay {
                if let flight, flight.preview.destination == destination, !reduceMotion {
                    MovingCover(flight: flight) {
                        if self.flight === flight { self.flight = nil }
                    }
                    .id(flight.id)
                    .background(PlaylistFrameProbe(flight: flight, isHeader: false))
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: Self.space)
            .onChange(of: destination) { _, destination in
                if preview?.destination != destination {
                    flight = nil
                    preview = nil
                }
            }
            .onChange(of: accountScope) {
                preview = nil
                flight = nil
            }
            .onChange(of: reduceMotion) { if reduceMotion { flight = nil } }
    }

    private struct MovingCover: View {
        @ObservedObject var flight: PlaylistCoverFlight
        let finished: () -> Void
        @State private var landed = false

        var body: some View {
            let rect = (landed ? flight.target : nil) ?? flight.source
            PlaylistHeaderBackdrop(url: flight.preview.coverURL, expanded: landed)
                .frame(width: rect.width, height: rect.height)
                .clipShape(RoundedRectangle(cornerRadius: landed ? 0 : Theme.Radius.standard))
                .position(x: rect.midX, y: rect.midY)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: flight.target, initial: true) {
                    guard !landed, flight.target != nil else { return }
                    withAnimation(.easeInOut(duration: 0.36), completionCriteria: .removed) {
                        landed = true
                    } completion: { finished() }
                }
        }
    }
}

/// Width and height alone cannot locate a header hosted in an NSTableView.
/// Ask AppKit for the actual destination in the navigation overlay's coordinates.
private final class PlaylistCoverFlight: ObservableObject, Identifiable {
    let id = UUID()
    let preview: PlaylistCardPreview
    let source: CGRect
    @Published private(set) var target: CGRect?
    weak var header: NSView?
    weak var viewport: NSView?

    init(preview: PlaylistCardPreview, source: CGRect) {
        self.preview = preview
        self.source = source
    }

    @MainActor func measure() {
        guard let header, let viewport, let window = viewport.window, header.window === window,
              !header.bounds.isEmpty, !viewport.bounds.isEmpty else { return }
        let rect = header.convert(header.bounds, to: viewport)
        if target != rect { target = rect }
    }
}

private struct PlaylistFrameProbe: NSViewRepresentable {
    let flight: PlaylistCoverFlight
    let isHeader: Bool

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Probe, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.flight = flight
        if isHeader { flight.header = view } else { flight.viewport = view }
        view.scheduleMeasurement()
    }

    final class Probe: NSView {
        weak var flight: PlaylistCoverFlight?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            scheduleMeasurement()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleMeasurement()
        }

        func scheduleMeasurement() {
            // SwiftUI finishes positioning both hosts at the end of this pass.
            DispatchQueue.main.async { [weak flight] in flight?.measure() }
        }
    }
}

/// Loaded and pending headers both publish their bounds. Keep the stationary
/// backdrop hidden until the moving photograph exactly covers its destination.
struct PlaylistHeaderBackdropLayer: View {
    let url: URL?
    let cardURL: URL?
    let playlistID: Int
    @Environment(\.playlistCoverFlight) private var flight

    var body: some View {
        if let flight, flight.preview.matches(playlistID) {
            PlaylistFrameProbe(flight: flight, isHeader: true)
        } else {
            PlaylistHeaderBackdrop(url: url, cardURL: cardURL, expanded: true)
        }
    }
}

private struct PlaylistHeaderBackdrop: View {
    let url: URL?
    var cardURL: URL?
    let expanded: Bool

    var body: some View {
        ZStack {
            Theme.accent.opacity(expanded ? 0.08 : 0)
            PlaylistHeaderArtwork(url: url, cardURL: cardURL)
                .opacity(expanded ? 0.30 : 1)
        }
        .clipped()
        // The same crop and masks form both the last animation frame and the
        // resting header. Keep the title and track list on their native surface.
        .mask(LinearGradient(colors: [.black.opacity(expanded ? 0 : 1),
                                      .black.opacity(expanded ? 0.22 : 1), .black],
                             startPoint: .leading, endPoint: .trailing))
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.45),
                                     .init(color: .black.opacity(expanded ? 0 : 1), location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct PlaylistHeaderArtwork: View {
    let url: URL?
    var cardURL: URL?
    var liked = false

    var body: some View {
        CachedAsyncImage(url: url) {
            // Keep the clicked cover visible if the server supplies a different
            // photograph. Its replacement is drawn above it as soon as it loads.
            if let cardURL, cardURL != url {
                CachedAsyncImage(url: cardURL, animated: false) { placeholder }
            } else {
                placeholder
            }
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Theme.accent.opacity(0.1)
            Image(systemName: liked ? "heart.fill" : "music.note.list")
                .font(.system(size: 32))
                .foregroundStyle(Theme.accent)
        }
    }
}
