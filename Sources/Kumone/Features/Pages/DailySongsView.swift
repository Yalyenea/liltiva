import SwiftUI

struct DailySongsView: View {
    @StateObject private var model = CachedContent<[Track]>()
    @State private var filter = ""
    @AppStorage("playlist.songLayout.daily") private var songLayout: PlaylistDisplayLayout = .list

    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore

    var body: some View {
        let displayed = filteredTracks
        PlaylistSongBrowser(layout: songLayout, trackIDs: displayed.map(\.id), playCollection: playCollection) {
            header
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)
                .padding(.bottom, 14)
        } song: { layout in
            TrackListView(
                tracks: displayed,
                style: .playlistCompact,
                source: .daily,
                context: .daily,
                recommendationContext: .daily,
                onRecommendationReduced: { rejected, replacement in
                    var updated = tracks
                    updated.replaceRecommendation(rejected, with: replacement)
                    let scope = account.offlineScope, session = account.socialSession
                    Task {
                        guard scope == account.offlineScope, session == account.socialSession else { return }
                        do { try await model.replace(updated) }
                        catch { ToastCenter.shared.show(error.localizedDescription) }
                    }
                },
                layout: layout
            )
        } footer: {
            VStack(spacing: 16) {
                status
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("每日推荐")
        .task(id: account.socialSession) { await load() }
    }

    @ViewBuilder
    private var status: some View {
        if model.isLoading {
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
        }
        if let error = model.error, model.value != nil {
            HStack {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load(force: true) } }
            }.font(.callout).padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private var header: some View {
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
                Button { Task { await load(force: true) } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                .accessibilityLabel("刷新").help("刷新")
                .disabled(model.isRefreshing || account.authenticatedAccountID == nil)
            } tertiary: {
                PlaylistDisplayLayoutButton(layout: $songLayout)
            } search: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ShortcutSearchField(text: $filter, placeholder: String(localized: "搜索歌单内歌曲"),
                                        isPlaylistSearch: true)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var dateString: String {
        let fmt = DateFormatter()
        fmt.locale = .current
        fmt.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return fmt.string(from: .now)
    }

    private var tracks: [Track] {
        model.scope == account.offlineScope && account.authenticatedAccountID != nil ? model.value ?? [] : []
    }

    private var filteredTracks: [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tracks }
        return tracks.filter {
            $0.name.localizedStandardContains(query)
                || $0.artistNames.localizedStandardContains(query)
                || $0.album.name.localizedStandardContains(query)
        }
    }

    private func playCollection() -> Bool {
        guard !tracks.isEmpty else { return false }
        player.play(tracks: tracks, source: .daily, context: .daily)
        return true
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
