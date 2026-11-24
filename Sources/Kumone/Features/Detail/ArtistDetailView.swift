import SwiftUI

struct ArtistDetailView: View {
    let artistID: Int

    private enum Section: String, CaseIterable, Identifiable {
        case songs, popular, albums, musicVideos, about
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .songs: return "全部歌曲"
            case .popular: return "热门单曲"
            case .albums: return "专辑"
            case .musicVideos: return "MV"
            case .about: return "简介"
            }
        }
    }

    @State private var section: Section = .songs
    @State private var artist: ArtistSummary?
    @State private var hotSongs: [Track] = []
    @State private var cachedAlbums: [AlbumSummary] = []
    @State private var similar: [ArtistSummary] = []
    @State private var similarError: String?
    @State private var isFollowed = false
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var errorMessage: String?
    @State private var loadGeneration = 0
    @State private var contentIdentity: String?
    @State private var isFollowing = false
    @StateObject private var songs: SocialPageModel<Track>
    @StateObject private var albums: SocialPageModel<AlbumSummary>
    @StateObject private var musicVideos: SocialPageModel<NeteaseAPI.ArtistMV>
    @ObservedObject private var downloads = DownloadManager.shared

    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore
    init(artistID: Int) {
        self.artistID = artistID
        _songs = StateObject(wrappedValue: Self.catalogPage(key: NeteaseAPI.artistSongsCacheKey(id: artistID)) {
            try await NeteaseAPI.artistSongPage(id: artistID, cursor: $0)
        })
        _albums = StateObject(wrappedValue: Self.catalogPage(key: "artist-releases:\(artistID)") {
            try await NeteaseAPI.artistAlbumPage(id: artistID, cursor: $0)
        })
        _musicVideos = StateObject(wrappedValue: Self.catalogPage(key: "artist-mvs:\(artistID)") {
            try await NeteaseAPI.artistMVPage(id: artistID, cursor: $0)
        })
    }

    private static var catalogSession: String? {
        guard AccountStore.shared.offlineScope != nil else { return nil }
        return NeteaseClient.shared.authenticationFingerprint ?? "guest"
    }

    private static func catalogPage<Item: Codable & Sendable & Identifiable>(
        key: String, load: @escaping SocialPageModel<Item>.Loader
    ) -> SocialPageModel<Item> {
        SocialPageModel(cacheKey: key, maxAge: 3600, session: { catalogSession }) { cursor in
            guard DownloadManager.shared.network.connected else { throw URLError(.notConnectedToInternet) }
            return try await load(cursor)
        }
    }

    private var identity: String {
        "\(artistID):\(account.offlineScope ?? "unbound"):\(NeteaseClient.shared.authenticationFingerprint ?? "guest")"
    }

    var body: some View {
        let requestID = "\(identity):\(downloads.network.connected)"
        Group {
            switch section {
            case .songs, .popular:
                songList
            case .albums, .musicVideos, .about:
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        pageHeader
                        if artist != nil {
                            catalogSection
                        }
                        PlayerClearanceSpacer()
                    }
                }
            }
        }
        .id(section)
        .navigationTitle(artist?.name ?? String(localized: "歌手"))
        .task(id: requestID) { await load() }
        .task(id: "\(requestID):\(section.rawValue)") {
            switch section {
            case .songs: await songs.refresh(force: false)
            case .albums: await albums.refresh(force: false)
            case .musicVideos: await musicVideos.refresh(force: false)
            case .popular, .about: break
            }
        }
        .toolbar {
            if errorMessage != nil, downloads.network.connected, artist != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("重试")
                        .help("重试")
                }
            }
        }
    }

    private var songList: some View {
        let isPopular = section == .popular
        let hasCurrentPage = songs.session == Self.catalogSession
        let tracks = isPopular ? hotSongs : hasCurrentPage ? songs.items : []
        let context: PlayContext? = artist.map {
            isPopular ? .artist(id: artistID, name: $0.name) : .artistSongs(id: artistID, name: $0.name)
        }
        return TrackListScrollView(trackIDs: tracks.map(\.id), style: .compact, spacing: 10) {
            pageHeader
        } rows: { layout in
            TrackListView(tracks: tracks, style: .compact, source: .artist(artistID), context: context, layout: layout)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        } footer: {
            if artist != nil {
                if isPopular {
                    if tracks.isEmpty { catalogEmptyState(icon: "music.note", title: "暂无歌曲") }
                } else if hasCurrentPage {
                    if songs.hasLoaded && tracks.isEmpty && songs.error == nil {
                        catalogEmptyState(icon: "music.note", title: "暂无歌曲")
                    }
                    SocialPageFooter(model: songs).padding(.horizontal, Theme.Layout.contentInset)
                }
            }
            PlayerClearanceSpacer()
        }
    }

    @ViewBuilder private var pageHeader: some View {
        if let artist {
            VStack(alignment: .leading, spacing: 14) {
                regularHeader(artist).padding(.top, 16)
                if let errorMessage {
                    HStack {
                        Text(errorMessage).foregroundStyle(.secondary)
                        Button("重试") { Task { await load(force: true) } }
                            .disabled(isRefreshing)
                    }.font(.caption)
                }
                SocialTabBar(items: Section.allCases, selection: $section, title: \.title)
                    .accessibilityLabel("歌手内容")
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        } else if isLoading {
            loadingHeader
        } else if let errorMessage {
            ErrorStateView(message: errorMessage) { Task { await load(force: true) } }
                .frame(minHeight: 400)
        }
    }

    @ViewBuilder private var catalogSection: some View {
        switch section {
        case .albums:
            if albums.session == Self.catalogSession { albumCatalog }
        case .musicVideos:
            if musicVideos.session == Self.catalogSession { musicVideoCatalog }
        case .about:
            VStack(alignment: .leading, spacing: 26) {
                ArtistIntroductionView(artistID: artistID, connected: downloads.network.connected)
                    .id(identity)
                similarArtists
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .songs, .popular:
            EmptyView()
        }
    }

    private var albumCatalog: some View {
        // Earlier builds cached the first album page without its pagination cursor.
        let releases = albums.hasLoaded ? albums.items : cachedAlbums
        let grouped = Dictionary(grouping: releases, by: isEPOrSingle)
        return VStack(alignment: .leading, spacing: 18) {
            if let fullAlbums = grouped[false] { albumGrid(fullAlbums) }
            if let singles = grouped[true] {
                SectionHeader(title: "EP 与单曲")
                albumGrid(singles)
            }
            if albums.hasLoaded && releases.isEmpty && albums.error == nil {
                catalogEmptyState(icon: "opticaldisc", title: "暂无专辑")
            }
            SocialPageFooter(model: albums)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
    }

    private func isEPOrSingle(_ album: AlbumSummary) -> Bool {
        guard let type = album.releaseType else { return album.size <= 1 }
        return type == "EP" || type == "Single"
    }

    private func albumGrid(_ releases: [AlbumSummary]) -> some View {
        let size = Theme.Layout.cardSize
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size), spacing: 16)],
                         alignment: .leading, spacing: 18) {
            ForEach(releases, content: albumCard)
        }
    }

    private var musicVideoCatalog: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(musicVideos.items) { video in
                Link(destination: video.webURL) {
                    HStack(spacing: 12) {
                        CachedAsyncImage(url: video.artworkURL)
                            .frame(width: 112, height: 63)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(video.name).font(.system(size: 13, weight: .medium)).lineLimit(2)
                            if let duration = video.duration, duration > 0 {
                                Text(Formatters.duration(TimeInterval(duration) / 1000))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.interactiveRow)
                .help("在浏览器观看 MV")
                .accessibilityHint("在浏览器观看 MV")
            }
            if musicVideos.hasLoaded && musicVideos.items.isEmpty && musicVideos.error == nil {
                catalogEmptyState(icon: "play.rectangle", title: "暂无 MV")
            }
            SocialPageFooter(model: musicVideos)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
    }

    @ViewBuilder private var similarArtists: some View {
        if !similar.isEmpty {
            SectionHeader(title: "相似歌手")
            ScrollView(.horizontal) {
                LazyHStack(spacing: 16) {
                    ForEach(similar) { sim in
                        NavigationLink(value: Destination.artist(sim.id)) {
                            VStack(spacing: 8) {
                                CachedAsyncImage(url: sim.picUrl?.resizedImageURL(256))
                                    .frame(width: 100, height: 100)
                                    .clipShape(Circle())
                                Text(sim.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            }
                            .frame(width: 100)
                        }
                        .buttonStyle(.interactiveCard)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        if let similarError {
            ErrorStateView(message: similarError) { Task { await load(force: true) } }
        }
    }

    private func catalogEmptyState(icon: String, title: LocalizedStringKey) -> some View {
        EmptyStateView(icon: icon, title: title).frame(minHeight: 160)
    }

    private func load(force: Bool = false) async {
        let scope = account.offlineScope
        let session = NeteaseClient.shared.authenticationFingerprint
        let identity = "\(artistID):\(scope ?? "unbound"):\(session ?? "guest")"
        // A reconnect cannot race a follow operation that is still being committed.
        guard !isFollowing || contentIdentity != identity else { return }
        loadGeneration += 1
        let generation = loadGeneration
        if contentIdentity != identity {
            artist = nil
            hotSongs = []
            cachedAlbums = []
            similar = []
            isFollowed = false
            isFollowing = false
            contentIdentity = identity
        }
        isLoading = artist == nil
        isRefreshing = true
        errorMessage = nil
        similarError = nil
        defer {
            if generation == loadGeneration {
                isLoading = false
                isRefreshing = false
            }
        }
        if let scope {
            let cached = await PageDataCache.shared.load(NeteaseAPI.ArtistResponse.self, key: "artist:\(artistID)", scope: scope)
            guard isCurrent(generation, scope: scope, session: session) else { return }
            if let cached {
                artist = cached.value.artist
                hotSongs = cached.value.hotSongs
                isFollowed = cached.value.artist.followed
                isLoading = false
            }
            let previousAlbums = await PageDataCache.shared.load([AlbumSummary].self, key: "artist-albums:\(artistID):60", scope: scope)
            guard isCurrent(generation, scope: scope, session: session) else { return }
            if let previousAlbums { cachedAlbums = previousAlbums.value }
            let cachedSimilar = await PageDataCache.shared.load([ArtistSummary].self, key: "artist-similar:\(artistID)", scope: scope)
            guard isCurrent(generation, scope: scope, session: session) else { return }
            if let cachedSimilar { similar = cachedSimilar.value }
        }
        if !downloads.network.connected {
            if artist == nil { errorMessage = URLError(.notConnectedToInternet).localizedDescription }
            return
        }
        do {
            let response = try await NeteaseAPI.cachedArtist(id: artistID, force: force)
            guard isCurrent(generation, scope: scope, session: session) else { return }
            artist = response.artist
            hotSongs = response.hotSongs
            isFollowed = response.artist.followed
            isLoading = false

            if account.isLoggedIn, let scope {
                do {
                    let result = try await PageDataCache.shared.fetch(
                        [ArtistSummary].self, key: "artist-similar:\(artistID)", scope: scope,
                        maxAge: 300, force: force, session: session,
                        loader: {
                            guard account.offlineScope == scope, NeteaseClient.shared.authenticationFingerprint == session else { throw CancellationError() }
                            let artists = try await NeteaseAPI.similarArtists(id: artistID)
                            // Recheck after suspension before PageDataCache persists a personalized response.
                            guard account.offlineScope == scope, NeteaseClient.shared.authenticationFingerprint == session else { throw CancellationError() }
                            return artists
                        }
                    )
                    guard isCurrent(generation, scope: scope, session: session) else { return }
                    similar = result
                } catch {
                    guard isCurrent(generation, scope: scope, session: session) else { return }
                    similarError = error.localizedDescription
                }
            }
        } catch {
            guard isCurrent(generation, scope: scope, session: session) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func isCurrent(_ generation: Int, scope: String?, session: String?) -> Bool {
        generation == loadGeneration && !Task.isCancelled
            && account.offlineScope == scope && NeteaseClient.shared.authenticationFingerprint == session
    }

    // MARK: - Regular Header

    private func regularHeader(_ artist: ArtistSummary) -> some View {
        AdaptiveStack(horizontalMinimum: 520, spacing: 20) {
            CachedAsyncImage(url: artist.picUrl?.resizedImageURL(512))
                .frame(width: 144, height: 144)
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 8) {
                Text(artist.name)
                    .font(.title.weight(.bold))
                    .lineLimit(2)
                if !artist.alias.isEmpty {
                    Text(artist.alias.joined(separator: " / "))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text("\(artist.musicSize) 首歌曲 · \(artist.albumSize) 张专辑")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)

                HStack(spacing: 10) {
                    Button {
                        player.play(tracks: hotSongs, source: .artist(artistID),
                                context: .artist(id: artistID, name: artist.name))
                    } label: {
                        Label("播放热门", systemImage: "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(Theme.accentGradient, in: Capsule())
                    }
                    .buttonStyle(.pressable)
                    .disabled(hotSongs.isEmpty)

                    if account.isLoggedIn {
                        Button {
                            toggleFollow()
                        } label: {
                            Label(isFollowed ? String(localized: "已关注") : String(localized: "关注"),
                                  systemImage: isFollowed ? "checkmark" : "plus")
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.pressable)
                        .disabled(isRefreshing || isFollowing)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func albumCard(_ album: AlbumSummary) -> some View {
        NavigationLink(value: Destination.album(album.id)) {
            CoverCardBody(
                coverURL: album.picUrl?.resizedImageURL(384),
                title: album.name,
                subtitle: album.publishYear
            )
        }
        .buttonStyle(.interactiveCard)
    }

    private func toggleFollow() {
        guard !isFollowing, !isRefreshing, let scope = account.offlineScope else { return }
        let session = NeteaseClient.shared.authenticationFingerprint
        let generation = loadGeneration
        let followed = !isFollowed
        isFollowing = true
        Task {
            defer { if isCurrent(generation, scope: scope, session: session) { isFollowing = false } }
            do {
                guard isCurrent(generation, scope: scope, session: session) else { return }
                try await NeteaseAPI.subscribeArtist(id: artistID, subscribe: followed)
                guard isCurrent(generation, scope: scope, session: session) else { return }
                isFollowed = followed
                if var updated = artist {
                    updated.followed = followed
                    artist = updated
                    try? await PageDataCache.shared.save(
                        NeteaseAPI.ArtistResponse(artist: updated, hotSongs: hotSongs),
                        key: "artist:\(artistID)", scope: scope
                    )
                }
                guard isCurrent(generation, scope: scope, session: session) else { return }
                ToastCenter.shared.show(isFollowed ? String(localized: "已关注歌手") : String(localized: "已取消关注"))
                await account.refreshSublists(force: true)
            } catch {
                guard isCurrent(generation, scope: scope, session: session) else { return }
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private var loadingHeader: some View {
        AdaptiveStack(horizontalMinimum: 520, spacing: 20) {
            SkeletonView(cornerRadius: 90)
                .clipShape(Circle())
                .frame(width: 144, height: 144)

            VStack(alignment: .leading, spacing: 10) {
                SkeletonView(cornerRadius: 4).frame(maxWidth: 180, minHeight: 14, maxHeight: 14)
                SkeletonView(cornerRadius: 4).frame(width: 100, height: 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Layout.contentInset)
        .padding(.top, 16)
    }
}

private struct ArtistIntroductionView: View {
    let artistID: Int
    let connected: Bool

    @State private var introduction: NeteaseAPI.ArtistIntroduction?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let introduction {
                if let brief = introduction.briefDesc, !brief.isEmpty {
                    biographyText(brief)
                }
                ForEach(introduction.introduction.indices, id: \.self) { index in
                    let section = introduction.introduction[index]
                    if !section.txt.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if !section.ti.isEmpty {
                                Text(section.ti).font(.headline)
                            }
                            biographyText(section.txt)
                        }
                    }
                }
                if !isLoading && error == nil && (introduction.briefDesc?.isEmpty ?? true)
                    && introduction.introduction.allSatisfy({ $0.txt.isEmpty }) {
                    EmptyStateView(icon: "text.alignleft", title: "暂无简介").frame(minHeight: 160)
                }
            }
            if isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let error {
                ErrorStateView(message: error) { Task { await load(force: true) } }
                    .frame(minHeight: 120)
            }
        }
        .task(id: connected) { await load() }
    }

    private func biographyText(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineSpacing(5)
            .frame(maxWidth: 740, alignment: .leading)
            .textSelection(.enabled)
    }

    private func load(force: Bool = false) async {
        let scope = AccountStore.shared.offlineScope
        let session = NeteaseClient.shared.authenticationFingerprint
        let key = "artist-introduction:\(artistID)"
        func isCurrent() -> Bool {
            !Task.isCancelled && scope == AccountStore.shared.offlineScope
                && session == NeteaseClient.shared.authenticationFingerprint
        }
        isLoading = true
        error = nil
        defer { if isCurrent() { isLoading = false } }
        if let scope {
            let cached = await PageDataCache.shared.load(NeteaseAPI.ArtistIntroduction.self, key: key, scope: scope)
            guard isCurrent() else { return }
            if let cached { introduction = cached.value }
        }
        guard connected else {
            if introduction == nil { error = URLError(.notConnectedToInternet).localizedDescription }
            return
        }
        do {
            let value = try await NeteaseAPI.cachedLibraryValue(NeteaseAPI.ArtistIntroduction.self,
                key: key, maxAge: 86_400, force: force) {
                try await NeteaseAPI.artistIntroduction(id: artistID)
            }
            guard isCurrent() else { return }
            introduction = value
        } catch {
            guard isCurrent() else { return }
            self.error = error.localizedDescription
        }
    }
}
