import SwiftUI

/// A complete song-list page: one scroll owner, reusable desktop rows and
/// content-sized chrome. Mobile keeps the existing lazy stack and spacing.
struct TrackListScrollView<Header: View, Rows: View, Footer: View>: View {
    let trackIDs: [Int]
    var style: TrackRowStyle = .full
    var spacing: CGFloat = 20
    var headerHeight: CGFloat? = nil
    var playCollection: (() -> Bool)? = nil
    @ViewBuilder var header: () -> Header
    @ViewBuilder var rows: (TrackListView.Layout) -> Rows
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        TrackTable(
            trackIDs: trackIDs,
            header: AnyView(header().padding(.bottom, spacing)),
            footer: AnyView(footer().padding(.top, spacing)),
            headerHeight: headerHeight,
            rowHeight: style.desktopRowHeight + 1,
            playCollection: playCollection
        ) { index in
            AnyView(rows(.singleRow(index)))
        }
        .clipped()
    }
}

/// Both playlist presentations use the same filtered track order, page header and playback actions.
struct PlaylistSongBrowser<Header: View, Song: View, Footer: View>: View {
    let layout: PlaylistDisplayLayout
    let trackIDs: [Int]
    var footerHeight: CGFloat? = nil
    let playCollection: () -> Bool
    @ViewBuilder var header: () -> Header
    @ViewBuilder var song: (TrackListView.Layout) -> Song
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        switch layout {
        case .list:
            TrackTable(trackIDs: trackIDs, header: AnyView(header()), footer: AnyView(footer().padding(.top, 20)),
                       footerHeight: footerHeight, rowHeight: TrackRowStyle.playlistCompact.desktopRowHeight + 1,
                       playCollection: playCollection) { index in
                AnyView(song(.singleRow(index)).padding(.horizontal, Theme.Layout.contentInset - 10))
            }
        case .grid:
            PlaylistSongGrid(trackIDs: trackIDs, playCollection: playCollection, header: header, footer: footer) { index in
                song(.gridItem(index))
            }
        }
    }
}
