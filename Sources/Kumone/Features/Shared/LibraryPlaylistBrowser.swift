import SwiftUI

enum PlaylistDisplayLayout: String {
    case grid, list
}

struct PlaylistDisplayLayoutButton: View {
    @Binding var layout: PlaylistDisplayLayout

    var body: some View {
        let label: LocalizedStringKey = layout == .grid ? "切换到列表视图" : "切换到网格视图"
        Button {
            layout = layout == .grid ? .list : .grid
        } label: {
            Image(systemName: layout == .grid ? "list.bullet" : "square.grid.2x2")
        }
        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
        .accessibilityLabel(label)
        .help(label)
    }
}

struct LibraryPlaylistSearchField: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索歌单名称", text: $query)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("playlist-name-search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
                .help("清除")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct LibraryPlaylistBrowser: View {
    let playlists: [PlaylistSummary]
    let query: String
    let layout: PlaylistDisplayLayout
    let emptyIcon: String
    let emptyTitle: LocalizedStringKey
    var onDelete: ((PlaylistSummary) -> Void)? = nil

    var body: some View {
        if playlists.isEmpty {
            EmptyStateView(icon: emptyIcon, title: emptyTitle)
                .frame(minHeight: 300)
        } else {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = term.isEmpty ? playlists : playlists.filter { $0.name.localizedStandardContains(term) }
            if matches.isEmpty {
                EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌单")
                    .frame(minHeight: 300)
            } else {
                switch layout {
                case .grid:
                    CardGrid { items(matches) }
                case .list:
                    LazyVStack(spacing: 2) { items(matches) }
                }
            }
        }
    }

    private func items(_ playlists: [PlaylistSummary]) -> some View {
        ForEach(playlists) { playlist in
            item(playlist)
                .contextMenu {
                    Button("播放") { play(playlist) }
                    if let onDelete {
                        Divider()
                        Button("删除歌单", role: .destructive) { onDelete(playlist) }
                    }
                }
        }
    }

    @ViewBuilder
    private func item(_ playlist: PlaylistSummary) -> some View {
        let count = String(localized: "\(playlist.trackCount) 首")
        switch layout {
        case .grid:
            PlaylistCardLink(preview: .init(playlist)) { coverURL in
                CoverCardBody(coverURL: coverURL, title: playlist.name, subtitle: count,
                              onPlay: { play(playlist) })
            }
            .buttonStyle(.interactiveCard)
        case .list:
            HStack(spacing: 4) {
                // The 36-point row needs only a Retina thumbnail. Navigation
                // can reuse these pixels until the detail header loads its cover.
                PlaylistCardLink(preview: .init(playlist, coverPixels: 80)) { coverURL in
                    HStack(spacing: 10) {
                        CachedAsyncImage(url: coverURL)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .playlistCoverSource()
                        Text(playlist.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(count).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.interactiveRow)
                Button { play(playlist) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.interactiveRow)
                .accessibilityLabel("播放")
                .help("播放")
            }
        }
    }

    private func play(_ playlist: PlaylistSummary) {
        Task {
            do { try await PlaylistPlayback.start(id: playlist.id) }
            catch { ToastCenter.shared.show(error.localizedDescription) }
        }
    }
}
