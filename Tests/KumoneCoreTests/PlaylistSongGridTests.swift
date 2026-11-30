import AppKit
import SwiftUI
import Testing
@testable import KumoneCore

@Suite("Playlist song grid")
@MainActor
struct PlaylistSongGridTests {
    @Test func compactAndWideViewportsHaveMatchingKeyboardColumns() {
        #expect(PlaylistGridNavigation.columnCount(width: 420) == 2)
        #expect(PlaylistGridNavigation.columnCount(width: 900) == 4)
        let columns = PlaylistGridNavigation.columnCount(width: 900)
        #expect(PlaylistGridNavigation.destination(count: 10, selectedIndex: nil, offset: columns) == 0)
        #expect(PlaylistGridNavigation.destination(count: 10, selectedIndex: 3, offset: -columns) == 3)
        #expect(PlaylistGridNavigation.destination(count: 10, selectedIndex: 3, offset: columns) == 7)
        #expect(PlaylistGridNavigation.destination(count: 10, selectedIndex: 7, offset: columns) == 9)
        #expect(PlaylistGridNavigation.destination(count: 10, selectedIndex: 8, offset: columns) == 8)
        #expect(PlaylistGridNavigation.destination(count: 3, selectedIndex: 1, offset: 1) == 2)
        #expect(PlaylistGridNavigation.destination(count: 0, selectedIndex: nil, offset: 1) == nil)
    }

    @Test func reusingACardCancelsArtworkAndActivatesTheNewIndexEvenForDuplicateIDs() throws {
        let tracks = try JSONDecoder().decode([Track].self, from: Data(#"""
            [{"id":22,"name":"First","al":{"picUrl":"https://example.invalid/grid-reuse.jpg"}},
             {"id":22,"name":"Second"}]
            """#.utf8))
        var environment = EnvironmentValues()
        let sheet = TrackCollectionPresenter()
        environment.trackCollectionPresenter = sheet
        let source = NativeTrackSource(list: TrackListView(tracks: tracks), account: .shared, environment: environment)
        let item = PlaylistGridItem()
        var activated: [Int] = []
        item.bind(source.presentation(at: 0), at: 0, activate: { activated.append($0) }, openArtist: { _ in })
        let artwork = item.card.artwork
        let pending = try #require(artwork.loadTask)
        #expect(artwork.representedURL == tracks[0].album.picUrl?.resizedImageURL(320))
        let menu = try #require(source.menu(at: 0, onClose: {}))
        // AppKit must get a populated menu from menu(for:), before tracking begins.
        let collect = menu.indexOfItem(withTitle: String(localized: "收藏到歌单…"))
        try #require(collect >= 0)
        menu.performActionForItem(at: collect)
        item.card.hovered = true
        item.prepareForReuse()
        #expect(pending.isCancelled)
        #expect(artwork.layer?.contents == nil)
        #expect(!item.card.hovered)
        #expect(!item.card.accessibilityPerformPress())
        item.bind(source.presentation(at: 1), at: 1, activate: { activated.append($0) }, openArtist: { _ in })
        #expect(item.card.artwork === artwork)
        #expect(item.card.accessibilityPerformPress())
        #expect(activated == [1])
        #expect(item.card.accessibilityLabel()?.contains("Second") == true)
        #expect(sheet.track == tracks[0])
    }

    @Test func badgeBackgroundsFollowTheCardsEffectiveAppearance() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 260),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let card = PlaylistGridCardView()
        window.contentView = card
        let reason = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment == .center })
        let mark = try #require(card.subviews.compactMap { $0 as? NSImageView }.first { $0.layer?.cornerRadius == 10 })
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            let appearance = try #require(NSAppearance(named: name))
            card.appearance = appearance
            appearance.performAsCurrentDrawingAppearance {
                #expect(reason.layer?.backgroundColor == NSColor.windowBackgroundColor.withAlphaComponent(0.9).cgColor)
                #expect(mark.layer?.backgroundColor == NSColor.windowBackgroundColor.cgColor)
            }
        }
    }

    @Test func returnRevealsTheSelectedOccurrenceAfterWindowHidingAndMouseScrolling() throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":22,"name":"Repeated"}"#.utf8))
        // Selection mode exercises Return's reveal without starting system playback.
        var selectedIDs: Set<Int> = []
        let selection = Binding(get: { selectedIDs }, set: { selectedIDs = $0 })
        let list = TrackListView(tracks: Array(repeating: track, count: 100), selection: selection)
        let source = NativeTrackSource(list: list, account: .shared, environment: EnvironmentValues())
        let content = PlaylistSongGrid(source: source, header: AnyView(Text("Selection")), footer: AnyView(Color.clear),
                                       headerHeight: 40, footerHeight: 20, hasSearchField: false, playCollection: { false })
        let visibility = MainWindowVisibility()
        let coordinator = PlaylistSongGrid.Coordinator(visibility: visibility)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = coordinator.scroll
        coordinator.update(content, environment: EnvironmentValues())
        coordinator.scroll.layoutSubtreeIfNeeded()
        let collection = coordinator.collection
        collection.layoutSubtreeIfNeeded()
        let path = IndexPath(item: 65, section: 0)
        let frame = try #require(collection.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame)
        // Batch clicks toggle the ID twice while keyboard focus stays on this occurrence.
        collection.onClick?(path, 1)
        #expect(selectedIDs == [track.id])
        collection.onClick?(path, 2)
        #expect(selectedIDs.isEmpty)
        visibility.update(isVisible: false, isOnScreen: false)
        visibility.update(isVisible: true, isOnScreen: true)
        #expect(collection.selectionIndexPaths == [path])
        collection.scroll(.zero)
        try #require(!collection.visibleRect.intersects(frame))
        #expect(!coordinator.perform(.playSelectedRow, byRow: false))
        #expect(collection.visibleRect.contains(frame))
        #expect(collection.selectionIndexPaths == [path])
        let offset = collection.visibleRect.origin
        #expect(!coordinator.perform(.searchPlaylist, byRow: false))
        #expect(collection.visibleRect.origin == offset)

        // Leaving batch selection restores the search action even if the header is still offscreen.
        let browsing = NativeTrackSource(list: TrackListView(tracks: list.tracks), account: .shared, environment: .init())
        let header = ShortcutSearchField(text: .constant(""), placeholder: "Search", isPlaylistSearch: true)
        coordinator.update(PlaylistSongGrid(source: browsing, header: AnyView(header), footer: content.footer,
                                            headerHeight: 40, footerHeight: 20, hasSearchField: true,
                                            playCollection: { false }), environment: .init())
        try #require(collection.visibleRect.contains(frame))
        #expect(coordinator.perform(.searchPlaylist, byRow: false))
        #expect(collection.searchField?.currentEditor() != nil)
        #expect(!collection.visibleRect.intersects(frame))
    }

    @Test func artworkCenterRoutesClickAndContextMenuToTheVisibleCard() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 520),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let coordinator = PlaylistSongGrid.Coordinator(visibility: MainWindowVisibility())
        window.contentView = coordinator.scroll
        let source = nativeTableTestSource([71, 72, 73])
        coordinator.update(PlaylistSongGrid(source: source, header: AnyView(Color.clear), footer: AnyView(Color.clear),
                                           headerHeight: 40, footerHeight: 10, hasSearchField: false,
                                           playCollection: { false }), environment: EnvironmentValues())
        coordinator.scroll.layoutSubtreeIfNeeded()
        let grid = coordinator.collection
        grid.layoutSubtreeIfNeeded()
        let path = IndexPath(item: 1, section: 0)
        let layout = try #require(grid.collectionViewLayout)
        let frame = try #require(layout.layoutAttributesForItem(at: path)?.frame)
        let center = CGPoint(x: frame.midX, y: frame.minY + frame.width / 2)
        #expect(grid.song(at: center) == path)
        #expect(grid.song(at: CGPoint(x: frame.minX - 4, y: center.y)) == nil)
        let location = grid.convert(center, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        grid.mouseDown(with: try event(.leftMouseDown))
        #expect(grid.selectionIndexPaths == [path])
        let menu = try #require(grid.menu(for: event(.rightMouseDown)))
        #expect(menu.indexOfItem(withTitle: String(localized: "复制链接")) >= 0)
    }

    @Test func filteringFieldMovesFocusIntoItsOwnGrid() {
        let field = ShortcutSearchField.Field()
        let grid = PlaylistSongCollectionView()
        var delivered: [ShortcutAction] = []
        grid.perform = { action, _ in
            delivered.append(action)
            return true
        }
        grid.addSubview(field)
        #expect(field.selectionResponder === grid)
        field.selectResult()
        #expect(delivered == [.selectNextRow])
    }
}
