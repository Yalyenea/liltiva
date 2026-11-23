import AppKit
import Testing
@testable import KumoneCore

@Suite("Playlist song grid")
@MainActor
struct PlaylistSongGridTests {
    @Test func compactAndWideViewportsHaveMatchingKeyboardColumns() {
        #expect(PlaylistGridNavigation.columnCount(width: 420) == 2)
        #expect(PlaylistGridNavigation.columnCount(width: 900) == 4)
        let ids = Array(10..<20)
        let columns = PlaylistGridNavigation.columnCount(width: 900)
        #expect(PlaylistGridNavigation.destination(in: ids, selected: nil, offset: columns) == 10)
        #expect(PlaylistGridNavigation.destination(in: ids, selected: 13, offset: -columns) == 13)
        #expect(PlaylistGridNavigation.destination(in: ids, selected: 13, offset: columns) == 17)
        #expect(PlaylistGridNavigation.destination(in: ids, selected: 17, offset: columns) == 19)
        #expect(PlaylistGridNavigation.destination(in: ids, selected: 18, offset: columns) == 18)
        #expect(PlaylistGridNavigation.destination(in: [15, 17, 19], selected: 17, offset: 1) == 19)
        #expect(PlaylistGridNavigation.destination(in: [], selected: 17, offset: 1) == nil)
    }

    @Test func shortcutsUseTheSelectedCardsPlaybackAndHonorDisabledCards() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let grid = PlaylistGridResponder(frame: NSRect(x: 0, y: 0, width: 420, height: 480))
        window.contentView = grid
        grid.isPresented = true
        #expect(PlaylistGridResponder.active(in: window) === grid)
        let target = TrackActivationTarget.Target()
        grid.addSubview(target)
        var activated = 0
        var reveals = 0
        target.activate = { activated += 1 }
        grid.select(22)
        grid.register(target, for: 22)
        #expect(grid.activateSelection(22) { reveals += 1 })
        #expect(activated == 1)
        target.activate = nil
        #expect(!grid.activateSelection(22) { reveals += 1 })
        #expect(reveals == 0)
        grid.select(33)
        #expect(grid.activateSelection(33) { reveals += 1 })
        #expect(reveals == 1)
        #expect(grid.pendingActivation == 33)
        grid.select(22)
        #expect(grid.pendingActivation == nil)
        grid.isPresented = false
        #expect(PlaylistGridResponder.active(in: window) == nil)
    }

    @Test func filteringFieldMovesFocusIntoItsOwnGrid() {
        let field = ShortcutSearchField.Field()
        let grid = PlaylistGridResponder()
        var delivered: [ShortcutAction] = []
        grid.perform = { action, _ in
            delivered.append(action)
            return true
        }
        field.grid = grid
        #expect(field.selectionResponder === grid)
        field.selectResult()
        #expect(delivered == [.selectNextRow])
    }
}
