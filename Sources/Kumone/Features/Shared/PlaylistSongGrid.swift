import AppKit
import Combine
import SwiftUI

struct PlaylistSongGrid<Header: View, Footer: View, Cell: View>: View {
    let trackIDs: [Int]
    let playCollection: () -> Bool
    @ViewBuilder var header: () -> Header
    @ViewBuilder var footer: () -> Footer
    @ViewBuilder var cell: (Int) -> Cell

    @StateObject private var keyboard = PlaylistGridResponder()

    var body: some View {
        GeometryReader { geometry in
            let count = PlaylistGridNavigation.columnCount(width: geometry.size.width)
            let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16, alignment: .top), count: count)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header()
                            .environment(\.playlistGridResponder, keyboard)
                            .id(ScrollTarget.header)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(IndexedTrackIDs(ids: trackIDs), id: \.id) { index, id in
                                PlaylistGridCard(id: id, index: index, keyboard: keyboard) {
                                    cell(index)
                                }
                            }
                        }
                        .environment(\.playlistGridResponder, keyboard)
                        .padding(.horizontal, Theme.Layout.contentInset)
                        footer().padding(.top, 20)
                    }
                }
                .scrollIndicators(.hidden)
                .background(GridShortcutBridge(responder: keyboard) { action, byRow in
                    switch action {
                    case .searchPlaylist:
                        guard let field = keyboard.searchField else { return false }
                        proxy.scrollTo(ScrollTarget.header, anchor: .top)
                        field.focusAndSelect()
                    case .selectPreviousRow, .selectNextRow:
                        let stride = byRow ? count : 1
                        let offset = action == .selectNextRow ? stride : -stride
                        guard let index = PlaylistGridNavigation.destination(count: trackIDs.count,
                            selectedIndex: keyboard.index(in: trackIDs), offset: offset) else { return false }
                        let id = trackIDs[index]
                        keyboard.select(id, at: index)
                        if !keyboard.isFullyVisible(id) { proxy.scrollTo(id) }
                    case .playSelectedRow:
                        guard let id = keyboard.selectedID, keyboard.index(in: trackIDs) != nil else { return false }
                        return keyboard.activateSelection(id) { proxy.scrollTo(id) }
                    case .playCurrentPlaylist:
                        return playCollection()
                    default:
                        return false
                    }
                    return true
                })
            }
        }
        .onChange(of: trackIDs) { _, ids in
            keyboard.refreshSelection(in: ids)
        }
        .onAppear { keyboard.isPresented = true }
        .onDisappear {
            keyboard.isPresented = false
            keyboard.pendingActivation = nil
        }
    }

    private enum ScrollTarget: Hashable { case header }
}

private struct PlaylistGridCard<Content: View>: View {
    let id: Int
    let index: Int
    let keyboard: PlaylistGridResponder
    @ViewBuilder var content: () -> Content
    @State private var selected = false

    var body: some View {
        content()
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: Theme.Radius.standard)
                        .strokeBorder(Theme.accent.opacity(0.8), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .environment(\.playlistGridTrackID, id)
            .simultaneousGesture(TapGesture().onEnded { keyboard.select(id, at: index) })
            .onReceive(keyboard.selectionChanges(for: id)) { selected = $0 }
    }
}

// Give the lazy grid stable song identities and constant-time access to the original track index.
private struct IndexedTrackIDs: RandomAccessCollection {
    let ids: [Int]
    var startIndex: Int { ids.startIndex }
    var endIndex: Int { ids.endIndex }
    subscript(index: Int) -> (index: Int, id: Int) { (index, ids[index]) }
}

enum PlaylistGridNavigation {
    static func columnCount(width: CGFloat) -> Int {
        let contentWidth = width - 2 * Theme.Layout.contentInset
        return max(2, Int((contentWidth + 16) / (Theme.Layout.cardSize + 16)))
    }

    static func destination(count: Int, selectedIndex: Int?, offset: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index = selectedIndex else { return offset > 0 ? 0 : count - 1 }
        let stride = abs(offset)
        if stride > 1 {
            let row = index / stride
            if (offset < 0 && row == 0) || (offset > 0 && row == (count - 1) / stride) {
                return index
            }
        }
        return min(count - 1, max(0, index + offset))
    }
}

extension EnvironmentValues {
    @Entry var playlistGridResponder: PlaylistGridResponder? = nil
    @Entry var playlistGridTrackID: Int? = nil
}

@MainActor
final class PlaylistGridResponder: NSView, ObservableObject {
    private static let attached = NSHashTable<PlaylistGridResponder>.weakObjects()
    // Publish directly to cards so a selection does not invalidate the grid.
    private let selection = CurrentValueSubject<Int?, Never>(nil)
    var selectedID: Int? { selection.value }
    private var selectedIndex: Int?
    weak var searchField: ShortcutSearchField.Field?
    private let targets = NSMapTable<NSNumber, TrackActivationTarget.Target>.strongToWeakObjects()
    var pendingActivation: Int?
    var perform: ((ShortcutAction, Bool) -> Bool)?
    var isPresented = false

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.attached.add(self) }
        else { Self.attached.remove(self) }
    }

    // The shortcut monitor needs one visible viewport, even when only distant cards are on screen.
    static func active(in window: NSWindow?) -> PlaylistGridResponder? {
        guard let window else { return nil }
        return attached.allObjects.first {
            $0.window === window && $0.isPresented && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }
    }

    func select(_ id: Int?, at index: Int? = nil) {
        if id != nil, let window, window.firstResponder !== self { window.makeFirstResponder(self) }
        selectedIndex = index
        guard selectedID != id else { return }
        pendingActivation = nil
        selection.send(id)
    }

    func selectionChanges(for id: Int) -> some Publisher<Bool, Never> {
        selection.map { $0 == id }.removeDuplicates()
    }

    func index(in ids: [Int]) -> Int? {
        guard let selectedID else { return nil }
        if let selectedIndex, ids.indices.contains(selectedIndex), ids[selectedIndex] == selectedID {
            return selectedIndex
        }
        // A filter or sort can move the selected song between view updates.
        return ids.firstIndex(of: selectedID)
    }

    func refreshSelection(in ids: [Int]) {
        if let index = index(in: ids) { selectedIndex = index }
        else { select(nil) }
    }

    func register(_ target: TrackActivationTarget.Target, for id: Int) {
        targets.setObject(target, forKey: NSNumber(value: id))
        guard pendingActivation == id else { return }
        // A newly realized card is still being updated by SwiftUI here.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingActivation == id else { return }
            self.pendingActivation = nil
            if self.isPresented, self.window?.firstResponder === self {
                self.targets.object(forKey: NSNumber(value: id))?.activate?()
            }
        }
    }

    func unregister(_ target: TrackActivationTarget.Target, for id: Int) {
        let key = NSNumber(value: id)
        if targets.object(forKey: key) === target { targets.removeObject(forKey: key) }
    }

    func isFullyVisible(_ id: Int) -> Bool {
        // The activation host already has the card's bounds. Let a one-card
        // keyboard move stay in the viewport without resolving a scroll target.
        guard let target = targets.object(forKey: NSNumber(value: id)), target.window != nil,
              !target.bounds.isEmpty else { return false }
        return target.visibleRect.contains(target.bounds)
    }

    func activateSelection(_ id: Int, reveal: () -> Void) -> Bool {
        guard selectedID == id else { return false }
        if let target = targets.object(forKey: NSNumber(value: id)), target.window != nil {
            guard let activate = target.activate else { return false }
            activate()
        } else {
            // Scrolling by mouse can leave the selection outside the lazy viewport.
            window?.makeFirstResponder(self)
            pendingActivation = id
            reveal()
        }
        return true
    }
}

private struct GridShortcutBridge: NSViewRepresentable {
    let responder: PlaylistGridResponder
    let perform: (ShortcutAction, Bool) -> Bool

    func makeNSView(context: Context) -> PlaylistGridResponder { responder }
    func updateNSView(_ view: PlaylistGridResponder, context: Context) { view.perform = perform }
    static func dismantleNSView(_ view: PlaylistGridResponder, coordinator: ()) { view.perform = nil }
}
