import SwiftUI


struct PlaylistDetailView: View {
    let playlistID: Int
    var isLikedList = false
    var recommendationContext: RecommendationContext?

    @StateObject private var model: PlaylistContent
    @State private var offlineOnly = false
    @AppStorage private var songLayout: PlaylistDisplayLayout
    private let downloads = DownloadManager.shared
    @EnvironmentObject private var account: AccountStore
    @Environment(\.playlistCardPreview) private var cardPreview

    init(playlistID: Int, isLikedList: Bool = false, recommendationContext: RecommendationContext? = nil) {
        self.playlistID = playlistID
        self.isLikedList = isLikedList
        self.recommendationContext = recommendationContext
        _model = StateObject(wrappedValue: PlaylistContent(playlistID: playlistID, sortDefaults: .standard))
        _songLayout = AppStorage(wrappedValue: .list, "playlist.songLayout.\(playlistID)")
    }

    private var isOwnPlaylist: Bool {
        guard let userID = account.authenticatedAccountID else { return false }
        return model.detail?.creator?.userId == userID
    }

    private var isLikedPlaylist: Bool {
        isLikedList || account.likedSongsPlaylist?.id == playlistID
    }

    private struct LoadKey: Equatable {
        let playlistID: Int
        let accountScope: String?
        let isConnected: Bool?
    }

    var body: some View {
        let connection = downloads.availability.isConnected
        onlineContent
            .task(id: LoadKey(playlistID: playlistID, accountScope: account.offlineScope, isConnected: connection)) {
                await loadPlaylist()
            }
            .task(id: offlineOnly ? account.offlineScope ?? "" : nil) {
                if offlineOnly { await downloads.refreshOfflineAvailability() }
            }
            .toolbar {
                if model.errorMessage != nil, connection == true, model.detail != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { Task { await loadPlaylist() } } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel("重试")
                            .help("重试")
                    }
                }
            }
    }

    private func loadPlaylist() async {
        await model.load(allowNetwork: downloads.availability.isConnected != false,
                         summary: summary)
    }

    @ViewBuilder
    private var onlineContent: some View {
        Group {
            if model.loadedScope == account.offlineScope, let detail = model.detail {
                let availableIDs = offlineOnly ? downloads.offlinePlayableTrackIDs(for: account.offlineScope) : nil
                let tracks = model.filteredTracks(availableIDs: availableIDs)
                PlaylistSongBrowser(layout: songLayout, trackList: trackList(tracks, detail: detail),
                                    footerHeight: desktopFooterHeight(detail, resultsAreEmpty: tracks.isEmpty)) { playAll in
                    playlistHeader(detail, playAll: playAll)
                } footer: {
                    VStack(spacing: 20) {
                        playlistStatus(detail, resultsAreEmpty: tracks.isEmpty)
                        PlayerClearanceSpacer()
                    }
                }
            } else {
                ScrollView { playlistContents }
            }
        }
        .clipped()
        .navigationTitle(playlistTitle(model.loadedScope == account.offlineScope ? model.detail : nil))
    }

    private func desktopFooterHeight(_ detail: PlaylistDetail, resultsAreEmpty: Bool) -> CGFloat {
        let clearance = Theme.Layout.playerChromeClearance + Theme.Layout.scrollBreathingMargin + 20
        if model.isLoading || model.isLoadingMore || model.isOrdering { return clearance + 60 }
        if resultsAreEmpty { return clearance + 100 }
        if model.tracks.count < detail.trackCount { return clearance + 40 }
        return clearance
    }

    private func trackList(_ tracks: [Track], detail: PlaylistDetail) -> TrackListView {
        TrackListView(
            tracks: tracks,
            style: .playlistCompact,
            privileges: model.privileges,
            source: .playlist(playlistID),
            context: .playlist(id: playlistID, name: detail.name),
            removableFromPlaylistID: isOwnPlaylist ? playlistID : nil,
            onRemoved: { track in Task { await model.remove(track) } },
            recommendationContext: recommendationContext,
            onRecommendationReduced: { model.replaceRecommendation($0, with: $1) },
            offlineOnly: offlineOnly
        )
    }

    @ViewBuilder
    private var playlistContents: some View {
        playlistHeader(nil)
        if !model.isLoading {
            if let message = model.errorMessage {
                ErrorStateView(message: message) { Task { await loadPlaylist() } }
                    .frame(minHeight: 400)
            } else {
                EmptyStateView(icon: "music.note.list", title: "联网后载入歌曲")
                    .frame(minHeight: 400)
            }
        }
        PlayerClearanceSpacer()
    }

    @ViewBuilder
    private func playlistStatus(_ detail: PlaylistDetail, resultsAreEmpty: Bool) -> some View {
        if model.isLoading || model.isLoadingMore || model.isOrdering {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
            .padding(.vertical, 12)
        } else if model.tracks.isEmpty {
            Text(detail.trackCount == 0 ? String(localized: "歌单暂无歌曲") : String(localized: "联网后载入歌曲"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else if resultsAreEmpty {
            Text(offlineOnly && PlaylistTrackSearch(model.filter).isEmpty
                 ? String(localized: "暂无可离线播放的歌曲") : String(localized: "没有匹配的歌曲"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else if model.tracks.count < detail.trackCount {
            Text("已载入 \(model.tracks.count)/\(detail.trackCount) 首")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Layout.contentInset)
        }

    }

    // MARK: - Header

    private var preview: PlaylistCardPreview? {
        cardPreview?.matches(playlistID) == true ? cardPreview : nil
    }

    private var summary: PlaylistSummary? { account.userPlaylists.first { $0.id == playlistID } }

    private func playlistTitle(_ detail: PlaylistDetail?) -> String {
        if isLikedPlaylist { return String(localized: "我喜欢的音乐") }
        return detail?.name ?? preview?.title ?? summary?.name ?? String(localized: "歌单")
    }

    private func playlistHeader(_ detail: PlaylistDetail?, playAll: PlaylistPlayAllButton? = nil) -> some View {
        let coverURL = detail?.coverImgUrl?.resizedImageURL(384) ?? preview?.coverURL
            ?? summary?.coverURL?.resizedImageURL(384)
        return SongCollectionHeader(title: playlistTitle(detail)) {
            PlaylistHeaderArtwork(url: coverURL, cardURL: preview?.coverURL, liked: isLikedPlaylist)
        } metadata: {
            if let detail {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(detail.trackCount) 首")
                        .monospacedDigit()
                        .layoutPriority(1)
                    if detail.updateTime > 0 {
                        Text("更新于 \(Formatters.date(fromMS: detail.updateTime))").monospacedDigit()
                    }
                    if !isLikedPlaylist, !isOwnPlaylist, let creator = detail.creator {
                        Text(creator.nickname)
                    }
                }
            } else if model.isLoading {
                SkeletonView(cornerRadius: 4).frame(maxWidth: 160).frame(height: 12)
            } else {
                Text("联网后载入歌曲")
            }
        } summary: {
            Color.clear
        } actions: {
            if let detail, let playAll { actionRow(detail, playAll: playAll) }
            else if model.isLoading { pendingActions }
            else { Color.clear }
        }
        .songCollectionHeaderPadding()
        .background {
            PlaylistHeaderBackdropLayer(url: coverURL, cardURL: preview?.coverURL, playlistID: playlistID)
        }
    }

    private func actionRow(_ detail: PlaylistDetail, playAll: PlaylistPlayAllButton) -> some View {
        let showsSubscribe = !isLikedPlaylist && !isOwnPlaylist && account.isLoggedIn
        return PlaylistSongActions(playAll: playAll, layout: $songLayout, sortOrder: $model.sortOrder,
                                   filter: $model.filter, offlineOnly: $offlineOnly, sortsByAddition: isLikedPlaylist,
                                   hasExtraAction: showsSubscribe) {
            downloadButton(detail)
        } extra: {
            Button {
                toggleSubscribe(detail)
            } label: {
                Image(systemName: detail.subscribed ? "checkmark" : "plus")
            }
            .buttonStyle(SongCollectionActionStyle(iconOnly: true))
            .accessibilityLabel(detail.subscribed ? String(localized: "已收藏") : String(localized: "收藏"))
            .help(detail.subscribed ? String(localized: "已收藏") : String(localized: "收藏"))
        }
    }

    private func toggleSubscribe(_ detail: PlaylistDetail) {
        Task {
            do {
                try await NeteaseAPI.subscribePlaylist(id: detail.id, subscribe: !detail.subscribed)
                model.detail?.subscribed.toggle()
                await account.refreshLibrary()
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func downloadButton(_ detail: PlaylistDetail, compact: Bool = false) -> some View {
        DownloadCollectionButton(tracks: model.tracks, owner: "playlist:\(playlistID)", name: detail.name,
                                 enabled: model.canDownloadAll, compact: compact, usesCollectionStyle: true)
            .accessibilityHint("等待歌单完整加载后下载全部歌曲")
    }

    private var pendingActions: some View {
        SongCollectionActionRow {
            SkeletonView(cornerRadius: 8)
        } secondary: {
            SkeletonView(cornerRadius: 8)
        } tertiary: {
            Color.clear
        } search: {
            SkeletonView(cornerRadius: 8)
        }
    }
}
