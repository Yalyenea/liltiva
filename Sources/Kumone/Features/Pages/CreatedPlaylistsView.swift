import SwiftUI

/// 我的歌单 — playlists created by the signed-in user.
struct CreatedPlaylistsView: View {
    @EnvironmentObject private var account: AccountStore
    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var query = ""
    @AppStorage("library.createdPlaylists.layout") private var layout: PlaylistDisplayLayout = .grid

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SongCollectionPageHeading(title: String(localized: "我的歌单"), systemImage: "music.note.list") {
                    EmptyView()
                } actions: {
                    SongCollectionActionRow {
                        Button {
                            showNewPlaylist = true
                        } label: {
                            Label("新建歌单", systemImage: "plus")
                        }
                        .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
                    } secondary: {
                        PlaylistDisplayLayoutButton(layout: $layout)
                    } tertiary: {
                        Color.clear
                    } search: {
                        LibraryPlaylistSearchField(query: $query)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 16)

                LibraryPlaylistBrowser(playlists: account.createdPlaylists, query: query, layout: layout,
                                       emptyIcon: "music.note.list", emptyTitle: "还没有创建歌单") { playlist in
                    Task {
                        try? await NeteaseAPI.deletePlaylist(id: playlist.id)
                        await account.refreshLibrary()
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("我的歌单")
        .alert("新建歌单", isPresented: $showNewPlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                newPlaylistName = ""
                guard !name.isEmpty else { return }
                Task {
                    do {
                        try await NeteaseAPI.createPlaylist(name: name, isPrivate: false)
                        await account.refreshLibrary()
                        ToastCenter.shared.show(String(localized: "歌单已创建"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        }
    }

}
