import AppKit
import Combine
import SwiftUI

/// AppKit owns scrolling and cell reuse. Delegate heights keep the header,
/// songs and footer independent of SwiftUI measurement and playback updates.
struct TrackTable: NSViewRepresentable {
    let trackIDs: [Int]
    let header: AnyView
    let footer: AnyView
    var headerHeight: CGFloat? = nil
    var footerHeight: CGFloat? = nil
    var rowHeight: CGFloat = TrackRowStyle.full.desktopRowHeight + 1
    var playCollection: (() -> Bool)? = nil
    let row: (Int) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator() }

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
        private var contentRevision: UInt64 = 0
        private var environment = EnvironmentValues()
        private let headerCell = Cell()
        private let footerCell = Cell()
        private var headerHeight: CGFloat = 1
        private var footerHeight: CGFloat = 1
        private let cells = NSHashTable<Cell>.weakObjects()
        private var visibilitySubscription: AnyCancellable?
        private var isContentVisible: Bool

        override convenience init() { self.init(visibility: .shared) }

        init(visibility: MainWindowVisibility) {
            isContentVisible = visibility.isOnScreen && visibility.isBrowsingVisible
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
            table.refusesFirstResponder = false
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
            scrollView.documentView = table
            scrollView.focusRingType = .none
            // AppKit tables configure their indicators separately from SwiftUI.
            scrollView.hasVerticalScroller = false
            scrollView.hasHorizontalScroller = false
            scrollView.drawsBackground = false
            scrollView.borderType = .noBorder
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.onWidthChange = { [weak self] in self?.updateChrome(contentChanged: false) }
            // Hidden SwiftUI windows may defer view updates. Release their
            // native hosts directly, including cells in AppKit's reuse pool.
            visibilitySubscription = visibility.$isOnScreen.combineLatest(visibility.$isBrowsingVisible)
                .sink { [weak self] onScreen, browsing in
                    guard let self else { return }
                    let visible = onScreen && browsing
                    guard visible != self.isContentVisible else { return }
                    self.isContentVisible = visible
                    if self.isContentVisible {
                        self.updateChrome()
                        self.refreshAvailableCells()
                    } else {
                        self.releaseHostedContent()
                    }
                }
        }

        func update(_ next: TrackTable, environment: EnvironmentValues) {
            let previousCount = songCount
            let selectedIndex = table.selectedRow - 1
            let selectedID = content.flatMap { $0.trackIDs.indices.contains(selectedIndex) ? $0.trackIDs[selectedIndex] : nil }
            let isInitialUpdate = content == nil
            let rowHeightChanged = content?.rowHeight != next.rowHeight
            content = next
            songCount = next.trackIDs.count
            contentRevision &+= 1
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
            if let selectedID {
                let index = table.selectedRow - 1
                if !next.trackIDs.indices.contains(index) || next.trackIDs[index] != selectedID {
                    if let nextIndex = next.trackIDs.firstIndex(of: selectedID) {
                        table.selectRowIndexes(IndexSet(integer: nextIndex + 1), byExtendingSelection: false)
                    } else {
                        table.deselectAll(nil)
                    }
                }
            }
            refreshAvailableCells()
            // AppKit caches delegate heights independently of the default
            // rowHeight, so changing styles must invalidate existing songs.
            if rowHeightChanged, !isInitialUpdate {
                changedHeights.insert(integersIn: 1..<(songCount + 1))
            }
            notifyHeightChanges(changedHeights)
        }

        private func refreshAvailableCells() {
            guard isContentVisible else { return }
            // Resolve row geometry through the table and include the nearby
            // overdraw, whose cells can scroll into view without a delegate call.
            let visible = table.visibleRect
            let prepared = table.preparedContentRect.intersection(table.preparationBounds)
            let rows = table.rows(in: visible.union(prepared))
            guard rows.location != NSNotFound else { return }
            for index in rows.location..<NSMaxRange(rows) {
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? Cell {
                    configure(cell, at: index)
                }
            }
        }

        private func releaseHostedContent() {
            // Keep the table, its geometry and the page model alive. Only
            // render trees are rebuilt when the same rows become visible.
            headerCell.releaseHostedContent()
            footerCell.releaseHostedContent()
            for cell in cells.allObjects { cell.releaseHostedContent() }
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
            let index = table.selectedRow
            guard isContentVisible, index > 0, index <= songCount,
                  let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? Cell else { return false }
            configure(cell, at: index)
            cell.host.layoutSubtreeIfNeeded()
            guard let activate = cell.host.descendant(of: TrackActivationTarget.Target.self)?.activate else { return false }
            activate()
            return true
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
            let cell: Cell
            if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? Cell {
                cell = reused
            } else {
                cell = Cell()
                cell.identifier = Self.cellIdentifier
                cells.add(cell)
            }
            // AppKit builds the row's key-view loop before didAdd. Let it
            // traverse the existing host graph during row insertion.
            if isContentVisible { _ = cell.host }
            return cell
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            // Bind the new content before display, after AppKit's focus pass.
            if row > 0, row <= songCount, let cell = rowView.view(atColumn: 0) as? Cell {
                configure(cell, at: row)
            }
        }

        private func configure(_ cell: Cell, at index: Int) {
            guard isContentVisible, let content else { return }
            guard index > 0, index <= songCount, cell !== headerCell, cell !== footerCell else { return }
            let trackIndex = index - 1
            guard cell.rowIndex != trackIndex || cell.contentRevision != contentRevision else { return }
            cell.rowIndex = trackIndex
            cell.contentRevision = contentRevision
            // A reused host must retain its view graph. Keying the entire root
            // by song ID destroys and rebuilds every label, button and layout.
            // TrackRow scopes its transient interaction state to the song.
            cell.update(content.row(trackIndex), environment: environment)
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

    final class SongTable: NSTableView {
        var moveSelection: ((Bool) -> Bool)?
        var activateSelection: (() -> Bool)?
        var focusSearch: (() -> Bool)?
        var playCollection: (() -> Bool)?

        var preparationBounds: NSRect {
            // Each prepared song owns a hosting view, controls and artwork.
            // Keep two spare rows at each edge even in tall windows.
            let visible = visibleRect
            return visible.insetBy(dx: 0, dy: -min(visible.height / 2, 2 * rowHeight))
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

    final class SelectionRow: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 14, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
    }

    @MainActor
    final class ScrollView: NSScrollView {
        var onWidthChange: (() -> Void)?
        private var measuredWidth: CGFloat = 0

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
        var rowIndex = -1
        var contentRevision: UInt64 = 0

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
            rowIndex = -1
        }

        func update(_ view: AnyView, environment: EnvironmentValues) {
            let root = AnyView(view
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .noFocusRing()
                .environment(\.self, environment))
            if let hostedView { hostedView.rootView = root }
            else { _ = makeHost(root: root) }
        }

        override func layout() {
            super.layout()
            if let hostedView, hostedView.frame != bounds { hostedView.frame = bounds }
        }
    }
}
