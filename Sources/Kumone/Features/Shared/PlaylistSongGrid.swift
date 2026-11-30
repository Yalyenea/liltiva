import AppKit
import Combine
import SwiftUI

struct PlaylistSongGrid: NSViewRepresentable {
    let source: NativeTrackSource
    let header: AnyView
    let footer: AnyView
    var headerHeight: CGFloat? = nil
    var footerHeight: CGFloat? = nil
    let hasSearchField: Bool
    let playCollection: () -> Bool
    var pageVisibility = PlaylistPageVisibility(true)

    func makeCoordinator() -> Coordinator { Coordinator(visibility: .shared, pageVisibility: pageVisibility) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.scrollViewportSize(current: nsView.bounds.size)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.update(self, environment: context.environment)
        return context.coordinator.scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(self, environment: context.environment)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let scroll = GridScrollView()
        let collection = PlaylistSongCollectionView()
        private let flow = NSCollectionViewFlowLayout()
        private let header = GridChrome()
        private let footer = GridChrome()
        private var content: PlaylistSongGrid?
        private var environment = EnvironmentValues()
        private var pageVisible = false
        private var visible = false
        private var visibilityChanges: AnyCancellable?
        private var clipChanges: AnyCancellable?
        private var displayed: [IndexPath: PlaylistGridItem] = [:]
        private var observationUpdatePending = false
        private var parkedSelection: (index: Int, id: Int)?
        private lazy var observation = NativeTrackObservation(layout: .grid) { [weak self] ids in
            self?.refreshDisplayed(affectedIDs: ids)
        }

        override convenience init() { self.init(visibility: .shared) }

        init(visibility: MainWindowVisibility, pageVisibility: PlaylistPageVisibility = .init(true)) {
            super.init()
            flow.minimumLineSpacing = 18
            flow.minimumInteritemSpacing = 16
            flow.sectionInset = NSEdgeInsets(top: 0, left: Theme.Layout.contentInset,
                                            bottom: 0, right: Theme.Layout.contentInset)
            collection.collectionViewLayout = flow
            collection.register(PlaylistGridItem.self, forItemWithIdentifier: PlaylistGridItem.identifier)
            for kind in [NSCollectionView.elementKindSectionHeader, NSCollectionView.elementKindSectionFooter] {
                collection.register(GridSupplement.self, forSupplementaryViewOfKind: kind, withIdentifier: GridSupplement.identifier)
            }
            collection.isSelectable = true
            collection.allowsEmptySelection = true
            collection.focusRingType = .none
            collection.backgroundColors = [.clear]
            collection.autoresizingMask = [.width]
            collection.delegate = self
            collection.dataSource = self
            scroll.automaticallyAdjustsContentInsets = false
            scroll.documentView = collection
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
            collection.perform = { [weak self] action, byRow in self?.perform(action, byRow: byRow) ?? false }
            collection.onClick = { [weak self] path, count in self?.click(path, count: count) }
            collection.makeMenu = { [weak self] path in
                guard let self else { return nil }
                return self.content?.source.menu(at: path.item) { [weak collection = self.collection] in collection?.updateHover() }
            }
            collection.onHover = { [weak self] old, new in
                if let old { self?.displayed[old]?.card.hovered = false }
                if let new { self?.displayed[new]?.card.hovered = true }
            }
            scroll.onWidthChange = { [weak self] in self?.updateLayout() }
            scroll.onWindowChange = { [weak self] in self?.updateVisibility() }
            scroll.contentView.postsBoundsChangedNotifications = true
            clipChanges = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView)
                .sink { [weak collection] _ in collection?.updateHover() }
            visibilityChanges = visibility.browsingVisibility(on: pageVisibility)
                .sink { [weak self] visible in
                    self?.pageVisible = visible
                    self?.updateVisibility()
                }
        }

        func update(_ next: PlaylistSongGrid, environment: EnvironmentValues) {
            let previous = content
            let oldCount = previous?.source.list.tracks.count ?? 0
            let selection = selectedSong
            content = next
            self.environment = environment
            guard visible else { return }
            updateLayout(chromeChanged: true)
            let tracks = next.source.list.tracks
            if oldCount != tracks.count {
                // Keep the header and its field editor attached while the user is typing.
                if collection.searchField?.currentEditor() != nil {
                    let tail = min(oldCount, tracks.count)..<max(oldCount, tracks.count)
                    let paths = Set(tail.map { IndexPath(item: $0, section: 0) })
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0
                        if tracks.count < oldCount { collection.deleteItems(at: paths) }
                        else { collection.insertItems(at: paths) }
                    }
                } else {
                    reloadSongs()
                }
            }
            restoreSelection(selection)
            if previous.map({ !next.source.hasSameContent(as: $0.source) }) ?? true {
                refreshDisplayed()
                updateObservedTracks()
            }
        }

        private var selectedSong: (index: Int, id: Int)? {
            guard let index = collection.selectionIndexPaths.first?.item,
                  let tracks = content?.source.list.tracks, tracks.indices.contains(index) else { return nil }
            return (index, tracks[index].id)
        }

        private func restoreSelection(_ song: (index: Int, id: Int)?) {
            guard let song, let tracks = content?.source.list.tracks else { return }
            let index = tracks.indices.contains(song.index) && tracks[song.index].id == song.id
                ? song.index : tracks.firstIndex { $0.id == song.id }
            let paths: Set<IndexPath> = index.map { [IndexPath(item: $0, section: 0)] } ?? []
            if paths != collection.selectionIndexPaths { collection.selectionIndexPaths = paths }
        }

        private func reloadSongs() {
            // A reload can discard an item without another matching end-display callback.
            displayed.removeAll(keepingCapacity: true)
            collection.reloadData()
            updateObservedTracks()
        }

        private func updateVisibility() {
            let next = pageVisible && scroll.window != nil
            guard visible != next else { return }
            visible = next
            collection.isPresented = next
            if next {
                updateLayout(chromeChanged: true)
                reloadSongs()
                restoreSelection(parkedSelection)
                parkedSelection = nil
            } else {
                // Navigation can park this scroll view with its reusable items still attached.
                parkedSelection = selectedSong
                for item in displayed.values { item.releaseContent(releaseText: true) }
                observation.setTrackIDs([])
                header.releaseContent()
                footer.releaseContent()
                collection.clearHover()
            }
        }

        private func updateLayout(chromeChanged: Bool = false) {
            guard visible, let content else { return }
            let width = max(1, scroll.contentSize.width)
            let columns = PlaylistGridNavigation.columnCount(width: width)
            let available = width - 2 * Theme.Layout.contentInset - CGFloat(columns - 1) * flow.minimumInteritemSpacing
            let side = max(1, floor(available / CGFloat(columns)))
            let size = NSSize(width: side, height: side + (content.source.list.trailingText == nil ? 40 : 55))
            if flow.itemSize != size { flow.itemSize = size }
            let headerSize = header.update(content.header, width: width, fixedHeight: content.headerHeight,
                                           changed: chromeChanged, environment: environment)
            let footerSize = footer.update(content.footer, width: width, fixedHeight: content.footerHeight,
                                           changed: chromeChanged, environment: environment)
            if flow.headerReferenceSize != headerSize { flow.headerReferenceSize = headerSize }
            if flow.footerReferenceSize != footerSize { flow.footerReferenceSize = footerSize }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            content?.source.list.tracks.count ?? 0
        }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            collectionView.makeItem(withIdentifier: PlaylistGridItem.identifier, for: path)
        }

        func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at path: IndexPath) -> NSView {
            let wrapper = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: GridSupplement.identifier, for: path)
            (kind == NSCollectionView.elementKindSectionHeader ? header : footer).attach(to: wrapper)
            return wrapper
        }

        func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                            forRepresentedObjectAt path: IndexPath) {
            guard let item = item as? PlaylistGridItem else { return }
            displayed[path] = item
            // A prefetched item can outlive a same-length sort before its first display.
            if visible { bind(item, at: path) }
            item.card.hovered = collection.hovered == path
            updateObservedTracks()
        }

        func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                            forRepresentedObjectAt path: IndexPath) {
            guard let item = item as? PlaylistGridItem else { return }
            item.releaseContent()
            if displayed[path] === item { displayed.removeValue(forKey: path) }
            updateObservedTracks()
        }

        private func bind(_ item: PlaylistGridItem, at path: IndexPath) {
            guard let source = content?.source, source.list.tracks.indices.contains(path.item) else { return }
            item.bind(source.presentation(at: path.item), at: path.item,
                      activate: { [weak self] index in self?.activate(index) },
                      openArtist: { [weak self] id in self?.content?.source.openArtist(id) })
        }

        private func refreshDisplayed(affectedIDs: Set<Int>? = nil) {
            guard visible else { return }
            for (path, item) in displayed {
                if let affectedIDs, let id = item.card.trackID, !affectedIDs.contains(id) { continue }
                bind(item, at: path)
            }
        }

        private func updateObservedTracks() {
            guard visible, !observationUpdatePending else { return }
            observationUpdatePending = true
            // AppKit attaches a whole line of cards at once. Update subscriptions
            // after that batch, when the visible set has settled.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.observationUpdatePending = false
                if self.visible {
                    self.observation.setTrackIDs(Set(self.displayed.values.compactMap { $0.card.trackID }))
                }
            }
        }

        private func click(_ path: IndexPath, count: Int) {
            guard visible, let source = content?.source, source.list.tracks.indices.contains(path.item) else { return }
            collection.selectionIndexPaths = [path]
            collection.window?.makeFirstResponder(collection)
            if source.list.selection != nil {
                source.toggleSelection(at: path.item)
            } else if count == 2 { _ = source.activate(at: path.item) }
        }

        private func activate(_ index: Int) {
            guard visible, let source = content?.source, source.list.tracks.indices.contains(index) else { return }
            let path = IndexPath(item: index, section: 0)
            collection.selectionIndexPaths = [path]
            if source.list.selection != nil { source.toggleSelection(at: index) }
            else { _ = source.activate(at: index) }
        }

        func perform(_ action: ShortcutAction, byRow: Bool) -> Bool {
            guard visible, let content else { return false }
            switch action {
            case .searchPlaylist:
                // An offscreen supplementary header may have no native field until it is attached again.
                guard content.hasSearchField else { return false }
                scroll.contentView.scroll(to: .zero)
                collection.layoutSubtreeIfNeeded()
                guard let field = collection.searchField, field.window != nil else { return false }
                field.focusAndSelect()
            case .selectPreviousRow, .selectNextRow:
                let stride = byRow ? PlaylistGridNavigation.columnCount(width: scroll.contentSize.width) : 1
                guard let index = PlaylistGridNavigation.destination(count: content.source.list.tracks.count,
                    selectedIndex: collection.selectionIndexPaths.first?.item,
                    offset: action == .selectNextRow ? stride : -stride) else { return false }
                let path = IndexPath(item: index, section: 0)
                collection.selectionIndexPaths = [path]
                reveal(path)
                collection.window?.makeFirstResponder(collection)
            case .playSelectedRow:
                guard let path = collection.selectionIndexPaths.first else { return false }
                reveal(path)
                return content.source.activate(at: path.item)
            case .playCurrentPlaylist: return content.playCollection()
            default: return false
            }
            return true
        }

        private func reveal(_ path: IndexPath) {
            if let frame = flow.layoutAttributesForItem(at: path)?.frame, !collection.visibleRect.contains(frame) {
                collection.scrollToVisible(frame)
            }
        }
    }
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
            if (offset < 0 && row == 0) || (offset > 0 && row == (count - 1) / stride) { return index }
        }
        return min(count - 1, max(0, index + offset))
    }
}

final class PlaylistSongCollectionView: NSCollectionView, PlaylistShortcutTarget {
    var isPresented = false
    var perform: ((ShortcutAction, Bool) -> Bool)?
    var onClick: ((IndexPath, Int) -> Void)?
    var makeMenu: ((IndexPath) -> NSMenu?)?
    var onHover: ((IndexPath?, IndexPath?) -> Void)?
    private(set) var hovered: IndexPath?
    private var tracking: NSTrackingArea?

    var searchField: ShortcutSearchField.Field? {
        descendant(of: ShortcutSearchField.Field.self, matching: { $0.isPlaylistSearch })
    }

    override var acceptsFirstResponder: Bool { true }

    override func prepareContent(in rect: NSRect) {
        let visible = visibleRect
        // Limit work for a fast fling to roughly one extra row on each side.
        let margin = min(visible.height / 2, Theme.Layout.cardSize)
        let nearby = visible.insetBy(dx: 0, dy: -margin)
        super.prepareContent(in: rect.intersection(nearby).union(visible))
    }

    func performPlaylistShortcut(_ action: ShortcutAction, byRow: Bool) -> Bool {
        perform?(action, byRow) == true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func updateHover() {
        guard let window, window.isKeyWindow, isPresented else { return clearHover() }
        setHovered(trackHoverLocation(at: window.mouseLocationOutsideOfEventStream).flatMap(song(at:)))
    }

    /// Cards hand their background and artwork hits to the collection. AppKit's
    /// view-based lookup then returns nil even inside a visible card's frame.
    func song(at point: NSPoint) -> IndexPath? {
        let rect = NSRect(origin: point, size: NSSize(width: 1, height: 1))
        return collectionViewLayout?.layoutAttributesForElements(in: rect).first {
            $0.representedElementCategory == .item && $0.frame.contains(point)
        }?.indexPath
    }

    func clearHover() { setHovered(nil) }

    private func setHovered(_ path: IndexPath?) {
        guard hovered != path else { return }
        let old = hovered
        hovered = path
        onHover?(old, path)
    }

    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { clearHover() }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let path = song(at: point) else { return super.mouseDown(with: event) }
        onClick?(path, event.clickCount)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return song(at: point).flatMap { makeMenu?($0) }
    }

    override func keyDown(with event: NSEvent) {
        if ShortcutManager.shared.handleKeyEvent(event) { return }
        // Reassigned shortcuts must take precedence over AppKit's built-in arrow navigation.
        if [36, 76, 123, 124, 125, 126].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { return }
        super.keyDown(with: event)
    }
}

final class GridScrollView: NSScrollView {
    var onWidthChange: (() -> Void)?
    var onWindowChange: (() -> Void)?
    private var previousWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let width = contentSize.width
        if width > 0, width != previousWidth {
            previousWidth = width
            onWidthChange?()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

private final class GridSupplement: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("playlistGridChrome")
}

@MainActor
private final class GridChrome {
    private var host: NSHostingView<AnyView>?
    private weak var wrapper: NSView?
    private var size: CGSize = .zero

    func update(_ content: AnyView, width: CGFloat, fixedHeight: CGFloat?, changed: Bool,
                environment: EnvironmentValues) -> CGSize {
        guard changed || width != size.width || host == nil else { return size }
        let host = self.host ?? NSHostingView(rootView: AnyView(EmptyView()))
        self.host = host
        host.autoresizingMask = [.width, .height]
        let root = content.noFocusRing().environment(\.self, environment)
        if let fixedHeight {
            host.sizingOptions = []
            host.rootView = AnyView(root.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            size = CGSize(width: width, height: max(1, fixedHeight))
        } else {
            host.sizingOptions = [.intrinsicContentSize]
            host.rootView = AnyView(root.frame(width: width, alignment: .topLeading).fixedSize(horizontal: false, vertical: true))
            size = CGSize(width: width, height: max(1, ceil(host.intrinsicContentSize.height)))
        }
        if let wrapper { attach(to: wrapper) }
        return size
    }

    func attach(to wrapper: NSView) {
        self.wrapper = wrapper
        guard let host, host.superview !== wrapper else { return }
        host.removeFromSuperview()
        host.frame = wrapper.bounds
        wrapper.addSubview(host)
    }

    func releaseContent() {
        host?.removeFromSuperview()
        host = nil
    }
}
