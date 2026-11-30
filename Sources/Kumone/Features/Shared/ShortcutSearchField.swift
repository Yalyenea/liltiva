import AppKit
import SwiftUI

extension Notification.Name {
    static let focusLibrarySearch = Notification.Name("Liltiva.focusLibrarySearch")
}

extension NSView {
    func descendant<T>(of type: T.Type, matching predicate: (T) -> Bool = { _ in true }) -> T? {
        if let match = self as? T, predicate(match) { return match }
        for child in subviews.reversed() {
            if let match = child.descendant(of: type, matching: predicate) { return match }
        }
        return nil
    }
}

@MainActor
protocol PlaylistShortcutTarget: NSView {
    var isPresented: Bool { get }
    func performPlaylistShortcut(_ action: ShortcutAction, byRow: Bool) -> Bool
}

extension PlaylistShortcutTarget {
    func acceptsPlaylistShortcut(_ action: ShortcutAction, responder: NSResponder?) -> Bool {
        if responder === self { return true }
        if action == .playSelectedRow { return false }
        if let editor = responder as? NSTextView {
            guard let field = editor.delegate as? ShortcutSearchField.Field else { return false }
            return field.isPlaylistSearch && field.selectionResponder === self && field.currentEditor() === editor
        }
        if action == .searchPlaylist { return true }
        if let control = responder as? NSControl {
            guard let field = control as? ShortcutSearchField.Field else { return false }
            return field.isPlaylistSearch && field.selectionResponder === self
        }
        // A window or its hosting container can own focus before the first row
        // is selected. A sibling view (for example the sidebar) owns its own keys.
        if let view = responder as? NSView { return isDescendant(of: view) }
        return responder == nil || responder === window
    }
}

/// Native field editing gives both hosting trees the same focus, selection and
/// Escape behavior, including the playlist header when it has scrolled away.
struct ShortcutSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var isPlaylistSearch = false
    var focusRequest = 0
    var onSubmit: () -> Void = {}
    var onExit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.font = .systemFont(ofSize: 12.5)
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.content = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        field.isPlaylistSearch = isPlaylistSearch
        field.isEnabled = context.environment.isEnabled
        field.setAccessibilityLabel(isPlaylistSearch ? placeholder : String(localized: "全局搜索"))
        field.setAccessibilityIdentifier(isPlaylistSearch ? "playlist-search" : "library-search")
        field.exit = { [weak field] in
            guard let field else { return }
            if isPlaylistSearch { text = "" }
            onExit()
            field.window?.makeFirstResponder(isPlaylistSearch ? field.selectionResponder : nil)
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak field] in field?.focusAndSelect() }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var content: ShortcutSearchField
        var lastFocusRequest = 0
        init(_ content: ShortcutSearchField) { self.content = content }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? Field else { return }
            content.text = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            let field = notification.object as? Field
            (field?.currentEditor() as? NSTextView)?.drawsBackground = false
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let field = control as? Field else { return false }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                field.exit?()
                return true
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if content.isPlaylistSearch { field.selectResult() }
                else { content.onSubmit() }
                return true
            }
            if selector == #selector(NSResponder.moveDown(_:)), content.isPlaylistSearch {
                field.selectResult()
                return true
            }
            return false
        }
    }

    final class Field: NSTextField {
        var isPlaylistSearch = false
        var exit: (() -> Void)?
        var grid: PlaylistSongCollectionView? { enclosing(PlaylistSongCollectionView.self) }

        var selectionResponder: NSResponder? {
            if let grid { return grid }
            return enclosingTable
        }

        func selectResult() {
            if let grid { _ = grid.perform?(.selectNextRow, false) }
            else { _ = enclosingTable?.moveSelection?(true) }
        }

        var enclosingTable: TrackTable.SongTable? { enclosing(TrackTable.SongTable.self) }

        private func enclosing<T: NSView>(_ type: T.Type) -> T? {
            var ancestor = superview
            while let view = ancestor {
                if let match = view as? T { return match }
                ancestor = view.superview
            }
            return nil
        }

        func focusAndSelect() {
            guard let window else { return }
            window.makeFirstResponder(self)
            currentEditor()?.selectAll(nil)
        }
    }
}
