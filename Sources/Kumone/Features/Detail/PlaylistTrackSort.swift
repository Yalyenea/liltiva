import Foundation

enum PlaylistTrackSort: String, CaseIterable {
    // Raw values are stored locally; display labels vary by playlist type.
    case addedNewestFirst, addedOldestFirst, songName, albumName, artistName

    func sorted(_ tracks: [Track]) -> [Track] {
        sorted(tracks, by: { $0 })
    }

    func sorted<Entry>(_ entries: [Entry], by track: (Entry) -> Track) -> [Entry] {
        sorted(entries, by: track, checking: {})
    }

    func sortedInBackground(_ tracks: [Track]) async throws -> [Track] {
        try await sortedInBackground(tracks, by: { $0 })
    }

    @concurrent func sortedInBackground<Entry: Sendable>(_ entries: [Entry],
                                                         by track: @Sendable (Entry) -> Track) async throws -> [Entry] {
        try Task.checkCancellation()
        return try sorted(entries, by: track, checking: { try Task.checkCancellation() })
    }

    private func sorted<Entry>(_ entries: [Entry], by track: (Entry) -> Track,
                               checking: () throws -> Void) rethrows -> [Entry] {
        // The liked playlist is supplied in newest-addition order. Preserve
        // that order or reverse it; song IDs are unrelated to addition time.
        let name: (Track) -> String
        switch self {
        case .addedNewestFirst: return entries
        case .addedOldestFirst: return Array(entries.reversed())
        case .songName: name = { $0.name }
        case .albumName: name = { $0.album.name }
        case .artistName: name = { $0.artistNames }
        }
        let named = entries.enumerated().map { (index: $0.offset, entry: $0.element, name: name(track($0.element))) }
        return try named.sorted {
            try checking()
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.index < $1.index : comparison == .orderedAscending
        }.map(\.entry)
    }
}

struct PlaylistTrackSearch {
    let query: String

    init(_ filter: String) {
        query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmpty: Bool { query.isEmpty }

    func filtered(_ tracks: [Track]) -> [Track] {
        filtered(tracks, by: { $0 })
    }

    func filtered<Entry>(_ entries: [Entry], by track: (Entry) -> Track) -> [Entry] {
        isEmpty ? entries : entries.filter { matches(track($0)) }
    }

    func matches(_ track: Track) -> Bool {
        isEmpty || matches(track.name) || matches(track.artistNames) || matches(track.album.name)
    }

    func matches(_ field: String?) -> Bool {
        field?.localizedStandardContains(query) == true
    }
}
