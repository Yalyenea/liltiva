import SwiftUI

struct PlaylistPlayAllButton: View {
    let isEnabled: Bool
    let play: () -> Bool

    var body: some View {
        Button {
            _ = play()
        } label: {
            Label("播放全部", systemImage: "play.fill")
        }
        .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
        .collectionPlaybackHint()
        .disabled(!isEnabled)
    }
}

struct PlaylistSongActions<Secondary: View, Extra: View>: View {
    let playAll: PlaylistPlayAllButton
    let layout: Binding<PlaylistDisplayLayout>
    let sortOrder: Binding<PlaylistTrackSort>
    let filter: Binding<String>
    var offlineOnly: Binding<Bool>? = nil
    var sortsByAddition = false
    var searchPlaceholder = String(localized: "搜索歌单内歌曲")
    var hasExtraAction = false
    @ViewBuilder var secondary: () -> Secondary
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        SongCollectionActionRow(searchWidth: hasExtraAction ? 220 : 180) {
            playAll
        } secondary: {
            secondary()
        } tertiary: {
            if hasExtraAction { extra() }
            else { layoutButton }
        } search: {
            HStack(spacing: 8) {
                if hasExtraAction { layoutButton }
                PlaylistSongOptionsButton(selection: sortOrder, offlineOnly: offlineOnly,
                                          sortsByAddition: sortsByAddition)
                searchField
            }
        }
    }

    private var layoutButton: some View {
        PlaylistDisplayLayoutButton(layout: layout)
            .accessibilityIdentifier("playlist-song-layout")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            ShortcutSearchField(text: filter, placeholder: searchPlaceholder, isPlaylistSearch: true)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct PlaylistSongOptionsButton: View {
    private enum Option: Hashable {
        case sort(PlaylistTrackSort)
        case offlineOnly
    }

    @Binding var selection: PlaylistTrackSort
    let offlineOnly: Binding<Bool>?
    let sortsByAddition: Bool
    @State private var isPresented = false
    @State private var highlighted: Option?

    private var isOfflineOnly: Bool { offlineOnly?.wrappedValue == true }
    private var keyboardOptions: [Option] {
        PlaylistTrackSort.allCases.map(Option.sort) + (offlineOnly == nil ? [] : [.offlineOnly])
    }

    var body: some View {
        Button { isPresented.toggle() } label: {
            Image(systemName: isOfflineOnly ? "line.3.horizontal.decrease.circle.fill" : "arrow.up.arrow.down")
                .foregroundStyle(isOfflineOnly ? Theme.accent : Color.primary)
        }
        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
        .accessibilityLabel("排序与筛选")
        .accessibilityValue(isOfflineOnly ? Text("仅离线可听") : Text(title(for: selection)))
        .help(isOfflineOnly ? Text("仅离线可听") : Text("排序与筛选"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(PlaylistTrackSort.allCases, id: \.self) { order in
                    PopupRow(isSelected: selection == order, isHighlighted: highlighted == .sort(order),
                             onHover: { if $0 { highlighted = .sort(order) } }, action: { select(.sort(order)) }) {
                        Text(title(for: order))
                    }
                }
                if let offlineOnly {
                    Divider().padding(.vertical, 4)
                    Toggle("只看离线可听的歌曲", isOn: offlineOnly)
                        .toggleStyle(.switch)
                        .help("包含已下载和已完整缓存的歌曲")
                        .accessibilityHint("包含已下载和已完整缓存的歌曲")
                        .controlSize(.small)
                        .font(.system(size: 13))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(PopupRowBackground(isHighlighted: highlighted == .offlineOnly))
                        .onHover { if $0 { highlighted = .offlineOnly } }
                }
            }
            .padding(8)
            .frame(width: 212)
            .popupKeyboardNavigation(items: keyboardOptions, selection: .sort(selection),
                                     highlighted: $highlighted, onSelect: select,
                                     onDismiss: { isPresented = false })
            .popupSurface()
        }
    }

    private func title(for order: PlaylistTrackSort) -> LocalizedStringKey {
        // The liked playlist arrives in addition order. Other collections keep their own ordering labels.
        switch order {
        case .addedNewestFirst: return sortsByAddition ? "添加时间（由新到旧）" : "歌单原序"
        case .addedOldestFirst: return sortsByAddition ? "添加时间（由旧到新）" : "歌单倒序"
        case .songName: return "歌曲名"
        case .albumName: return "专辑名"
        case .artistName: return "歌手名"
        }
    }

    private func select(_ option: Option) {
        switch option {
        case .sort(let order):
            selection = order
            isPresented = false
        case .offlineOnly:
            offlineOnly?.wrappedValue.toggle()
        }
    }
}
