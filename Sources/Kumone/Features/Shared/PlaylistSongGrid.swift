import AppKit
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
                                let selected = keyboard.selectedID == id
                                cell(index)
                                    .overlay {
                                        if selected {
                                            RoundedRectangle(cornerRadius: Theme.Radius.standard)
                                                .strokeBorder(Theme.accent.opacity(0.8), lineWidth: 2)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                    .environment(\.playlistGridResponder, selected ? keyboard : nil)
                                    .environment(\.playlistGridTrackID, id)
                                    .simultaneousGesture(TapGesture().onEnded { keyboard.select(id) })
                            }
                        }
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
                        guard let id = PlaylistGridNavigation.destination(in: trackIDs, selected: keyboard.selectedID,
                                                                          offset: offset) else { return false }
                        keyboard.select(id)
                        proxy.scrollTo(id)
                    case .playSelectedRow:
                        guard let id = keyboard.selectedID, trackIDs.contains(id) else { return false }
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
            if let id = keyboard.selectedID, !ids.contains(id) { keyboard.select(nil) }
        }
        .onAppear { keyboard.isPresented = true }
        .onDisappear {
            keyboard.isPresented = false
            keyboard.pendingActivation = nil
        }
    }

    private enum ScrollTarget: Hashable { case header }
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

    static func destination(in ids: [Int], selected: Int?, offset: Int) -> Int? {
        guard !ids.isEmpty else { return nil }
        guard let selected, let index = ids.firstIndex(of: selected) else {
            return offset > 0 ? ids.first : ids.last
        }
        let stride = abs(offset)
        if stride > 1 {
            let row = index / stride
            if (offset < 0 && row == 0) || (offset > 0 && row == (ids.count - 1) / stride) {
                return selected
            }
        }
        return ids[min(ids.count - 1, max(0, index + offset))]
    }
}

extension EnvironmentValues {
    @Entry var playlistGridResponder: PlaylistGridResponder? = nil
    @Entry var playlistGridTrackID: Int? = nil
}

@MainActor
final class PlaylistGridResponder: NSView, ObservableObject {
    private static let attached = NSHashTable<PlaylistGridResponder>.weakObjects()
    @Published private(set) var selectedID: Int?
    weak var searchField: ShortcutSearchField.Field?
    private weak var selectedTarget: TrackActivationTarget.Target?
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

    func select(_ id: Int?) {
        if id != nil { window?.makeFirstResponder(self) }
        guard selectedID != id else { return }
        pendingActivation = nil
        selectedTarget = nil
        selectedID = id
    }

    func register(_ target: TrackActivationTarget.Target, for id: Int) {
        guard id == selectedID else { return }
        selectedTarget = target
        guard pendingActivation == id else { return }
        // A newly realized card is still being updated by SwiftUI here.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingActivation == id else { return }
            self.pendingActivation = nil
            if self.isPresented, self.window?.firstResponder === self { self.selectedTarget?.activate?() }
        }
    }

    func activateSelection(_ id: Int, reveal: () -> Void) -> Bool {
        guard selectedID == id else { return false }
        if let target = selectedTarget, target.window != nil {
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
