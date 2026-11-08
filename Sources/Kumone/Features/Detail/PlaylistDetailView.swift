import SwiftUI


struct PlaylistDetailView: View {
    let playlistID: Int
    var isLikedList = false
    var recommendationContext: RecommendationContext?

    @StateObject private var model: PlaylistContent
    @ObservedObject private var downloads = DownloadManager.shared
    // This page only sends playback commands; individual rows observe playback.
    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore

    init(playlistID: Int, isLikedList: Bool = false, recommendationContext: RecommendationContext? = nil) {
        self.playlistID = playlistID
        self.isLikedList = isLikedList
        self.recommendationContext = recommendationContext
        _model = StateObject(wrappedValue: PlaylistContent(playlistID: playlistID))
    }

    private var isOwnPlaylist: Bool {
        guard let userID = account.authenticatedAccountID else { return false }
        return model.detail?.creator?.userId == userID
    }

    private var isLikedPlaylist: Bool {
        isLikedList || account.likedSongsPlaylist?.id == playlistID
    }

    var body: some View {
        ScrollViewReader { proxy in
            onlineContent
                .task(id: "\(playlistID):\(account.offlineScope ?? ""):\(downloads.network.isKnown):\(downloads.network.connected)") {
                    await loadPlaylist()
                }
                .toolbar {
                    if model.errorMessage != nil, downloads.network.connected, model.detail != nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button { Task { await loadPlaylist() } } label: { Image(systemName: "arrow.clockwise") }
                                .accessibilityLabel("重试")
                                .help("重试")
                        }
                    }
                }
        }
    }

    private func loadPlaylist() async {
        await model.load(allowNetwork: !downloads.network.isKnown || downloads.network.connected,
                         summary: account.userPlaylists.first { $0.id == playlistID })
    }

    @ViewBuilder
    private var onlineContent: some View {
        Group {
            if model.loadedScope == account.offlineScope, let detail = model.detail {
                let tracks = model.filteredTracks
                TrackTable(
                    trackIDs: tracks.map(\.id),
                    header: AnyView(regularHeader(detail)
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .padding(.top, 16)
                        .padding(.bottom, 14)),
                    footer: AnyView(VStack(spacing: 20) {
                        playlistStatus(detail)
                        PlayerClearanceSpacer()
                    }.padding(.top, 20)),
                    headerHeight: 142,
                    footerHeight: desktopFooterHeight(detail),
                    playCollection: { playCollection(detail) }
                ) { index in
                    AnyView(trackList(tracks, layout: .singleRow(index))
                        .padding(.horizontal, Theme.Layout.contentInset - 10))
                }
            } else {
                ScrollView { playlistContents }
            }
        }
        .clipped()
        .navigationTitle(isLikedPlaylist ? String(localized: "我喜欢的音乐")
                         : model.detail?.name ?? String(localized: "歌单"))
    }

    private func desktopFooterHeight(_ detail: PlaylistDetail) -> CGFloat {
        let clearance = Theme.Layout.playerChromeClearance + Theme.Layout.scrollBreathingMargin + 20
        if model.isLoading || model.isLoadingMore { return clearance + 60 }
        if model.tracks.isEmpty { return clearance + 100 }
        if model.tracks.count < detail.trackCount { return clearance + 40 }
        return clearance
    }

    private func trackList(_ tracks: [Track], layout: TrackListView.Layout = .stack) -> some View {
        TrackListView(
            tracks: tracks,
            privileges: model.privileges,
            source: .playlist(playlistID),
            context: model.detail.map { .playlist(id: playlistID, name: $0.name) },
            removableFromPlaylistID: isOwnPlaylist ? playlistID : nil,
            onRemoved: { track in Task { await model.remove(track) } },
            recommendationContext: recommendationContext,
            onRecommendationReduced: { model.replaceRecommendation($0, with: $1) },
            layout: layout
        )
    }

    @ViewBuilder
    private var playlistContents: some View {
        if model.loadedScope == account.offlineScope, let detail = model.detail {
            let filteredTracks = model.filteredTracks
            regularHeader(detail)
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)
                .padding(.bottom, 14)
            trackList(filteredTracks)
                .padding(.horizontal, Theme.Layout.contentInset - 10)

            playlistStatus(detail)
        } else if model.isLoading {
            pendingHeader
        } else if let message = model.errorMessage {
            pendingHeader
            ErrorStateView(message: message) {
                Task { await loadPlaylist() }
            }
            .frame(minHeight: 400)
        } else {
            pendingHeader
            EmptyStateView(icon: "music.note.list", title: "联网后载入歌曲")
                .frame(minHeight: 400)
        }
        PlayerClearanceSpacer()
    }

    @ViewBuilder
    private func playlistStatus(_ detail: PlaylistDetail) -> some View {
        if model.isLoading || model.isLoadingMore {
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
        } else if model.tracks.count < detail.trackCount {
            Text("已载入 \(model.tracks.count)/\(detail.trackCount) 首")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Layout.contentInset)
        }

    }

    // MARK: - Header

    private func regularHeader(_ detail: PlaylistDetail) -> some View {
        SongCollectionHeader(title: isLikedPlaylist ? String(localized: "我喜欢的音乐") : detail.name) {
            if isLikedPlaylist {
                ZStack {
                    Theme.accent.opacity(0.1)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 42, weight: .regular))
                        .foregroundStyle(Theme.accent)
                }
                .accessibilityHidden(true)
            } else {
                CachedAsyncImage(url: detail.coverImgUrl?.resizedImageURL(384))
            }
        } metadata: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(detail.trackCount) 首")
                    .monospacedDigit()
                    .frame(width: 72, alignment: .leading)
                Text("更新于 \(Formatters.date(fromMS: detail.updateTime))")
                    .monospacedDigit()
                    .lineLimit(1)
                if !isLikedPlaylist, !isOwnPlaylist, let creator = detail.creator {
                    Text(creator.nickname)
                        .lineLimit(1)
                }
            }
        } summary: {
            Color.clear
        } actions: {
            actionRow(detail)
        }
    }

    private func actionRow(_ detail: PlaylistDetail) -> some View {
        SongCollectionActionRow {
            Button {
                _ = playCollection(detail)
            } label: {
                Label("播放全部", systemImage: "play.fill")
            }
            .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
            .collectionPlaybackHint()
            .disabled(playable.isEmpty)
        } secondary: {
            downloadButton(detail)
        } tertiary: {
            if !isLikedPlaylist, !isOwnPlaylist, account.isLoggedIn {
                Button {
                    toggleSubscribe(detail)
                } label: {
                    Image(systemName: detail.subscribed ? "checkmark" : "plus")
                }
                .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                .accessibilityLabel(detail.subscribed ? String(localized: "已收藏") : String(localized: "收藏"))
                .help(detail.subscribed ? String(localized: "已收藏") : String(localized: "收藏"))
            } else {
                Color.clear
            }
        } search: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                ShortcutSearchField(text: $model.filter, placeholder: String(localized: "搜索歌单内歌曲"),
                                    isPlaylistSearch: true)
            }
            .padding(.horizontal, 10)
            .frame(width: 180, height: 32)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var playable: [Track] {
        let tracks = model.orderedTracks
        return tracks.filter { track in
            downloads.offlineTracksByID[track.id] != nil || track.playability(privilege: model.privileges[track.id],
                           isLoggedIn: account.isLoggedIn,
                           vipType: account.vipType) == .playable
        }
    }

    private func playCollection(_ detail: PlaylistDetail) -> Bool {
        let tracks = playable
        guard !tracks.isEmpty else { return false }
        player.play(tracks: tracks, source: .playlist(playlistID),
                    context: .playlist(id: playlistID, name: detail.name))
        return true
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

    private var pendingHeader: some View {
        SongCollectionHeader(title: isLikedPlaylist ? String(localized: "我喜欢的音乐")
                             : account.userPlaylists.first { $0.id == playlistID }?.name ?? String(localized: "歌单")) {
            if model.isLoading {
                SkeletonView(cornerRadius: 10)
            } else {
                ZStack {
                    Theme.accent.opacity(0.1)
                    Image(systemName: isLikedPlaylist ? "heart.fill" : "music.note.list")
                        .font(.system(size: 36))
                        .foregroundStyle(Theme.accent)
                }
            }
        } metadata: {
            if model.isLoading {
                SkeletonView(cornerRadius: 4).frame(width: 200, height: 12)
            } else {
                Text("联网后载入歌曲")
            }
        } summary: {
            Color.clear
        } actions: {
            SongCollectionActionRow {
                if model.isLoading { SkeletonView(cornerRadius: 8) }
                else { Color.clear }
            } secondary: {
                if model.isLoading { SkeletonView(cornerRadius: 8) }
                else { Color.clear }
            } tertiary: {
                Color.clear
            } search: {
                if model.isLoading { SkeletonView(cornerRadius: 8) }
                else { Color.clear }
            }
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }
}
