import SwiftUI

// MARK: - 最近播放

struct RecentsView: View {
    @StateObject private var model = CachedContent<[RecentPlay]>()

    @EnvironmentObject private var account: AccountStore
    @Environment(\.locale) private var locale
    private let player = PlayerService.shared

    var body: some View {
        TrackListScrollView(trackIDs: records.map { $0.song.id }, style: .full, spacing: 14,
                            headerHeight: 142, playCollection: playCollection) {
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "最近播放"), systemImage: "clock") {
                    EmptyView()
                } actions: {
                    SongCollectionActionRow {
                        Button {
                            _ = playCollection()
                        } label: {
                            Label("播放全部", systemImage: "play.fill")
                        }
                        .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
                        .collectionPlaybackHint()
                        .disabled(records.isEmpty)
                    } secondary: {
                        Button { Task { await load(force: true) } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                        .accessibilityLabel("刷新").help("刷新")
                        .disabled(model.isRefreshing || account.authenticatedAccountID == nil)
                    } tertiary: {
                        Color.clear
                    } search: {
                        Color.clear
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)
            }
        } rows: { layout in
            recordList(layout: layout)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let error = model.error, model.value == nil {
                    ErrorStateView(message: error) { Task { await load(force: true) } }
                        .frame(minHeight: 300)
                } else if records.isEmpty {
                    EmptyStateView(icon: "clock", title: "暂无播放记录")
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
        .task(id: account.socialSession) {
            await load()
        }
    }

    @ViewBuilder
    private func recordList(layout: TrackListView.Layout) -> some View {
        switch layout {
        case .stack:
            LazyVStack(spacing: 1) {
                ForEach(Array(records.enumerated()), id: \.element.song.id) { index, _ in recordRow(at: index) }
            }
        case .singleRow(let index):
            recordRow(at: index)
        }
    }

    private func recordRow(at index: Int) -> some View {
        let record = records[index]
        let timeStyle = Date.RelativeFormatStyle(presentation: .named, locale: locale)
        return TrackRow(
            track: record.song,
            index: index + 1,
            totalCount: records.count,
            style: .full,
            trailingText: record.playedAt.map { min($0, .now).formatted(timeStyle) }
        ) {
            player.play(tracks: records.map(\.song), source: .none, startAt: record.song,
                        context: .recents)
        }
    }

    private var records: [RecentPlay] {
        model.scope == account.offlineScope && account.authenticatedAccountID != nil ? model.value ?? [] : []
    }

    private func playCollection() -> Bool {
        let tracks = records.map(\.song)
        guard !tracks.isEmpty else { return false }
        player.play(tracks: tracks, source: .none, context: .recents)
        return true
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

    private let player = PlayerService.shared

    var body: some View {
        let tracks = self.tracks
        let displayed = model.loadedScope == account.offlineScope ? model.tracks(matching: filter) : []
        TrackListScrollView(trackIDs: displayed.map(\.id), style: .full, spacing: 14,
                            headerHeight: 142, playCollection: playCollection) {
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "音乐云盘"), subtitle: sizeInfo,
                                          systemImage: "icloud") {
                    EmptyView()
                } actions: {
                    SongCollectionActionRow {
                        Button {
                            _ = playCollection()
                        } label: {
                            Label("播放全部", systemImage: "play.fill")
                        }
                        .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
                        .collectionPlaybackHint()
                        .disabled(tracks.isEmpty)
                    } secondary: {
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
                    } tertiary: {
                        Color.clear
                    } search: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            ShortcutSearchField(text: $filter, placeholder: String(localized: "搜索云盘内歌曲"),
                                                isPlaylistSearch: true)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .disabled(tracks.isEmpty)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)
            }
        } rows: { layout in
            TrackListView(tracks: displayed, style: .full, source: .cloud, context: .cloud,
                          layout: layout, playbackQueue: tracks)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if model.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let message = model.errorMessage, model.snapshot == nil {
                    ErrorStateView(message: message) { Task { await model.load(force: true) } }
                        .frame(minHeight: 300)
                } else if tracks.isEmpty {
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
        .onChange(of: account.authenticatedAccountID) { _, _ in filter = "" }
        .task(id: account.socialSession) { await model.load() }
    }

    private var tracks: [Track] {
        model.loadedScope == account.offlineScope ? model.tracks : []
    }

    private func playCollection() -> Bool {
        let tracks = self.tracks
        guard !tracks.isEmpty else { return false }
        player.play(tracks: tracks, source: .cloud, context: .cloud)
        return true
    }

    private var sizeInfo: String? {
        guard model.loadedScope == account.offlineScope,
              let size = model.snapshot?.size, let max = model.snapshot?.maxSize, max > 0 else { return nil }
        let used = String(format: "%.1f", Double(size) / 1_073_741_824)
        let total = String(format: "%.0f", Double(max) / 1_073_741_824)
        return String(localized: "已使用 \(used) GB / \(total) GB")
    }
}
