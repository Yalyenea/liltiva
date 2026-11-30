import SwiftUI

struct DailySongsView: View {
    @StateObject private var model = CachedContent<[Track]>()
    @State private var filter = ""
    @AppStorage("playlist.songLayout.daily") private var songLayout: PlaylistDisplayLayout = .list
    @AppStorage("playlist.sort.daily") private var sortOrder: PlaylistTrackSort = .addedNewestFirst

    @EnvironmentObject private var account: AccountStore

    var body: some View {
        OrderedPlaylistEntries(entries: tracks, order: sortOrder, track: { $0 }) { ordered, sorting in
            page(displayed: PlaylistTrackSearch(filter).filtered(ordered), sorting: sorting)
        }
    }

    private func page(displayed: [Track], sorting: Bool) -> some View {
        let trackList = TrackListView(tracks: displayed, style: .playlistCompact, source: .daily, context: .daily,
                                      recommendationContext: .daily, onRecommendationReduced: replaceRecommendation)
        return PlaylistSongBrowser(layout: songLayout, trackList: trackList) { playAll in
            header(playAll: playAll)
                .songCollectionHeaderPadding()
        } footer: {
            VStack(spacing: 16) {
                status(resultsAreEmpty: displayed.isEmpty, sorting: sorting)
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("每日推荐")
        .onChange(of: account.authenticatedAccountID) { _, _ in filter = "" }
        .task(id: account.socialSession) { await load() }
    }

    @ViewBuilder
    private func status(resultsAreEmpty: Bool, sorting: Bool) -> some View {
        if model.isLoading || sorting {
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        } else if account.authenticatedAccountID == nil {
            ErrorStateView(message: String(localized: "登录后才能查看每日推荐")) { Task { await load() } }
                .frame(minHeight: 300)
        } else if let errorMessage = model.error, model.value == nil {
            ErrorStateView(message: errorMessage) { Task { await load(force: true) } }
                .frame(minHeight: 300)
        } else if tracks.isEmpty {
            EmptyStateView(icon: "calendar.badge.clock", title: "暂无每日推荐")
                .frame(minHeight: 300)
        } else if resultsAreEmpty {
            EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲")
                .frame(minHeight: 300)
        }
        if let error = model.error, model.value != nil {
            HStack {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load(force: true) } }
            }.font(.callout).padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private func header(playAll: PlaylistPlayAllButton) -> some View {
        SongCollectionHeader(title: String(localized: "每日推荐")) {
            ZStack {
                Theme.accent.opacity(0.1)
                VStack(spacing: 2) {
                    Text(Date.now, format: .dateTime.month(.abbreviated))
                        .font(.system(size: 12, weight: .medium))
                    Text(Date.now, format: .dateTime.day())
                        .font(.system(size: 42, weight: .medium, design: .rounded))
                }
                .foregroundStyle(Theme.accent)
            }
            .accessibilityHidden(true)
        } metadata: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(tracks.count) 首")
                    .monospacedDigit()
                    .frame(width: 72, alignment: .leading)
                Text(dateString)
                    .monospacedDigit()
            }
        } summary: {
            Color.clear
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
    }

    @MainActor private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return formatter
    }()

    private var dateString: String { Self.dateFormatter.string(from: .now) }

    private var tracks: [Track] {
        model.scope == account.offlineScope && account.authenticatedAccountID != nil ? model.value ?? [] : []
    }

    private func replaceRecommendation(_ rejected: Track, with replacement: Track) {
        // Updating the cache must retain songs outside the current filter.
        var updated = tracks
        guard updated.replaceRecommendation(rejected, with: replacement) else { return }
        let scope = account.offlineScope, session = account.socialSession
        Task {
            guard scope == account.offlineScope, session == account.socialSession else { return }
            do { try await model.replace(updated) }
            catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }

    private func load(force: Bool = false) async {
        let session = account.socialSession
        let scope = account.authenticatedAccountID == nil ? nil : account.offlineScope
        await model.load(key: NeteaseAPI.dailyCacheKey(), scope: scope, session: session,
            maxAge: NeteaseAPI.dailyCacheMaxAge(), force: force,
            current: { account.offlineScope == scope && account.socialSession == session }) {
                try await NeteaseAPI.dailyRecommendSongs()
            }
    }
}
