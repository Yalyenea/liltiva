import Foundation

enum PlaylistTrackSort: String, CaseIterable {
    // Raw values are stored locally; display labels vary by playlist type.
    case addedNewestFirst, addedOldestFirst, songName, albumName, artistName

    func sorted(_ tracks: [Track]) -> [Track] {
        // The liked playlist is supplied in newest-addition order. Preserve
        // that order or reverse it; song IDs are unrelated to addition time.
        let name: (Track) -> String
        switch self {
        case .addedNewestFirst: return tracks
        case .addedOldestFirst: return Array(tracks.reversed())
        case .songName: name = { $0.name }
        case .albumName: name = { $0.album.name }
        case .artistName: name = { $0.artistNames }
        }
        let entries = tracks.enumerated().map { (index: $0.offset, track: $0.element, name: name($0.element)) }
        return entries.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.index < $1.index : comparison == .orderedAscending
        }.map(\.track)
    }
}
