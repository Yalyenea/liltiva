import Combine
import SwiftUI

typealias PlaylistPageVisibility = CurrentValueSubject<Bool, Never>

extension MainWindowVisibility {
    func browsingVisibility(on page: PlaylistPageVisibility) -> some Publisher<Bool, Never> {
        $isOnScreen.combineLatest($isBrowsingVisible, page)
            .map { $0 && $1 && $2 }
            .removeDuplicates()
    }
}

/// NavigationStack may keep a covered AppKit view attached. Deliver disappearance
/// directly to its coordinator even when SwiftUI suspends representable updates.
private struct PlaylistPage<Content: View>: View {
    @State private var visibility = PlaylistPageVisibility(false)
    @ViewBuilder let content: (PlaylistPageVisibility) -> Content

    var body: some View {
        content(visibility)
            .onAppear { visibility.send(true) }
            .onDisappear { visibility.send(false) }
    }
}

extension ProposedViewSize {
    /// The surrounding page owns the viewport size. Asking AppKit for its
    /// fitting size would walk the constraint trees of every mounted song.
    func scrollViewportSize(current: CGSize) -> CGSize {
        let size = replacingUnspecifiedDimensions(by: current)
        return CGSize(width: size.width.isFinite ? size.width : current.width,
                      height: size.height.isFinite ? size.height : current.height)
    }
}

/// Keep sorting out of a page's body. A snapshot and its sorted rows travel
/// together so replacing the account or records cannot expose an older queue.
struct OrderedPlaylistEntries<Entry: Equatable & Sendable, Content: View>: View {
    let entries: [Entry]
    let order: PlaylistTrackSort
    let track: @Sendable (Entry) -> Track
    @ViewBuilder var content: ([Entry], Bool) -> Content

    private struct Request: Equatable {
        let entries: [Entry]
        let order: PlaylistTrackSort
    }
    @State private var prepared: (request: Request, rows: [Entry])?

    var body: some View {
        let request = Request(entries: entries, order: order)
        let immediate = entries.isEmpty || order == .addedNewestFirst
        let sortedRows = prepared.flatMap { $0.request == request ? $0.rows : nil }
        let rows = immediate ? entries : sortedRows
        return content(rows ?? [], rows == nil)
            .task(id: request) {
                guard !immediate else { prepared = nil; return }
                guard let rows = try? await order.sortedInBackground(entries, by: track), !Task.isCancelled else { return }
                prepared = (request, rows)
            }
    }
}

/// AppKit owns the rows and their scroll view. Only the page chrome is hosted.
struct TrackListScrollView<Header: View, Footer: View>: View {
    let trackList: TrackListView
    var spacing: CGFloat = 20
    @ViewBuilder var header: () -> Header
    @ViewBuilder var footer: () -> Footer
    @Environment(\.self) private var environment
    @EnvironmentObject private var account: AccountStore

    var body: some View {
        PlaylistPage { visibility in
            TrackTable(source: NativeTrackSource(list: trackList, account: account, environment: environment),
                       header: AnyView(header().padding(.bottom, spacing)),
                       footer: AnyView(footer().padding(.top, spacing)), pageVisibility: visibility)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// Both layouts display the same filtered order and use the same playback actions.
struct PlaylistSongBrowser<Header: View, Footer: View>: View {
    let layout: PlaylistDisplayLayout
    let trackList: TrackListView
    var footerHeight: CGFloat? = nil
    var hasSearchField = true
    @ViewBuilder var header: (PlaylistPlayAllButton) -> Header
    @ViewBuilder var footer: () -> Footer
    @Environment(\.self) private var environment
    @EnvironmentObject private var account: AccountStore

    var body: some View {
        let source = NativeTrackSource(list: trackList, account: account, environment: environment)
        let scope = account.offlineScope
        let playCollection = { account.offlineScope == scope && trackList.play(in: account) }
        let playAll = PlaylistPlayAllButton(isEnabled: trackList.canPlay(in: account), play: playCollection)
        let heading = AnyView(header(playAll))
        let bottom = AnyView(footer().padding(.top, 20))
        PlaylistPage { visibility in
            GeometryReader { geometry in
                let height = SongCollectionHeaderLayout.pageHeight(for: geometry.size.width)
                switch layout {
                case .list:
                    TrackTable(source: source, header: heading, footer: bottom, headerHeight: height,
                               footerHeight: footerHeight, playCollection: playCollection, pageVisibility: visibility)
                case .grid:
                    PlaylistSongGrid(source: source, header: heading, footer: bottom, headerHeight: height,
                                     footerHeight: footerHeight, hasSearchField: hasSearchField,
                                     playCollection: playCollection, pageVisibility: visibility)
                }
            }
        }
    }
}
