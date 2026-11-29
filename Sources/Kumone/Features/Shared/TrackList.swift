import SwiftUI

enum TrackRowStyle {
    /// Artwork + album column (playlists, search, daily).
    case full
    /// Track number, no artwork (album pages).
    case albumTrack
    /// Compact with artwork, no album column (artist hot songs, panels).
    case compact
    /// Denser native rows for the list presentation of a playlist.
    case playlistCompact

    var desktopRowHeight: CGFloat {
        switch self {
        case .full, .compact: return 52
        case .albumTrack: return 46
        case .playlistCompact: return 40
        }
    }
}

enum RecommendationContext {
    case daily
    case radar
}

// MARK: - Row

struct TrackRow: View {
    let track: Track
    let index: Int
    let numberColumnWidth: CGFloat
    var style: TrackRowStyle = .full
    private let isGridCard: Bool
    var playability: TrackPlayability = .playable
    /// Extra trailing text (e.g. play count for recents).
    var trailingText: String?
    /// Set when the row lives inside a user's own playlist (enables 删除).
    var removableFromPlaylistID: Int?
    var onRemoved: (() -> Void)?
    var onRecommendationReduced: ((Track) -> Void)?
    let onPlay: () -> Void

    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openDestination) private var openDestination
    // Native cells retain this view graph when rebound to another song. Scope
    // transient state and asynchronous completions to the song they belong to.
    @State private var hoveredTrackID: Int?
    @State private var addToPlaylistTrack: Track?
    @State private var reducingRecommendationIDs: Set<Int> = []
    /// Only this track's download state, so another row's transfer cannot
    /// re-evaluate this body four times a second.
    @ObservedObject private var downloadState: TrackDownloadState

    init(track: Track, index: Int, totalCount: Int, style: TrackRowStyle = .full, playability: TrackPlayability = .playable,
         isGridCard: Bool = false, trailingText: String? = nil, removableFromPlaylistID: Int? = nil, onRemoved: (() -> Void)? = nil,
         onRecommendationReduced: ((Track) -> Void)? = nil, onPlay: @escaping () -> Void) {
        self.track = track
        self.index = index
        // Reserve five digits on every page so collection size cannot shift columns.
        self.numberColumnWidth = 44
        self.style = style
        self.isGridCard = isGridCard
        self.playability = playability
        self.trailingText = trailingText
        self.removableFromPlaylistID = removableFromPlaylistID
        self.onRemoved = onRemoved
        self.onRecommendationReduced = onRecommendationReduced
        self.onPlay = onPlay
        _downloadState = ObservedObject(wrappedValue: DownloadManager.shared.trackState(for: track.id))
    }

    private var isCurrent: Bool { player.currentTrack?.id == track.id }
    private var isHovering: Bool { hoveredTrackID == track.id }
    private var isReducingRecommendation: Bool { reducingRecommendationIDs.contains(track.id) }
    private var isOffline: Bool { downloadState.isOffline }
    private var isPlayable: Bool { playability == .playable || isOffline }
    private var needsNetwork: Bool { downloadState.needsNetwork }
    private var unavailableReason: String? {
        if needsNetwork { return String(localized: "此歌曲需要联网播放") }
        return isOffline ? nil : playability.reason
    }
    private var showsArtwork: Bool { style != .albumTrack }
    private var isCompactPlaylist: Bool { style == .playlistCompact }

    var body: some View {
        Group {
            if isGridCard { gridCard } else { listRow }
        }
        .contentShape(Rectangle())
        .background(TrackActivationTarget(activate: playSelectedTrack))
        .onHover { hovering in
            hoveredTrackID = hovering ? track.id : nil
        }
        .onTapGesture(count: 2, perform: playSelectedTrack)
        .contextMenu { contextMenuItems }
        .sheet(item: $addToPlaylistTrack) { selectedTrack in
            AddToPlaylistSheet(track: selectedTrack)
        }
        .onChange(of: track.id) { _ in
            hoveredTrackID = nil
            addToPlaylistTrack = nil
        }
    }

    private var listRow: some View {
        GeometryReader { geometry in
            HStack(spacing: isCompactPlaylist || geometry.size.width < 440 ? 8 : 12) {
                leadingIndicator

                if showsArtwork {
                    artwork
                }

                // Badges must not change the song and artist baselines.
                VStack(alignment: .leading, spacing: isCompactPlaylist ? 0 : 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        songTitle
                        if let subtitle = track.subtitle, geometry.size.width >= 440 {
                            Text("(\(subtitle))")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        if track.fee == 1 {
                            VIPBadge()
                        }
                        if let reason = playability.reason, !isOffline, geometry.size.width >= 520 {
                            Text(reason)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .frame(height: isCompactPlaylist ? 17 : 18, alignment: .topLeading)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        artistLinks
                        if let trailingText, geometry.size.width >= 440 {
                            Text(trailingText)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(height: isCompactPlaylist ? 15 : 16, alignment: .topLeading)
                }
                // All variable metadata stays in this flexible column; album and
                // playback controls retain the same positions for every track.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                // Keep the song and its actions readable before showing secondary columns.
                if (isCompactPlaylist || style == .full), geometry.size.width >= 620 {
                    let albumWidth = isCompactPlaylist ? min(180, geometry.size.width * 0.22) : 220
                    if track.album.id > 0, !track.album.name.isEmpty {
                        Button {
                            openDestination(.album(track.album.id))
                        } label: {
                            Text(track.album.name)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("打开专辑：\(track.album.name)")
                        .frame(width: albumWidth, alignment: .leading)
                    } else {
                        Text(track.album.name)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: albumWidth, alignment: .leading)
                    }
                }

                likeAndDuration(showDuration: !isCompactPlaylist || geometry.size.width >= 410)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactPlaylist ? 4 : 5)
        }
        // Keep the row and its virtual scroll extent in agreement (#3).
        .frame(height: style.desktopRowHeight)
        .opacity(isPlayable && !needsNetwork ? 1 : 0.45)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                .fill(isHovering ? Color.primary.opacity(0.06) : .clear)
        )
    }

    private var songTitle: some View {
        Text(track.name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isCurrent ? Theme.accent : .primary)
            .lineLimit(1)
    }

    private var gridCard: some View {
        let reason = unavailableReason
        return TrackGridCardLayout(hasTrailingText: trailingText != nil) {
            Color.clear
                .overlay {
                    CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(400), animated: false, releasesOnDisappear: true) {
                        Rectangle().fill(.primary.opacity(0.06))
                            .overlay {
                                Image(systemName: "music.note")
                                    .font(.system(size: 28))
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                .opacity(reason == nil ? 1 : 0.45)
                .overlay(alignment: .topTrailing) {
                    if let reason {
                        Text(reason)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if reason == nil && isHovering {
                        PlayOverlayButton(visible: true, size: 30, action: playSelectedTrack)
                            .accessibilityLabel("播放")
                            .padding(7)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                }
                .animation(AppAnimation.spring, value: isHovering)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isCurrent && player.isPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("正在播放")
                    }
                    songTitle
                }
                artistLinks
                if let trailingText {
                    Text(trailingText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
    }

    private func playSelectedTrack() {
        if needsNetwork { ToastCenter.shared.show(String(localized: "此歌曲需要联网播放")) } else if isPlayable { onPlay() }
    }

    @ViewBuilder
    private var artwork: some View {
        if track.album.id > 0, !track.album.name.isEmpty {
            Button {
                openDestination(.album(track.album.id))
            } label: {
                artworkImage
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开专辑：\(track.album.name)")
        } else {
            artworkImage
        }
    }

    private var artworkImage: some View {
        let size: CGFloat = isCompactPlaylist ? 32 : 42
        let pixels = isCompactPlaylist ? 64 : 96
        return CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(pixels), animated: false)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
    }

    private var artistLinks: some View {
        ArtistLinks(artists: track.artists) { id in
            openDestination(.artist(id))
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        ZStack {
            if isCurrent {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.accent)
            } else if isHovering, isPlayable {
                Button(action: playSelectedTrack) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.pressable)
            } else {
                Text(String(index))
                    .font(.system(size: 13).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: numberColumnWidth)
    }

    private func likeAndDuration(showDuration: Bool) -> some View {
        HStack(spacing: 8) {
            // A saved track already keeps the button visible through its own state.
            TrackDownloadButton(track: track, isVisible: isHovering)
                // Keep download confirmation and in-flight button state bound
                // to their original song without replacing the whole row.
                .id(track.id)
            let liked = account.isLiked(track.id)
            Button {
                Task { await account.toggleLike(trackID: track.id) }
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: 12))
                    .foregroundStyle(liked ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                    .frame(width: 16)
            }
            .buttonStyle(.pressable)
            .opacity(liked || isHovering ? 1 : 0)

            if showDuration {
                Text(Formatters.duration(track.duration))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    // Longer recordings can have three-digit minutes.
                    .frame(minWidth: 42, alignment: .trailing)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("播放", action: playSelectedTrack)
            .disabled(!isPlayable)
        TrackDownloadActions(track: track)
        Button("下一首播放") {
            player.addToPlayNext(track)
        }
        Divider()
        let liked = account.isLiked(track.id)
        Button(liked ? String(localized: "从「我喜欢」中移除") : String(localized: "添加到「我喜欢」")) {
            Task { await account.toggleLike(trackID: track.id) }
        }
        Button("收藏到歌单…") {
            addToPlaylistTrack = track
        }
        if let pid = removableFromPlaylistID {
            Button("从歌单中删除", role: .destructive) {
                Task {
                    do {
                        try await NeteaseAPI.playlistTracks(op: "del", playlistID: pid, trackIDs: [track.id])
                        onRemoved?()
                        ToastCenter.shared.show(String(localized: "已从歌单中删除"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
        }
        if !account.isLiked(track.id), let onRecommendationReduced {
            Button(String(localized: "减少推荐"), role: .destructive) {
                guard !isReducingRecommendation else { return }
                let trackID = track.id
                reducingRecommendationIDs.insert(trackID)
                Task {
                    defer { reducingRecommendationIDs.remove(trackID) }
                    do {
                        let replacement = try await NeteaseAPI.dislikeRecommendedSong(id: track.id)
                        onRecommendationReduced(replacement)
                        ToastCenter.shared.show(String(localized: "已减少推荐"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            .disabled(isReducingRecommendation)
        }
        Divider()
        if track.album.id > 0 {
            Button("查看专辑") {
                openDestination(.album(track.album.id))
            }
        }
        ForEach(track.artists.filter { $0.id > 0 && !$0.name.isEmpty }.prefix(3)) { artist in
            Button("查看歌手：\(artist.name)") {
                openDestination(.artist(artist.id))
            }
        }
        Divider()
        Button("复制链接") {
            Platform.copyToPasteboard(string: "https://music.163.com/#/song?id=\(track.id)")
            ToastCenter.shared.show(String(localized: "链接已复制"))
        }
    }
}

private struct TrackGridCardLayout: Layout {
    let hasTrailingText: Bool

    private let artworkSpacing: CGFloat = 6
    // Title and artist each occupy one line. Recent plays can add one more.
    private var metadataHeight: CGFloat { hasTrailingText ? 49 : 34 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // The lazy grid can measure a row without shaping its titles and
        // artist links or constructing the layout for the artwork.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? Theme.Layout.cardSize
        return CGSize(width: width, height: width + artworkSpacing + metadataHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: bounds.width))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + bounds.width + artworkSpacing),
                         anchor: .topLeading,
                         proposal: ProposedViewSize(width: bounds.width, height: metadataHeight))
    }
}

// MARK: - Track list

struct TrackListView: View {
    enum Layout {
        case stack
        /// One reusable native table cell, retaining the complete playback queue.
        case singleRow(Int)
        /// The parent grid proposes the cover width and positions this song.
        case gridItem(Int)
    }

    private let rowSpacing: CGFloat = 1

    let tracks: [Track]
    var style: TrackRowStyle = .full
    var privileges: [Int: TrackPrivilege] = [:]
    var source: PlaySource = .none
    /// The place this list belongs to, for the Dock menu's recents.
    var context: PlayContext?
    var removableFromPlaylistID: Int?
    var onRemoved: ((Track) -> Void)?
    var recommendationContext: RecommendationContext?
    var onRecommendationReduced: ((Track, Track) -> Void)?
    var selection: Binding<Set<Int>>?
    var layout: Layout = .stack
    var trailingText: ((Int) -> String?)?
    /// An offline-filtered collection has already checked every row against the local audio index.
    var offlineOnly = false

    // Playback state belongs to TrackRow; the list only starts playback.
    private let player = PlayerService.shared
    @EnvironmentObject private var account: AccountStore

    @ViewBuilder
    var body: some View {
        switch layout {
        case .stack:
            LazyVStack(spacing: rowSpacing) { rows(in: tracks.indices) }
        case .singleRow(let index):
            // The native table already provides one reusable cell. A keyed
            // ForEach here would discard the entire row graph on every reuse.
            row(at: index)
        case .gridItem(let index):
            row(at: index, isGridCard: true)
        }
    }

    func withLayout(_ layout: Layout) -> Self {
        var list = self
        list.layout = layout
        return list
    }

    private func rows(in range: Range<Int>) -> some View {
        ForEach(range.map { (index: $0, track: tracks[$0]) }, id: \.track.id) { index, _ in
            row(at: index)
        }
    }

    private func trackRow(at index: Int, isGridCard: Bool = false) -> TrackRow {
        let track = tracks[index]
        let recommendationHandler = onRecommendationReduced
        return TrackRow(
            track: track,
            index: style == .albumTrack ? (track.trackNo > 0 ? track.trackNo : index + 1) : index + 1,
            totalCount: tracks.count,
            style: style,
            playability: playability(of: track, in: account),
            isGridCard: isGridCard,
            trailingText: trailingText?(index),
            removableFromPlaylistID: removableFromPlaylistID,
            onRemoved: { onRemoved?(track) },
            onRecommendationReduced: recommendationContext == nil || recommendationHandler == nil
                ? nil
                : { replacement in recommendationHandler?(track, replacement) }
        ) {
            play(in: account, startAt: track)
        }
    }

    private func row(at index: Int, isGridCard: Bool = false) -> some View {
        let track = tracks[index]
        let row = trackRow(at: index, isGridCard: isGridCard)
        return VStack(spacing: 0) {
            if let selection {
                let selected = selection.wrappedValue.contains(track.id)
                Button {
                    if selected { selection.wrappedValue.remove(track.id) }
                    else { selection.wrappedValue.insert(track.id) }
                } label: {
                    HStack(spacing: 0) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(selected ? Theme.accent : Color.secondary)
                            .frame(width: 32)
                        row.disabled(true).allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                    .background(Theme.accent.opacity(selected ? 0.07 : 0), in: RoundedRectangle(cornerRadius: Theme.Radius.standard))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(track.name), \(track.artistNames)"))
                .accessibilityValue(selected ? Text("已选择") : Text("未选择"))
                .accessibilityIdentifier("select-download-\(track.id)")
            } else { row }
        }
    }

    func canPlay(in account: AccountStore) -> Bool {
        selection == nil && tracks.contains { playability(of: $0, in: account) == .playable }
    }

    @discardableResult
    func play(in account: AccountStore, startAt track: Track? = nil) -> Bool {
        // Bulk playback and individual rows use the same visible, ordered tracks.
        guard selection == nil else { return false }
        let queue = offlineOnly ? tracks : tracks.filter { playability(of: $0, in: account) == .playable }
        guard !queue.isEmpty, track.map({ selected in queue.contains { $0.id == selected.id } }) ?? true else { return false }
        player.play(tracks: queue, source: source, startAt: track, context: context, preferLocalAudio: offlineOnly)
        return true
    }

    private func playability(of track: Track, in account: AccountStore) -> TrackPlayability {
        // Read, not observed: each row watches its own download state, so a
        // transfer elsewhere must not rebuild the whole list.
        if offlineOnly || DownloadManager.shared.offlineTracksByID[track.id] != nil { return .playable }
        return track.playability(
            privilege: privileges[track.id],
            isLoggedIn: account.isLoggedIn,
            vipType: account.vipType
        )
    }
}

// MARK: - Add to playlist

struct AddToPlaylistSheet: View {
    let track: Track

    @EnvironmentObject private var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("收藏到歌单")
                .font(.headline)
                .padding(16)
            Divider().opacity(0.4)
            if account.createdPlaylists.isEmpty {
                EmptyStateView(icon: "music.note.list", title: "还没有创建歌单")
                    .frame(height: 200)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(account.createdPlaylists) { playlist in
                            Button {
                                add(to: playlist)
                            } label: {
                                HStack(spacing: 10) {
                                    CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(80), animated: false)
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(playlist.trackCount) 首")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.interactiveRow)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 280)
            }
            Divider().opacity(0.4)
            HStack {
                TextField("新建歌单", text: $newName)
                    .textFieldStyle(.roundedBorder)
                Button("创建并收藏") {
                    createAndAdd()
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || creating)
            }
            .padding(12)
        }
        .frame(width: 340)
        .noFocusRing()
    }

    private func add(to playlist: PlaylistSummary) {
        Task {
            do {
                try await NeteaseAPI.playlistTracks(op: "add", playlistID: playlist.id, trackIDs: [track.id])
                ToastCenter.shared.show(String(localized: "已收藏到「\(playlist.name)」"))
                await account.refreshLibrary()
                dismiss()
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func createAndAdd() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        creating = true
        Task {
            defer { creating = false }
            do {
                if let id = try await NeteaseAPI.createPlaylist(name: name, isPrivate: false) {
                    try await NeteaseAPI.playlistTracks(op: "add", playlistID: id, trackIDs: [track.id])
                    ToastCenter.shared.show(String(localized: "已收藏到「\(name)」"))
                    await account.refreshLibrary()
                    dismiss()
                }
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}
