import AppKit
import SwiftUI
import Testing
@testable import KumoneCore

@Suite("Native song-list geometry")
@MainActor
struct TrackTableTests {
    @Test func listScrollAlignsNormalMotionAndPreservesSubpixelInput() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        let clip = TrackTable.SongClipView()
        scroll.contentView = clip
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 2_000))
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        let scale = window.backingScaleFactor
        clip.scroll(to: NSPoint(x: 0, y: 100 + 0.3 / scale))
        #expect(abs(clip.bounds.minY - 100) < 0.001)
        clip.scroll(to: NSPoint(x: 0, y: 100 + 0.2 / scale))
        #expect(abs(clip.bounds.minY - (100 + 0.2 / scale)) < 0.001)
    }

    @Test func clickingSearchDoesNotRequireSelectingTheHeaderRow() throws {
        let coordinator = TrackTable.Coordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = coordinator.scrollView
        let header = ShortcutSearchField(text: .constant(""), placeholder: "Search", isPlaylistSearch: true)
            .frame(height: 30)
        coordinator.update(TrackTable(source: nativeTableTestSource([1]), header: AnyView(header), footer: AnyView(Color.clear),
                                      headerHeight: 40, footerHeight: 20),
                           environment: EnvironmentValues())
        coordinator.scrollView.layoutSubtreeIfNeeded()
        coordinator.table.layoutSubtreeIfNeeded()
        let field = try #require(coordinator.scrollView.descendant(of: ShortcutSearchField.Field.self))
        let location = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        #expect(!coordinator.tableView(coordinator.table, shouldSelectRow: 0))
        #expect(coordinator.table.selectedRow == -1)
        #expect(coordinator.table.validateProposedFirstResponder(field, for: click))
    }

    @Test func filteringRetainsTheSearchEditorAndAllowsContinuousChineseInput() throws {
        let coordinator = TrackTable.Coordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = coordinator.scrollView
        var query = ""
        let header = AnyView(ShortcutSearchField(text: Binding(get: { query }, set: { query = $0 }),
                                                placeholder: "Search", isPlaylistSearch: true).frame(height: 30))
        func content(_ ids: [Int]) -> TrackTable {
            TrackTable(source: nativeTableTestSource(ids), header: header, footer: AnyView(Color.clear),
                       headerHeight: 40, footerHeight: 20)
        }
        coordinator.update(content(Array(0..<200)), environment: EnvironmentValues())
        coordinator.table.layoutSubtreeIfNeeded()
        let field = try #require(coordinator.scrollView.descendant(of: ShortcutSearchField.Field.self))
        field.focusAndSelect()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("夜", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(query == "夜")
        coordinator.update(content([1, 4]), environment: EnvironmentValues())
        #expect(window.firstResponder === editor)
        #expect(field.window === window)
        editor.insertText("曲", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(query == "夜曲")
        coordinator.update(content(Array(0..<200)), environment: EnvironmentValues())
        window.makeFirstResponder(coordinator.table)
        coordinator.table.scrollRowToVisible(199)
        coordinator.table.layoutSubtreeIfNeeded()
        #expect(coordinator.focusSearch())
        #expect((window.firstResponder as? NSTextView)?.delegate === field)
    }

    @Test func keyboardSelectionSkipsChromeAndFollowsTrackIdentityAfterFiltering() {
        let coordinator = TrackTable.Coordinator()
        var content = fixture(count: 3)
        coordinator.update(content, environment: EnvironmentValues())
        #expect(!coordinator.tableView(coordinator.table, shouldSelectRow: 0))
        #expect(!coordinator.tableView(coordinator.table, shouldSelectRow: 4))
        #expect(coordinator.moveSelection(forward: true))
        #expect(coordinator.table.selectedRow == 1)
        #expect(coordinator.moveSelection(forward: true))
        #expect(coordinator.table.selectedRow == 2)
        content = TrackTable(source: nativeTableTestSource([1, 2]), header: content.header, footer: content.footer,
                             headerHeight: 246, footerHeight: 100)
        coordinator.update(content, environment: EnvironmentValues())
        #expect(coordinator.table.selectedRow == 1)
        coordinator.update(fixture(count: 0), environment: EnvironmentValues())
        #expect(coordinator.table.selectedRow == -1)
        #expect(!coordinator.moveSelection(forward: true))
        #expect(!coordinator.activateSelection())
    }

    @Test func returnHonorsBatchSelectionAndTheWholeRowTogglesIt() throws {
        var selected: Set<Int> = []
        let selection = Binding(get: { selected }, set: { selected = $0 })
        let coordinator = TrackTable.Coordinator()
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let content = TrackTable(source: nativeTableTestSource([71, 82], selection: selection),
                                 header: AnyView(Color.clear), footer: AnyView(Color.clear),
                                 headerHeight: 20, footerHeight: 20)
        coordinator.update(content, environment: EnvironmentValues())
        #expect(coordinator.moveSelection(forward: true))
        #expect(!coordinator.activateSelection())
        let cell = try #require(coordinator.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TrackTableCellView)
        #expect(cell.accessibilityPerformPress())
        #expect(selected == [71])
        #expect(coordinator.table.selectDownload?(1) == true)
        #expect(selected.isEmpty)
    }

    @Test func batchSelectionCountsBothMouseDownEventsWithoutAnotherHighlight() throws {
        var selected: Set<Int> = []
        let coordinator = TrackTable.Coordinator()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 350),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = coordinator.scrollView
        let source = nativeTableTestSource([17], selection: Binding(get: { selected }, set: { selected = $0 }))
        coordinator.update(TrackTable(source: source, header: AnyView(Color.clear), footer: AnyView(Color.clear),
                                      headerHeight: 20, footerHeight: 20), environment: EnvironmentValues())
        let table = coordinator.table
        table.layoutSubtreeIfNeeded()
        let rect = table.rect(ofRow: 1)
        let location = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        for count in 1...2 {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
            table.mouseDown(with: event)
            #expect(selected.contains(17) == (count == 1))
        }
        #expect(table.selectionHighlightStyle == .none)
    }

    @Test func trackHoverRejectsAnOverlayCoveringTheSamePoint() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 320),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = try #require(window.contentView)
        let songs = NSView(frame: root.bounds.insetBy(dx: 20, dy: 20))
        root.addSubview(songs)
        let point = songs.convert(NSPoint(x: 100, y: 70), to: nil)
        #expect(songs.trackHoverLocation(at: point) != nil)
        let panel = NSView(frame: songs.frame)
        root.addSubview(panel)
        #expect(songs.trackHoverLocation(at: point) == nil)
        panel.isHidden = true
        #expect(songs.trackHoverLocation(at: point) != nil)
    }

    @Test(arguments: [true, false])
    func offscreenHeaderRetainsItsHeightAcrossContentUpdates(explicitHeight: Bool) {
        let coordinator = TrackTable.Coordinator()
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        var content = fixture(count: 1_200)
        if !explicitHeight { content.headerHeight = nil }
        coordinator.update(content, environment: EnvironmentValues())
        let table = coordinator.table
        // AppKit may defer geometry for distant rows. Realize the destination
        // before recording it, as it would be during an actual scroll.
        table.scrollRowToVisible(1_200)
        table.layoutSubtreeIfNeeded()
        let lastSong = table.rect(ofRow: 1_200)
        #expect(lastSong.height == 53)
        #expect(table.rect(ofRow: 0).height == 246)

        coordinator.scrollView.contentView.scroll(to: NSPoint(x: 0, y: lastSong.minY - 500))
        let offset = coordinator.scrollView.contentView.bounds.origin
        coordinator.update(content, environment: EnvironmentValues())
        table.layoutSubtreeIfNeeded()
        #expect(table.rect(ofRow: 1_200) == lastSong)
        #expect(coordinator.scrollView.contentView.bounds.origin == offset)
    }

    @Test func filteringKeepsHeaderAndFooterHeightsIncludingEmptyResults() {
        let coordinator = TrackTable.Coordinator()
        for count in [1_200, 2, 0, 90] {
            coordinator.update(fixture(count: count), environment: EnvironmentValues())
            let footer = coordinator.table.rect(ofRow: count + 1)
            #expect(coordinator.table.numberOfRows == count + 2)
            #expect(coordinator.table.rect(ofRow: 0).height == 246)
            if count > 0 {
                #expect(coordinator.table.rect(ofRow: count).height == 53)
            }
            if count == 0 { #expect(footer.minY == 246) }
            #expect(footer.height == 100)
        }
    }

    @Test func contentSizedChromeUpdatesWithoutChangingSongHeights() {
        let coordinator = TrackTable.Coordinator()
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        var content = TrackTable(source: nativeTableTestSource(Array(0..<30)),
                                 header: AnyView(Color.clear.frame(height: 220)),
                                 footer: AnyView(Color.clear.frame(height: 80)))
        coordinator.update(content, environment: EnvironmentValues())
        #expect(coordinator.table.rect(ofRow: 0).height == 220)
        #expect(coordinator.table.rect(ofRow: 31).height == 80)
        content = TrackTable(source: content.source,
                             header: AnyView(Color.clear.frame(height: 60)),
                             footer: AnyView(Color.clear.frame(height: 320)))
        coordinator.update(content, environment: EnvironmentValues())
        #expect(coordinator.table.rect(ofRow: 0).height == 60)
        #expect(coordinator.table.rect(ofRow: 31).height == 320)
        #expect(coordinator.table.rect(ofRow: 1).height == 53)
    }

    @Test func wrappedHeaderAdaptsToWindowWidth() {
        let coordinator = TrackTable.Coordinator()
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let header = Text(String(repeating: "An artist and a long album description. ", count: 12))
            .font(.system(size: 14)).padding(24)
        let content = TrackTable(source: nativeTableTestSource([1]), header: AnyView(header),
                                 footer: AnyView(Color.clear.frame(height: 80)))
        coordinator.update(content, environment: EnvironmentValues())
        coordinator.scrollView.layoutSubtreeIfNeeded()
        let wideHeight = coordinator.table.rect(ofRow: 0).height
        coordinator.scrollView.frame.size.width = 300
        coordinator.scrollView.needsLayout = true
        coordinator.scrollView.layoutSubtreeIfNeeded()
        #expect(coordinator.table.rect(ofRow: 0).height > wideHeight)
        #expect(coordinator.table.rect(ofRow: 1).height == 53)
    }

    @Test func collectionHeadersKeepEverySlotAndFirstSongAlignedAcrossPages() throws {
        let coordinator = TrackTable.Coordinator()
        let variants = ["Liked Songs", "Daily Recommendations", String(repeating: "A very long playlist title ", count: 8)]
        for width: CGFloat in [420, 540, 760, 900] {
            var reference: [String: CGRect]?
            for (index, title) in variants.enumerated() {
                let header = SongCollectionHeader(title: title) {
                    Color.clear.background(HeaderGeometryProbe(key: "artwork"))
                } metadata: {
                    Color.clear.overlay(alignment: .leading) { Text(index == 0 ? "1,653 songs" : "31 songs") }
                        .background(HeaderGeometryProbe(key: "metadata"))
                } summary: {
                    Color.clear.overlay(alignment: .leading) {
                        if index != 0 { Text("An optional description") }
                    }
                    .background(HeaderGeometryProbe(key: "summary"))
                } actions: {
                    SongCollectionActionRow {
                        Button("Play All") {}.buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
                            .background(HeaderGeometryProbe(key: "primary"))
                    } secondary: {
                        Color.clear.background(HeaderGeometryProbe(key: "secondary"))
                    } tertiary: {
                        Color.clear.background(HeaderGeometryProbe(key: "tertiary"))
                    } search: {
                        ShortcutSearchField(text: .constant(""), placeholder: "Search", isPlaylistSearch: true)
                            .background(HeaderGeometryProbe(key: "search"))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 14)
                // Measure the actual content, rather than supplying a fixed
                // table height that could hide an overflowing header.
                let content = TrackTable(source: nativeTableTestSource([1]), header: AnyView(header), footer: AnyView(Color.clear))
                coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: 700)
                coordinator.update(content, environment: EnvironmentValues())
                coordinator.scrollView.layoutSubtreeIfNeeded()
                coordinator.table.layoutSubtreeIfNeeded()
                let headerFrame = coordinator.table.rect(ofRow: 0)
                #expect(headerFrame.height == (width < 600 ? 150 : 142))
                var frames = ["header": headerFrame, "firstSong": coordinator.table.rect(ofRow: 1)]
                for key in ["artwork", "metadata", "summary", "primary", "secondary", "tertiary", "search"] {
                    let probe = try #require(coordinator.scrollView.descendant(of: HeaderGeometryView.self,
                                                                               matching: { $0.key == key }))
                    let frame = probe.convert(probe.bounds, to: coordinator.table)
                    #expect(frame.width > 0)
                    #expect(frame.height > 0)
                    #expect(headerFrame.contains(frame))
                    frames[key] = frame
                }
                let artwork = try #require(frames["artwork"])
                let primary = try #require(frames["primary"])
                let search = try #require(frames["search"])
                if width < 600 {
                    #expect(primary.minY >= artwork.maxY)
                    #expect(abs(primary.minX - artwork.minX) < 1)
                }
                #expect(search.minX > primary.maxX)
                #expect(search.width >= 140)
                if let reference { #expect(frames == reference) }
                else { reference = frames }
            }
        }
    }

    @Test func albumHeaderReflowsWithoutOverlappingTheFirstSong() {
        let coordinator = TrackTable.Coordinator()
        let header = AdaptiveStack(horizontalMinimum: 620, spacing: 20) {
            Color.clear.frame(width: 160, height: 160)
            Text(String(repeating: "Album title and description. ", count: 8))
                .font(.system(size: 14))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        let content = TrackTable(source: nativeTableTestSource([1]), header: AnyView(header),
                                 footer: AnyView(Color.clear.frame(height: 8)))
        var heights: [CGFloat] = []
        for width: CGFloat in [900, 420, 900] {
            coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: 700)
            coordinator.update(content, environment: EnvironmentValues())
            coordinator.scrollView.layoutSubtreeIfNeeded()
            let header = coordinator.table.rect(ofRow: 0)
            let song = coordinator.table.rect(ofRow: 1)
            #expect(song.minY == header.maxY)
            #expect(song.height == 53)
            heights.append(header.height)
        }
        #expect(heights[1] > heights[0])
        #expect(heights[2] == heights[0])
    }

    @Test func sortingRefreshesAnAlreadyMountedRowOutsideThePreparationBounds() throws {
        let coordinator = TrackTable.Coordinator()
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        let ids = Array(1...200)
        let table = coordinator.table
        let original = fixture(count: 200)
        coordinator.update(original, environment: EnvironmentValues())
        // AppKit makes this distant row available without scrolling the viewport.
        let row = 150
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TrackTableCellView)
        #expect(cell.presentation?.track.id == row - 1)
        #expect(!table.preparationBounds.intersects(table.rect(ofRow: row)))
        let reordered = TrackTable(source: nativeTableTestSource(Array(ids.reversed())),
                                   header: original.header, footer: original.footer,
                                   headerHeight: original.headerHeight, footerHeight: original.footerHeight)
        coordinator.update(reordered, environment: EnvironmentValues())
        #expect(cell.presentation?.track.id == reordered.source.list.tracks[row - 1].id)
        #expect(table.view(atColumn: 0, row: row, makeIfNecessary: false) === cell)
    }

    @Test func compactLabelsShowWholeShortNamesAndBadgesAfterReuse() throws {
        let json = #"[{"id":31,"name":"很长很长的歌曲标题","ar":[{"id":2,"name":"之前的歌手"}]},{"id":32,"name":"摆渡","ar":[{"id":3,"name":"少司命"}],"fee":1,"tns":["别名"]}]"#
        let tracks = try JSONDecoder().decode([Track].self, from: Data(json.utf8))
        let list = TrackListView(tracks: tracks, style: .playlistCompact, trailingText: { _ in "99 次" })
        let source = NativeTrackSource(list: list, account: .shared, environment: EnvironmentValues())
        let cell = TrackTableCellView()
        for (index, width) in [(0, 250), (1, 790)] {
            cell.frame = .init(x: 0, y: 0, width: width, height: 41)
            cell.bind(source.presentation(at: index), at: index)
            cell.layoutSubtreeIfNeeded()
        }
        for text in ["摆渡", "少司命", "VIP", "(别名)", "99 次"] {
            let label = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == text })
            let appKitCell = try #require(label.cell)
            #expect(!label.isHidden)
            // AppKit requests an expansion tooltip exactly when the rendered text is clipped.
            #expect(appKitCell.expansionFrame(withFrame: label.bounds, in: label).isEmpty)
        }
    }

    @Test func nativeTextKeepsItsGlyphBitmapWhenOnlyTheViewportMoves() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 40),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let label = NativeTrackTextField(frame: CGRect(x: 0, y: 0, width: 240, height: 17))
        window.contentView?.addSubview(label)
        label.font = .systemFont(ofSize: 13)
        label.stringValue = "摆渡 ／ 少司命"
        label.textColor = .labelColor
        label.appearance = NSAppearance(named: .aqua)
        let glyphs = try #require(label.layer?.sublayers?.first)
        label.layer?.setNeedsDisplay()
        label.layer?.displayIfNeeded()
        let first = try #require(glyphs.contents as AnyObject?)
        #expect(glyphs.frame.width == label.naturalTextWidth)
        #expect(glyphs.frame.width < label.bounds.width)
        label.setFrameOrigin(.init(x: 0, y: 0.37))
        label.layer?.setNeedsDisplay()
        label.layer?.displayIfNeeded()
        #expect(glyphs.contents as AnyObject? === first)
        #expect(label.accessibilityValue() == label.stringValue)
        label.frame.size.width = 25
        label.layer?.setNeedsDisplay()
        label.layer?.displayIfNeeded()
        #expect(glyphs.frame.width == 25)
        #expect(glyphs.contents as AnyObject? !== first)
        let truncated = try #require(glyphs.contents as AnyObject?)
        label.appearance = NSAppearance(named: .darkAqua)
        label.layer?.setNeedsDisplay()
        label.layer?.displayIfNeeded()
        #expect(glyphs.contents as AnyObject? !== truncated)
        label.releaseTextPixels()
        #expect(glyphs.contents == nil)
    }

    @Test func reusingANativeCellCancelsItsOldCoverAndPreservesItsControls() throws {
        let source = nativeTableTestSource([1, 2], withArtwork: true)
        let cell = TrackTableCellView()
        cell.frame = NSRect(x: 0, y: 0, width: 900, height: 53)
        cell.bind(source.presentation(at: 0), at: 0)
        let controls = cell.subviews.map(ObjectIdentifier.init)
        let first = try #require(cell.artwork.loadTask)
        cell.isHovered = true
        cell.prepareForReuse()
        #expect(first.isCancelled)
        #expect(cell.artwork.representedURL == nil)
        #expect(!cell.isHovered)
        cell.bind(source.presentation(at: 1), at: 1)
        #expect(cell.presentation?.track.id == 2)
        #expect(cell.artwork.representedURL == source.list.tracks[1].album.picUrl?.resizedImageURL(96))
        #expect(cell.subviews.map(ObjectIdentifier.init) == controls)
        cell.prepareForReuse()
    }

    @Test(arguments: [true, false])
    func hidingReleasesRowContentWithoutLosingListState(windowHidden: Bool) throws {
        let visibility = MainWindowVisibility()
        let coordinator = TrackTable.Coordinator(visibility: visibility)
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let content = fixture(count: 1_200)
        let table = coordinator.table
        coordinator.update(content, environment: EnvironmentValues())
        table.selectRowIndexes(IndexSet(integer: 1_100), byExtendingSelection: false)
        table.scrollRowToVisible(1_100)
        table.layoutSubtreeIfNeeded()
        let cell = try #require(table.view(atColumn: 0, row: 1_100, makeIfNecessary: true) as? TrackTableCellView)
        let offset = coordinator.scrollView.contentView.bounds.origin
        let row = table.rect(ofRow: 1_100)
        if windowHidden { visibility.update(isVisible: false, isOnScreen: false) }
        else { visibility.setBrowsingVisible(false) }
        #expect(cell.presentation == nil)
        coordinator.update(content, environment: EnvironmentValues())
        cell.layout()
        #expect(cell.presentation == nil)
        #expect(!coordinator.moveSelection(forward: true))
        #expect(!coordinator.activateSelection())
        #expect(!coordinator.focusSearch())
        visibility.update(isVisible: true, isOnScreen: true)
        if !windowHidden { #expect(cell.presentation == nil) }
        visibility.setBrowsingVisible(true)
        coordinator.update(content, environment: EnvironmentValues())
        #expect(cell.presentation?.track.id == 1_099)
        #expect(table.selectedRow == 1_100)
        #expect(coordinator.scrollView.contentView.bounds.origin == offset)
        #expect(table.rect(ofRow: 1_100) == row)
    }

    @Test func navigationDetachesAndRestoresTheVisibleSongs() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 350),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let coordinator = TrackTable.Coordinator(visibility: MainWindowVisibility())
        window.contentView = coordinator.scrollView
        coordinator.update(fixture(count: 20), environment: EnvironmentValues())
        let table = coordinator.table
        table.scrollRowToVisible(5)
        table.layoutSubtreeIfNeeded()
        let cell = try #require(table.view(atColumn: 0, row: 5, makeIfNecessary: true) as? TrackTableCellView)
        #expect(cell.presentation?.track.id == 4)
        window.contentView = NSView()
        #expect(cell.presentation == nil)
        #expect(!coordinator.moveSelection(forward: true))
        window.contentView = coordinator.scrollView
        table.layoutSubtreeIfNeeded()
        let restored = try #require(table.view(atColumn: 0, row: 5, makeIfNecessary: true) as? TrackTableCellView)
        #expect(restored.presentation?.track.id == 4)
    }

    @Test func responsiveScrollingKeepsOverdrawNearTheViewport() {
        let coordinator = TrackTable.Coordinator(visibility: MainWindowVisibility())
        coordinator.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        coordinator.update(fixture(count: 1_200), environment: EnvironmentValues())
        let table = coordinator.table
        for index in [1, 600, 1_200] {
            table.scrollRowToVisible(index)
            table.layoutSubtreeIfNeeded()
            table.prepareContent(in: table.bounds)
            // At the last row AppKit rounds its prepared height while the clip view
            // may settle on a fractional backing coordinate.
            let pixel = table.convertFromBacking(NSSize(width: 1, height: 1)).height
            #expect(table.preparedContentRect.insetBy(dx: 0, dy: -pixel).contains(table.visibleRect))
            #expect(table.preparedContentRect.height <= table.visibleRect.height * 2)
            #expect(table.numberOfRows == 1_202)
        }
    }

    private final class HeaderGeometryView: NSView {
        var key = ""
    }

    private struct HeaderGeometryProbe: NSViewRepresentable {
        let key: String
        func makeNSView(context: Context) -> HeaderGeometryView { HeaderGeometryView() }
        func updateNSView(_ view: HeaderGeometryView, context: Context) { view.key = key }
    }

    private func fixture(count: Int) -> TrackTable {
        TrackTable(source: nativeTableTestSource(Array(0..<count)), header: AnyView(Text("Playlist").frame(height: 246)),
                   footer: AnyView(Color.clear), headerHeight: 246, footerHeight: 100)
    }
}

@MainActor
func nativeTableTestSource(_ ids: [Int], selection: Binding<Set<Int>>? = nil,
                           withArtwork: Bool = false) -> NativeTrackSource {
    let rows = ids.map { id in
        let album = withArtwork ? #", "al":{"picUrl":"file:///nonexistent/\#(id).jpg"}"# : ""
        return #"{"id":\#(id),"name":"Song \#(id)"\#(album)}"#
    }
    let data = Data(("[" + rows.joined(separator: ",") + "]").utf8)
    let tracks = try! JSONDecoder().decode([Track].self, from: data)
    return NativeTrackSource(list: TrackListView(tracks: tracks, selection: selection),
                             account: .shared, environment: EnvironmentValues())
}
