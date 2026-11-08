import SwiftUI

/// Saved playlists, liked albums, and followed artists share one library entry.
struct CollectionsView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case playlists = "歌单"
        case albums = "专辑"
        case artists = "歌手"

        var id: String { rawValue }
    }

    @State private var tab: Tab = .playlists

    @EnvironmentObject private var account: AccountStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "我的收藏"), systemImage: "star") {
                    Picker("收藏分类", selection: $tab) {
                        ForEach(Tab.allCases) { tab in
                            Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 216, height: 20)
                } actions: {
                    SongCollectionActionRow {
                        Color.clear
                    } secondary: {
                        Button { Task { await account.refreshSublists(force: true) } } label: {
                            Image(systemName: "arrow.clockwise")
                                .opacity(account.isRefreshingSublists ? 0 : 1)
                                .overlay {
                                    if account.isRefreshingSublists {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                        }
                        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
                        .accessibilityLabel("刷新")
                        .help("刷新")
                        .disabled(account.isRefreshingSublists)
                    } tertiary: {
                        Color.clear
                    } search: {
                        Color.clear
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)

                if tab != .playlists, let error = account.sublistsError {
                    HStack(spacing: 8) {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await account.refreshSublists(force: true) } }
                            .disabled(account.isRefreshingSublists)
                    }
                    .font(.caption)
                    .padding(.horizontal, Theme.Layout.contentInset)
                }

                if isSelectedTabLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    switch tab {
                    case .playlists:
                        if account.subscribedPlaylists.isEmpty {
                            EmptyStateView(icon: "rectangle.stack", title: "还没有收藏歌单")
                                .frame(minHeight: 300)
                        } else {
                            CardGrid {
                                ForEach(account.subscribedPlaylists) { playlist in
                                    NavigationLink(value: Destination.playlist(playlist.id)) {
                                        CoverCardBody(
                                            coverURL: playlist.coverURL?.resizedImageURL(384),
                                            title: playlist.name,
                                            subtitle: String(localized: "\(playlist.trackCount) 首")
                                        )
                                    }
                                    .buttonStyle(.interactiveCard)
                                }
                            }
                            .padding(.horizontal, Theme.Layout.contentInset)
                        }
                    case .albums:
                        if account.likedAlbums.isEmpty {
                            EmptyStateView(icon: "square.stack", title: "还没有收藏专辑")
                                .frame(minHeight: 300)
                        } else {
                            CardGrid {
                                ForEach(account.likedAlbums) { album in
                                    NavigationLink(value: Destination.album(album.id)) {
                                        CoverCardBody(
                                            coverURL: album.picUrl?.resizedImageURL(384),
                                            title: album.name,
                                            subtitle: album.artistName
                                        )
                                    }
                                    .buttonStyle(.interactiveCard)
                                }
                            }
                            .padding(.horizontal, Theme.Layout.contentInset)
                        }
                    case .artists:
                        if account.likedArtists.isEmpty {
                            EmptyStateView(icon: "music.microphone", title: "还没有关注歌手")
                                .frame(minHeight: 300)
                        } else {
                            CardGrid(minWidth: 140) {
                                ForEach(account.likedArtists) { artist in
                                    NavigationLink(value: Destination.artist(artist.id)) {
                                        VStack(spacing: 10) {
                                            CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                                                .frame(width: 128, height: 128)
                                                .clipShape(Circle())
                                            Text(artist.name)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 140)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.interactiveCard)
                                }
                            }
                            .padding(.horizontal, Theme.Layout.contentInset)
                        }
                    }
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("我的收藏")
        .task(id: account.socialSession) {
            await account.refreshSublists()
        }
    }

    private var isSelectedTabLoading: Bool {
        switch tab {
        case .playlists: return !account.isBootstrapped && account.subscribedPlaylists.isEmpty
        case .albums: return account.isRefreshingSublists && !account.hasLoadedLikedAlbums
        case .artists: return account.isRefreshingSublists && !account.hasLoadedLikedArtists
        }
    }
}
