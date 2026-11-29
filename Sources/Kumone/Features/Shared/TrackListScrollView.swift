import SwiftUI

/// A complete song-list page: one scroll owner, reusable desktop rows and
/// content-sized chrome. Mobile keeps the existing lazy stack and spacing.
struct TrackListScrollView<Header: View, Rows: View, Footer: View>: View {
    let trackIDs: [Int]
    var style: TrackRowStyle = .full
    var spacing: CGFloat = 20
    var headerHeight: CGFloat? = nil
    @ViewBuilder var header: () -> Header
    @ViewBuilder var rows: (TrackListView.Layout) -> Rows
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        TrackTable(
            trackIDs: trackIDs,
            header: AnyView(header().padding(.bottom, spacing)),
            footer: AnyView(footer().padding(.top, spacing)),
            headerHeight: headerHeight,
            rowHeight: style.desktopRowHeight + 1
        ) { index in
            AnyView(rows(.singleRow(index)))
        }
        .clipped()
    }
}

/// Both playlist presentations use the same filtered track order, page header and playback actions.
struct PlaylistSongBrowser<Header: View, Footer: View>: View {
    let layout: PlaylistDisplayLayout
    let trackList: TrackListView
    var footerHeight: CGFloat? = nil
    @ViewBuilder var header: (PlaylistPlayAllButton) -> Header
    @ViewBuilder var footer: () -> Footer
    @EnvironmentObject private var account: AccountStore

    var body: some View {
        let trackIDs = trackList.tracks.map(\.id)
        let scope = account.offlineScope
        let playCollection = { account.offlineScope == scope && trackList.play(in: account) }
        let playAll = PlaylistPlayAllButton(isEnabled: trackList.canPlay(in: account), play: playCollection)
        switch layout {
        case .list:
            TrackTable(trackIDs: trackIDs, header: AnyView(header(playAll)), footer: AnyView(footer().padding(.top, 20)),
                       footerHeight: footerHeight, rowHeight: trackList.style.desktopRowHeight + 1,
                       playCollection: playCollection) { index in
                AnyView(trackList.withLayout(.singleRow(index)).padding(.horizontal, Theme.Layout.contentInset - 10))
            }
        case .grid:
            PlaylistSongGrid(trackIDs: trackIDs, playCollection: playCollection) {
                header(playAll)
            } footer: {
                footer()
            } cell: { index in
                trackList.withLayout(.gridItem(index))
            }
        }
    }
}
