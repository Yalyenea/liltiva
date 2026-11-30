import AppKit
import SwiftUI
import Testing
@testable import KumoneCore

@Suite("Playlist navigation shortcuts")
@MainActor
struct PlaylistNavigationShortcutTests {
    private final class FocusButton: NSButton {
        override var acceptsFirstResponder: Bool { true }
    }

    @Test func stackedListAndGridRouteToTheFrontPageAndReleaseParkedContent() throws {
        let suite = "liltiva-navigation-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = ShortcutManager(userDefaults: defaults)
        let source = nativeTableTestSource(Array(1...100))
        let visibility = MainWindowVisibility()
        let gridPage = PlaylistPageVisibility(true)
        let listPage = PlaylistPageVisibility(false)
        let grid = PlaylistSongGrid.Coordinator(visibility: visibility, pageVisibility: gridPage)
        let list = TrackTable.Coordinator(visibility: visibility, pageVisibility: listPage)
        let frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSView(frame: frame)
        window.contentView = root
        grid.scroll.frame = root.bounds
        list.scrollView.frame = root.bounds
        root.addSubview(grid.scroll)
        root.addSubview(list.scrollView)
        let header = AnyView(Text("Tracks"))
        let footer = AnyView(Color.clear)
        var gridPlays = 0
        var listPlays = 0
        grid.update(PlaylistSongGrid(source: source, header: header, footer: footer, headerHeight: 40, hasSearchField: false,
                                     playCollection: { gridPlays += 1; return true }), environment: .init())
        list.update(TrackTable(source: source, header: header, footer: footer, headerHeight: 40,
                               playCollection: { listPlays += 1; return true }), environment: .init())
        root.layoutSubtreeIfNeeded()
        #expect(manager.executeAction(.playCurrentPlaylist, in: window))
        listPage.send(true)
        // Both pages can be attached and presented during a NavigationStack transition.
        #expect(manager.executeAction(.playCurrentPlaylist, in: window))
        gridPage.send(false)
        #expect(grid.collection.window === window)
        #expect(!grid.collection.isPresented)
        #expect(!grid.perform(.selectNextRow, byRow: false))
        #expect(manager.executeAction(.playCurrentPlaylist, in: window))
        let headerCell = try #require(list.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? TrackTable.Cell)
        try #require(!headerCell.subviews.isEmpty)
        listPage.send(false)
        #expect(headerCell.subviews.isEmpty)
        #expect(!manager.executeAction(.playCurrentPlaylist, in: window))
        gridPage.send(true)
        #expect(manager.executeAction(.playCurrentPlaylist, in: window))
        #expect(gridPlays == 2)
        #expect(listPlays == 2)

        // A remapped seek action must leave physical left and right available to the focused grid.
        try manager.clearShortcut(for: .seekBackward)
        try manager.setShortcut(.init(key: "s", modifiers: []), for: .seekForward)
        try #require(window.makeFirstResponder(grid.collection))
        grid.collection.selectionIndexPaths = [IndexPath(item: 2, section: 0)]
        for (code, key, index) in [(UInt16(123), "\u{F702}", 1), (124, "\u{F703}", 2)] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            #expect(manager.handleKeyEvent(event))
            #expect(grid.collection.selectionIndexPaths == [IndexPath(item: index, section: 0)])
        }
        grid.scroll.contentView.scroll(to: NSPoint(x: 0, y: 600))
        let offset = grid.scroll.contentView.bounds.origin
        try #require(offset.y > 0)
        #expect(!grid.perform(.searchPlaylist, byRow: false))
        #expect(grid.scroll.contentView.bounds.origin == offset)
    }

    @Test func tableLeavesReturnAndArrowsWithFocusedControlsAndEditors() throws {
        let suite = "liltiva-table-focus-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = ShortcutManager(userDefaults: defaults)
        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSView(frame: frame)
        window.contentView = root
        let list = TrackTable.Coordinator(visibility: MainWindowVisibility())
        list.scrollView.frame = frame
        root.addSubview(list.scrollView)
        list.update(TrackTable(source: nativeTableTestSource([1]), header: AnyView(Color.clear),
                               footer: AnyView(Color.clear), headerHeight: 20), environment: .init())
        list.scrollView.layoutSubtreeIfNeeded()
        let table = list.table
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let control = FocusButton()
        table.addSubview(control)
        let editor = NSTextView()
        root.addSubview(editor)
        var activations = 0
        var moves = 0
        table.activateSelection = { activations += 1; return true }
        table.moveSelection = { _ in moves += 1; return true }
        for responder in [control as NSView, editor] {
            try #require(window.makeFirstResponder(responder))
            try #require(window.firstResponder === responder)
            #expect(!manager.executeAction(.playSelectedRow, in: window))
            #expect(!manager.executeAction(.selectNextRow, in: window))
        }
        try #require(window.makeFirstResponder(table))
        try #require(window.firstResponder === table)
        #expect(manager.executeAction(.playSelectedRow, in: window))
        #expect(manager.executeAction(.selectNextRow, in: window))
        #expect(activations == 1)
        #expect(moves == 1)
    }
}
