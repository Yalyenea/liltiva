import AppKit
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

    @Test func shortcutsUseTheSelectedCardsPlaybackAndHonorDisabledCards() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let grid = PlaylistGridResponder(frame: NSRect(x: 0, y: 0, width: 420, height: 480))
        window.contentView = grid
        grid.isPresented = true
        #expect(PlaylistGridResponder.active(in: window) === grid)
        let target = TrackActivationTarget.Target(frame: NSRect(x: 20, y: 20, width: 160, height: 200))
        grid.addSubview(target)
        var activated = 0
        var reveals = 0
        target.activate = { activated += 1 }
        grid.select(22, at: 0)
        target.bind(to: grid, trackID: 22)
        #expect(grid.isFullyVisible(22))
        target.frame.origin.y = 400
        #expect(!grid.isFullyVisible(22))
        #expect(grid.activateSelection(22) { reveals += 1 })
        #expect(activated == 1)
        target.activate = nil
        #expect(!grid.activateSelection(22) { reveals += 1 })
        #expect(reveals == 0)
        target.frame.origin.y = 20
        target.bind(to: grid, trackID: 33)
        target.activate = { activated += 10 }
        #expect(!grid.isFullyVisible(22))
        #expect(grid.activateSelection(22) { reveals += 1 })
        #expect(activated == 1)
        #expect(reveals == 1)
        grid.select(33)
        #expect(grid.activateSelection(33) { reveals += 1 })
        #expect(activated == 11)
        target.bind(to: nil, trackID: nil)
        #expect(grid.activateSelection(33) { reveals += 1 })
        #expect(activated == 11)
        #expect(reveals == 2)
        #expect(grid.pendingActivation == 33)
        grid.select(22)
        #expect(grid.pendingActivation == nil)
        grid.refreshSelection(in: [33, 22])
        #expect(grid.index(in: [33, 22]) == 1)
        #expect(grid.selectedID == 22)
        grid.refreshSelection(in: [33])
        #expect(grid.selectedID == nil)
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
