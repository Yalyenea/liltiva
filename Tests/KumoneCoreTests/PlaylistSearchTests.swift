import Foundation
import Testing
@testable import KumoneCore

@Suite("Playlist Search")
@MainActor
struct PlaylistSearchTests {
    @Test func searchesAllLoadedTracksInPlaylistOrder() throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = try (1...2_500).map { try track(id: $0, name: "Ordinary") }
        model.tracks[499] = try track(id: 500, name: "夜曲")
        model.tracks[2_499] = try track(id: 2_500, name: "夜曲 (Live)")

        model.filter = "夜曲"
        #expect(model.filteredTracks.map(\.id) == [500, 2_500])
        #expect(model.tracks.count == 2_500)

        model.filter = "不存在的歌曲"
        #expect(model.filteredTracks.isEmpty)

        model.filter = " \n "
        #expect(model.filteredTracks.map(\.id) == model.tracks.map(\.id))
    }

    @Test(arguments: ["\n 夜曲 \n", "周杰伦", "NOVEMBER", "cafe"])
    func searchesSongArtistAndAlbum(query: String) throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = [
            try track(id: 1, name: "夜曲", artist: "周杰伦", album: "November Café"),
            try track(id: 2, name: "Other", artist: "Other", album: "Other"),
        ]

        model.filter = query
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test func updatesResultsAsMoreTracksArriveOrAreRemoved() async throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = [try track(id: 1, name: "Other")]
        model.filter = "夜曲"
        #expect(model.filteredTracks.isEmpty)

        let matching = try track(id: 2, name: "夜曲")
        model.tracks.append(matching)
        #expect(model.filteredTracks.map(\.id) == [2])

        await model.remove(matching)
        #expect(model.filteredTracks.isEmpty)

        model.filter = ""
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    @Test func offlineAvailabilityCombinesWithSearchAndSort() async throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = [
            try track(id: 1, name: "Song 10"),
            try track(id: 2, name: "Song 2"),
            try track(id: 3, name: "Other"),
            try track(id: 4, name: "Song 1"),
        ]
        model.sortOrder = .songName
        await model.waitForOrdering()
        model.filter = "song"

        #expect(model.filteredTracks(availableIDs: [1, 2, 3]).map(\.id) == [2, 1])
        #expect(model.filteredTracks(availableIDs: [3]).isEmpty)
        #expect(model.filteredTracks(availableIDs: nil).map(\.id) == [4, 2, 1])

        model.filter = ""
        #expect(model.filteredTracks(availableIDs: [1, 2, 3]).map(\.id) == [3, 2, 1])
        #expect(model.filteredTracks(availableIDs: []).isEmpty)
    }

    @Test(arguments: [
        (PlaylistTrackSort.addedNewestFirst, [30, 10, 20]),
        (.addedOldestFirst, [20, 10, 30]),
        (.songName, [10, 20, 30]),
        (.albumName, [30, 20, 10]),
        (.artistName, [10, 20, 30]),
    ])
    func sortsStablyWithoutChangingCanonicalOrder(order: PlaylistTrackSort, expected: [Int]) async throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = [
            try track(id: 30, name: "Song 10", artist: "B", album: "A"),
            try track(id: 10, name: "Song 2", artist: "A", album: "B"),
            try track(id: 20, name: "Song 2", artist: "A", album: "A"),
        ]

        model.sortOrder = order
        if order != .addedNewestFirst {
            #expect(model.isOrdering && model.filteredTracks.isEmpty)
        }
        await model.waitForOrdering()
        #expect(!model.isOrdering)
        #expect(model.filteredTracks.map(\.id) == expected)
        #expect(model.tracks.map(\.id) == [30, 10, 20])
    }

    @Test func remembersSortIndependentlyForEachPlaylist() throws {
        let suite = "PlaylistSortTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PlaylistContent(playlistID: 1, sortDefaults: defaults, snapshots: nil)
        let second = PlaylistContent(playlistID: 2, sortDefaults: defaults, snapshots: nil)

        first.sortOrder = .albumName
        second.sortOrder = .artistName
        let reopened = try #require(UserDefaults(suiteName: suite))
        let reopenedFirst = PlaylistContent(playlistID: 1, sortDefaults: reopened, snapshots: nil)
        #expect(reopenedFirst.sortOrder == .albumName)

        reopenedFirst.sortOrder = .addedNewestFirst
        #expect(PlaylistContent(playlistID: 1, sortDefaults: defaults, snapshots: nil).sortOrder == .addedNewestFirst)
        #expect(PlaylistContent(playlistID: 2, sortDefaults: defaults, snapshots: nil).sortOrder == .artistName)
    }

    @Test func keepsSortOrderWhileSearchingLoadingAndClearing() async throws {
        let model = PlaylistContent(playlistID: 1)
        model.tracks = [try track(id: 1, name: "Song 10")]
        model.sortOrder = .songName
        await model.waitForOrdering()
        model.filter = "song"

        let earlier = try track(id: 2, name: "Song 2")
        model.tracks.append(earlier)
        await model.waitForOrdering()
        #expect(model.filteredTracks.map(\.id) == [2, 1])

        model.filter = "10"
        #expect(model.filteredTracks.map(\.id) == [1])

        model.filter = ""
        #expect(model.filteredTracks.map(\.id) == [2, 1])

        await model.remove(earlier)
        await model.waitForOrdering()
        #expect(model.filteredTracks.map(\.id) == [1])
    }

    private func track(id: Int, name: String, artist: String = "Artist", album: String = "Album") throws -> Track {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "name": name,
            "ar": [["id": 1, "name": artist]],
            "al": ["id": 1, "name": album], "dt": 1,
        ])
        return try JSONDecoder().decode(Track.self, from: data)
    }
}
