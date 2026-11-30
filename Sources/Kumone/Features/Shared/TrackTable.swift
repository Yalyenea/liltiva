import AppKit
import Combine
import SwiftUI

/// AppKit owns scrolling and cell reuse. Delegate heights keep the header,
/// songs and footer independent of SwiftUI measurement and playback updates.
struct TrackTable: NSViewRepresentable {
    let source: NativeTrackSource
    let header: AnyView
    let footer: AnyView
    var headerHeight: CGFloat? = nil
    var footerHeight: CGFloat? = nil
    var playCollection: (() -> Bool)? = nil
    var pageVisibility = PlaylistPageVisibility(true)
    var rowHeight: CGFloat { source.list.style.desktopRowHeight + 1 }

    func makeCoordinator() -> Coordinator { Coordinator(visibility: .shared, pageVisibility: pageVisibility) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.scrollViewportSize(current: nsView.bounds.size)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.update(self, environment: context.environment)
        return context.coordinator.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(self, environment: context.environment)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let rowIdentifier = NSUserInterfaceItemIdentifier("trackRow")
        private static let cellIdentifier = NSUserInterfaceItemIdentifier("track")

        let scrollView = ScrollView()
        let table = SongTable()
        private var content: TrackTable?
        private var songCount = 0
        private var environment = EnvironmentValues()
        private let headerCell = Cell()
        private let footerCell = Cell()
        private var headerHeight: CGFloat = 1
        private var footerHeight: CGFloat = 1
        private var pageIsVisible = false
        private var isAttached = true
        private var isContentVisible: Bool { pageIsVisible && isAttached }
        private var observationUpdatePending = false
        private lazy var observation = NativeTrackObservation { [weak self] ids in
            self?.refreshAvailableCells(affected: ids)
        }
        private var visibilitySubscription: AnyCancellable?

        override convenience init() { self.init(visibility: .shared) }

        init(visibility: MainWindowVisibility, pageVisibility: PlaylistPageVisibility = .init(true)) {
            super.init()
            let column = NSTableColumn(identifier: .init("tracks"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.headerView = nil
            table.style = .plain
            table.backgroundColor = .clear
            table.intercellSpacing = .zero
            table.rowSizeStyle = .custom
            table.rowHeight = TrackRowStyle.full.desktopRowHeight + 1
            table.usesAutomaticRowHeights = false
            table.selectionHighlightStyle = .regular
            table.focusRingType = .none
            table.allowsMultipleSelection = false
            table.allowsEmptySelection = true
            table.allowsTypeSelect = false
            table.moveSelection = { [weak self] forward in self?.moveSelection(forward: forward) ?? false }
            table.activateSelection = { [weak self] in self?.activateSelection() ?? false }
            table.focusSearch = { [weak self] in self?.focusSearch() ?? false }
            // Keep collection playback on the table so it survives an offscreen header host.
            table.playCollection = { [weak self] in
                guard let self, self.isContentVisible else { return false }
                return self.content?.playCollection?() == true
            }
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.autoresizingMask = [.width]
            table.dataSource = self
            table.delegate = self
            scrollView.contentView = SongClipView()
            scrollView.documentView = table
            scrollView.focusRingType = .none
            // AppKit tables configure their indicators separately from SwiftUI.
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.drawsBackground = false
            scrollView.borderType = .noBorder
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.onWidthChange = { [weak self] in self?.updateChrome(contentChanged: false) }
            table.target = self
            table.doubleAction = #selector(doubleClicked)
            table.contextMenu = { [weak self] row in
                guard let self, self.isSong(row) else { return nil }
                return self.content?.source.menu(at: row - 1) { [weak table = self.table] in table?.updateHoverFromWindow() }
            }
            table.selectDownload = { [weak self] row in
                guard let self, self.isSong(row), self.content?.source.list.selection != nil else { return false }
                self.content?.source.toggleSelection(at: row - 1)
                return true
            }
            scrollView.onScroll = { [weak table] in table?.updateHoverFromWindow() }
            scrollView.onAttachmentChange = { [weak self] attached in
                guard let self, self.isAttached != attached else { return }
                self.isAttached = attached
                self.updateVisibility()
            }
            visibilitySubscription = visibility.browsingVisibility(on: pageVisibility)
                .sink { [weak self] visible in
                    guard let self else { return }
                    self.pageIsVisible = visible
                    self.updateVisibility()
                }
        }

        var source: NativeTrackSource? { content?.source }

        private func isSong(_ row: Int) -> Bool {
            isContentVisible && row > 0 && row <= songCount
        }

        @objc private func doubleClicked() {
            let row = table.clickedRow
            guard isSong(row) else { return }
            _ = source?.activate(at: row - 1)
        }

        func update(_ next: TrackTable, environment: EnvironmentValues) {
            let previousCount = songCount
            let highlightStyle: NSTableView.SelectionHighlightStyle = next.source.list.selection == nil ? .regular : .none
            if table.selectionHighlightStyle != highlightStyle { table.selectionHighlightStyle = highlightStyle }
            let selectedIndex = table.selectedRow - 1
            let selectedID = source.flatMap { $0.list.tracks.indices.contains(selectedIndex) ? $0.list.tracks[selectedIndex].id : nil }
            let isInitialUpdate = content == nil
            let rowHeightChanged = content?.rowHeight != next.rowHeight
            let sourceChanged = source.map { !next.source.hasSameContent(as: $0) } ?? true
            content = next
            songCount = next.source.list.tracks.count
            self.environment = environment
            var changedHeights = updateChrome(notifyTable: false)
            if rowHeightChanged { table.rowHeight = next.rowHeight }
            if isInitialUpdate {
                table.reloadData()
            } else if previousCount != songCount {
                // Uniform song rows are reusable positions. Resize their range
                // in place and keep both chrome rows attached.
                // Keeping the header attached preserves the live search editor.
                NSAnimationContext.runAnimationGroup { animation in
                    animation.duration = 0
                    if songCount < previousCount {
                        table.removeRows(at: IndexSet(integersIn: (songCount + 1)...previousCount), withAnimation: [])
                    } else {
                        table.insertRows(at: IndexSet(integersIn: (previousCount + 1)...songCount), withAnimation: [])
                    }
                }
            }
            if sourceChanged, let selectedID {
                let index = table.selectedRow - 1
                if !next.source.list.tracks.indices.contains(index) || next.source.list.tracks[index].id != selectedID {
                    if let nextIndex = next.source.list.tracks.firstIndex(where: { $0.id == selectedID }) {
                        table.selectRowIndexes(IndexSet(integer: nextIndex + 1), byExtendingSelection: false)
                    } else {
                        table.deselectAll(nil)
                    }
                }
            }
            if sourceChanged { refreshAvailableCells() }
            // AppKit caches delegate heights independently of the default
            // rowHeight, so changing styles must invalidate existing songs.
            if rowHeightChanged, !isInitialUpdate {
                changedHeights.insert(integersIn: 1..<(songCount + 1))
            }
            notifyHeightChanges(changedHeights)
        }

        private func refreshAvailableCells(affected: Set<Int>? = nil) {
            guard isContentVisible, let source else { return }
            // AppKit can retain mounted rows outside preparedContentRect. Those rows
            // reappear without a delegate call after a sort or filter.
            table.enumerateAvailableRowViews { rowView, row in
                guard self.isSong(row), let cell = rowView.view(atColumn: 0) as? TrackTableCellView else { return }
                let index = row - 1
                if let affected, !affected.contains(source.list.tracks[index].id) { return }
                self.configure(cell, index: index, source: source)
            }
            if affected == nil { scheduleObservationUpdate() }
        }

        private func scheduleObservationUpdate() {
            guard isContentVisible, !observationUpdatePending else { return }
            observationUpdatePending = true
            // A single scroll event can attach and recycle several rows. Collect the
            // final set once, after AppKit completes that batch.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.observationUpdatePending = false
                guard self.isContentVisible else { return }
                var ids = Set<Int>()
                self.table.enumerateAvailableRowViews { rowView, _ in
                    if let cell = rowView.view(atColumn: 0) as? TrackTableCellView,
                       let id = cell.presentation?.track.id { ids.insert(id) }
                }
                self.observation.setTrackIDs(ids)
            }
        }

        private func updateVisibility() {
            table.isPresented = isContentVisible
            if isContentVisible {
                updateChrome()
                refreshAvailableCells()
                table.updateHoverFromWindow()
            } else {
                table.clearHover()
                headerCell.releaseHostedContent()
                footerCell.releaseHostedContent()
                table.enumerateAvailableRowViews { rowView, _ in
                    (rowView.view(atColumn: 0) as? TrackTableCellView)?.releaseContent(releaseText: true)
                }
                observation.setTrackIDs([])
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { songCount + 2 }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if row == 0 { return headerHeight }
            if row == songCount + 1 { return footerHeight }
            return content?.rowHeight ?? tableView.rowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            row > 0 && row <= songCount
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            if let rowView = tableView.makeView(withIdentifier: Self.rowIdentifier, owner: self) as? SelectionRow {
                return rowView
            }
            let rowView = SelectionRow()
            rowView.identifier = Self.rowIdentifier
            return rowView
        }

        @discardableResult
        func moveSelection(forward: Bool) -> Bool {
            guard isContentVisible, songCount > 0 else { return false }
            let index = table.selectedRow < 1 ? (forward ? 1 : songCount)
                : min(songCount, max(1, table.selectedRow + (forward ? 1 : -1)))
            table.window?.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            return true
        }

        @discardableResult
        func activateSelection() -> Bool {
            let row = table.selectedRow
            guard isSong(row) else { return false }
            return source?.activate(at: row - 1) == true
        }

        @discardableResult
        func focusSearch() -> Bool {
            guard isContentVisible,
                  let field = headerCell.host.descendant(of: ShortcutSearchField.Field.self,
                                                       matching: { $0.isPlaylistSearch }) else { return false }
            table.scrollRowToVisible(0)
            table.layoutSubtreeIfNeeded()
            field.focusAndSelect()
            return true
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            if row == 0 { return headerCell }
            if row == songCount + 1 { return footerCell }
            let cell = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? TrackTableCellView
                ?? TrackTableCellView()
            cell.identifier = Self.cellIdentifier
            cell.coordinator = self
            return cell
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            guard isSong(row), let source, let cell = rowView.view(atColumn: 0) as? TrackTableCellView else { return }
            configure(cell, index: row - 1, source: source)
            scheduleObservationUpdate()
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            guard let cell = rowView.view(atColumn: 0) as? TrackTableCellView else { return }
            cell.releaseContent()
            scheduleObservationUpdate()
        }

        private func configure(_ cell: TrackTableCellView, index: Int, source: NativeTrackSource) {
            cell.bind(source.presentation(at: index), at: index)
            cell.isHovered = table.hoveredRow == index + 1
        }

        /// Measure only the two chrome views on content/width changes. Keep
        /// these hosts alive offscreen so view state and measured heights survive
        /// cell reuse; scrolling and playback never measure the whole song list.
        @discardableResult
        private func updateChrome(contentChanged: Bool = true, notifyTable: Bool = true) -> IndexSet {
            guard isContentVisible, let content else { return [] }
            let width = scrollView.contentSize.width
            let nextHeader = contentChanged || content.headerHeight == nil
                ? measure(content.header, in: headerCell, width: width, fixedHeight: content.headerHeight)
                : headerHeight
            let nextFooter = contentChanged || content.footerHeight == nil
                ? measure(content.footer, in: footerCell, width: width, fixedHeight: content.footerHeight)
                : footerHeight
            var changed = IndexSet()
            if nextHeader != headerHeight { changed.insert(0) }
            if nextFooter != footerHeight { changed.insert(songCount + 1) }
            headerHeight = nextHeader
            footerHeight = nextFooter
            if notifyTable { notifyHeightChanges(changed) }
            return changed
        }

        private func measure(_ view: AnyView, in cell: Cell, width: CGFloat,
                             fixedHeight: CGFloat?) -> CGFloat {
            if let fixedHeight {
                // AppKit can resize this host directly; assigning a new SwiftUI
                // root for every animation frame would rebuild fixed chrome.
                cell.host.sizingOptions = []
                cell.host.rootView = AnyView(view
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .noFocusRing()
                    .environment(\.self, environment))
                return max(1, fixedHeight)
            }
            cell.host.sizingOptions = [.intrinsicContentSize]
            cell.host.rootView = AnyView(view
                .frame(width: max(1, width), alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .noFocusRing()
                .environment(\.self, environment))
            // The representable receives its viewport after makeNSView.
            // Defer flexible measurement until that width is available.
            guard width > 0 else { return 1 }
            return max(1, ceil(cell.host.intrinsicContentSize.height))
        }

        private func notifyHeightChanges(_ indexes: IndexSet) {
            guard !indexes.isEmpty else { return }
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0
                table.noteHeightOfRows(withIndexesChanged: indexes)
            }
        }
    }

    final class SongTable: NSTableView, PlaylistShortcutTarget {
        var isPresented = false

        // Keyboard selection explicitly transfers focus here, including before the first row is selected.
        override var acceptsFirstResponder: Bool { true }

        func performPlaylistShortcut(_ action: ShortcutAction, byRow: Bool) -> Bool {
            switch action {
            case .searchPlaylist: return focusSearch?() == true
            case .selectPreviousRow: return moveSelection?(false) == true
            case .selectNextRow: return moveSelection?(true) == true
            case .playCurrentPlaylist: return playCollection?() == true
            case .playSelectedRow: return activateSelection?() == true
            default: return false
            }
        }

        var moveSelection: ((Bool) -> Bool)?
        var activateSelection: (() -> Bool)?
        var focusSearch: (() -> Bool)?
        var playCollection: (() -> Bool)?

        var contextMenu: ((Int) -> NSMenu?)?
        var selectDownload: ((Int) -> Bool)?
        private var hoverArea: NSTrackingArea?
        private(set) var hoveredRow = -1

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // inVisibleRect follows the clip view as it scrolls and resizes.
            guard hoverArea == nil else { return }
            let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                                                            .mouseEnteredAndExited, .mouseMoved],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
            updateHoverFromWindow()
        }

        override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
        override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
        override func mouseExited(with event: NSEvent) { clearHover() }

        func updateHoverFromWindow() {
            guard let window, window.isKeyWindow else { clearHover(); return }
            updateHover(at: window.mouseLocationOutsideOfEventStream)
        }

        private func updateHover(at point: NSPoint) {
            guard isPresented else { clearHover(); return }
            setHover(trackHoverLocation(at: point).map { row(at: $0) } ?? -1)
        }

        func clearHover() { setHover(-1) }

        private func setHover(_ row: Int) {
            guard row != hoveredRow else { return }
            let old = hoveredRow
            hoveredRow = row
            for index in [old, row] where index >= 0 && index < numberOfRows {
                let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? TrackTableCellView
                cell?.isHovered = index == row
            }
        }

        override func mouseDown(with event: NSEvent) {
            let index = row(at: convert(event.locationInWindow, from: nil))
            if selectDownload?(index) == true {
                window?.makeFirstResponder(self)
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                return
            }
            super.mouseDown(with: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let index = row(at: convert(event.locationInWindow, from: nil))
            return contextMenu?(index) ?? super.menu(for: event)
        }

        var preparationBounds: NSRect {
            let visible = visibleRect
            return visible.insetBy(dx: 0, dy: -min(visible.height / 2, 6 * rowHeight))
        }

        override func prepareContent(in rect: NSRect) {
            super.prepareContent(in: rect.intersection(preparationBounds).union(visibleRect))
        }

        override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
            // AppKit normally requires an editable control's row to be selected,
            // but the playlist search lives in our nonselectable header row.
            if let field = responder as? ShortcutSearchField.Field, field.isPlaylistSearch {
                return true
            }
            return super.validateProposedFirstResponder(responder, for: event)
        }

        override func keyDown(with event: NSEvent) {
            if ShortcutManager.shared.handleKeyEvent(event) { return }
            // Clearing/reassigning a list shortcut must also disable AppKit's
            // built-in equivalent, rather than silently restoring the old key.
            if [36, 76, 125, 126].contains(event.keyCode),
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { return }
            super.keyDown(with: event)
        }
    }

    /// AppKit text can re-rasterize as it crosses fractional backing pixels.
    /// Keep normal motion on the display's pixel grid while preserving fine
    /// input, rubber-banding and the exact first/last scroll positions.
    final class SongClipView: NSClipView {
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposedBounds)
            rect.origin = alignedOrigin(rect.origin, height: rect.height)
            return rect
        }

        override func scroll(to newOrigin: NSPoint) {
            super.scroll(to: alignedOrigin(newOrigin, height: bounds.height))
        }

        private func alignedOrigin(_ origin: NSPoint, height: CGFloat) -> NSPoint {
            guard let scale = window?.backingScaleFactor else { return origin }
            let pixel = 1 / scale
            guard abs(origin.y - bounds.minY) >= pixel else { return origin }
            let document = documentRect
            guard origin.y > document.minY + pixel, origin.y < document.maxY - height - pixel else { return origin }
            return NSPoint(x: origin.x, y: (origin.y * scale).rounded() / scale)
        }
    }

    final class SelectionRow: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            guard selectionHighlightStyle != .none else { return }
            NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 14, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
    }

    @MainActor
    final class ScrollView: NSScrollView {
        var onWidthChange: (() -> Void)?
        var onAttachmentChange: ((Bool) -> Void)?
        var onScroll: (() -> Void)?
        private var measuredWidth: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttachmentChange?(window != nil)
        }

        override func reflectScrolledClipView(_ clipView: NSClipView) {
            super.reflectScrolledClipView(clipView)
            onScroll?()
        }

        override func layout() {
            super.layout()
            let width = contentSize.width
            guard width > 0, width != measuredWidth else { return }
            measuredWidth = width
            onWidthChange?()
        }
    }

    @MainActor
    final class Cell: NSTableCellView {
        private var hostedView: NSHostingView<AnyView>?

        var host: NSHostingView<AnyView> {
            if let hostedView { return hostedView }
            return makeHost(root: AnyView(EmptyView()))
        }

        private func makeHost(root: AnyView) -> NSHostingView<AnyView> {
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            host.frame = bounds
            addSubview(host)
            hostedView = host
            return host
        }

        override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func releaseHostedContent() {
            hostedView?.removeFromSuperview()
            hostedView = nil
        }

        override func layout() {
            super.layout()
            if let hostedView, hostedView.frame != bounds { hostedView.frame = bounds }
        }
    }
}
