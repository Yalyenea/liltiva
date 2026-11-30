import SwiftUI

// MARK: - 最近播放

struct RecentsView: View {
    @StateObject private var model = CachedContent<[RecentPlay]>()
    @State private var filter = ""
    @AppStorage("playlist.songLayout.recents") private var songLayout: PlaylistDisplayLayout = .list
    @AppStorage("playlist.sort.recents") private var sortOrder: PlaylistTrackSort = .addedNewestFirst

    @EnvironmentObject private var account: AccountStore
    @Environment(\.locale) private var locale

    var body: some View {
        OrderedPlaylistEntries(entries: records, order: sortOrder, track: { $0.song }) { ordered, sorting in
            page(displayed: PlaylistTrackSearch(filter).filtered(ordered, by: \.song), sorting: sorting)
        }
    }

    private func page(displayed: [RecentPlay], sorting: Bool) -> some View {
        let timeStyle = Date.RelativeFormatStyle(presentation: .named, locale: locale)
        let trackList = TrackListView(tracks: displayed.map(\.song), style: .playlistCompact, context: .recents,
                                      trailingText: { index in
                                          displayed[index].playedAt.map { min($0, .now).formatted(timeStyle) }
                                      })
        return PlaylistSongBrowser(layout: songLayout, trackList: trackList) { playAll in
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "最近播放"), systemImage: "clock") {
                    EmptyView()
                } actions: {
                    PlaylistSongActions(playAll: playAll, layout: $songLayout, sortOrder: $sortOrder, filter: $filter) {
                        Button { Task { await load(force: true) } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                        .accessibilityLabel("刷新").help("刷新")
                        .disabled(model.isRefreshing || account.authenticatedAccountID == nil)
                    } extra: {
                        EmptyView()
                    }
                }
                .songCollectionHeaderPadding()
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if model.isLoading || sorting {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let error = model.error, model.value == nil {
                    ErrorStateView(message: error) { Task { await load(force: true) } }
                        .frame(minHeight: 300)
                } else if records.isEmpty {
                    EmptyStateView(icon: "clock", title: "暂无播放记录")
                        .frame(minHeight: 300)
                } else if displayed.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲")
                        .frame(minHeight: 300)
                }
                if let error = model.error, model.value != nil {
                    HStack {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await load(force: true) } }
                    }.font(.callout).padding(.horizontal, Theme.Layout.contentInset)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("最近播放")
        .onChange(of: account.authenticatedAccountID) { _, _ in filter = "" }
        .task(id: account.socialSession) {
            await load()
        }
    }

    private var records: [RecentPlay] {
        model.scope == account.offlineScope && account.authenticatedAccountID != nil ? model.value ?? [] : []
    }

    private func load(force: Bool = false) async {
        let session = account.socialSession
        let scope = session == nil ? nil : account.offlineScope
        await model.load(key: NeteaseAPI.recentSongsCacheKey, scope: scope, session: session,
                         maxAge: NeteaseAPI.recentSongsCacheMaxAge, force: force,
                         current: { account.offlineScope == scope && account.socialSession == session }) {
            try await NeteaseAPI.recentSongs()
        }
    }
}

// MARK: - 音乐云盘

struct CloudView: View {
    @ObservedObject private var model = CloudContent.shared
    @EnvironmentObject private var account: AccountStore
    @State private var filter = ""
    @AppStorage("playlist.songLayout.cloud") private var songLayout: PlaylistDisplayLayout = .list
    @AppStorage("playlist.sort.cloud") private var sortOrder: PlaylistTrackSort = .addedNewestFirst

    private struct OrderRequest: Equatable {
        let revision: Int
        let sort: PlaylistTrackSort
    }

    private var currentScope: Bool {
        model.matchesAccount(scope: account.offlineScope, session: account.socialSession)
    }

    var body: some View {
        let request = currentScope ? OrderRequest(revision: model.displayRevision, sort: sortOrder) : nil
        let results = currentScope ? model.tracks(matching: filter, sort: sortOrder) : []
        let displayed = results ?? []
        let trackList = TrackListView(tracks: displayed, style: .playlistCompact, source: .cloud, context: .cloud)
        PlaylistSongBrowser(layout: songLayout, trackList: trackList) { playAll in
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "音乐云盘"), subtitle: sizeInfo,
                                          systemImage: "icloud") {
                    EmptyView()
                } actions: {
                    PlaylistSongActions(playAll: playAll, layout: $songLayout, sortOrder: $sortOrder, filter: $filter,
                                        searchPlaceholder: String(localized: "搜索云盘内歌曲")) {
                        Button { Task { await model.load(force: true) } } label: {
                            Image(systemName: "arrow.clockwise")
                                .opacity(model.isRefreshing && !model.isLoading ? 0 : 1)
                                .overlay {
                                    if model.isRefreshing, !model.isLoading {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                        }
                        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                        .accessibilityLabel("刷新").help("刷新")
                        .disabled(model.isRefreshing || account.authenticatedAccountID == nil)
                    } extra: {
                        EmptyView()
                    }
                }
                .songCollectionHeaderPadding()
            }
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if model.isLoading || results == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let message = model.errorMessage, model.snapshot == nil {
                    ErrorStateView(message: message) { Task { await model.load(force: true) } }
                        .frame(minHeight: 300)
                } else if displayed.isEmpty && (!currentScope || !model.hasTracks) {
                    EmptyStateView(icon: "icloud", title: "云盘还没有歌曲")
                        .frame(minHeight: 300)
                } else if displayed.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲")
                        .frame(minHeight: 300)
                }
                if let message = model.errorMessage, model.snapshot != nil {
                    HStack(spacing: 8) {
                        Text(message).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.load(force: true) } }
                            .disabled(model.isRefreshing)
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("音乐云盘")
        // The shared snapshot stays available for playback after leaving the page.
        .onDisappear { model.discardDisplayedTracks() }
        .task(id: request) {
            if let request { await model.prepareOrdering(request.sort, revision: request.revision) }
        }
        .onChange(of: account.authenticatedAccountID) { _, _ in filter = "" }
        .task(id: account.socialSession) { await model.load() }
    }

    private var sizeInfo: String? {
        guard currentScope,
              let size = model.snapshot?.size, let max = model.snapshot?.maxSize, max > 0 else { return nil }
        let used = String(format: "%.1f", Double(size) / 1_073_741_824)
        let total = String(format: "%.0f", Double(max) / 1_073_741_824)
        return String(localized: "已使用 \(used) GB / \(total) GB")
    }
}
