import Combine
import Foundation

@MainActor
final class PlaylistContent: ObservableObject {
    let playlistID: Int
    @Published var detail: PlaylistDetail? {
        didSet { completeMembership = nil }
    }
    private var songList: [Track] = []
    var tracks: [Track] {
        get { songList }
        set { publishTracks(newValue) }
    }

    private func publishTracks(_ value: [Track], keepingVisibleOrder: Bool = false) {
        objectWillChange.send()
        songList = value
        completeMembership = nil
        updateOrdering(keepingVisibleOrder: keepingVisibleOrder)
    }

    @Published var sortOrder: PlaylistTrackSort = .addedNewestFirst {
        didSet {
            if oldValue != sortOrder { updateOrdering() }
            if sortOrder == .addedNewestFirst {
                sortDefaults?.removeObject(forKey: sortPreferenceKey)
            } else {
                sortDefaults?.set(sortOrder.rawValue, forKey: sortPreferenceKey)
            }
        }
    }
    // Default order reads the canonical array directly so appending a page
    // doesn't copy it just because a second property retains the same buffer.
    private var orderedTracks: [Track]?
    private var orderingTask: Task<Void, Never>?
    var isOrdering: Bool { orderingTask != nil }

    private func updateOrdering(keepingVisibleOrder: Bool = false) {
        orderingTask?.cancel()
        orderingTask = nil
        lastFilterResult = nil
        if !keepingVisibleOrder || sortOrder == .addedNewestFirst || tracks.isEmpty { orderedTracks = nil }
        guard sortOrder != .addedNewestFirst, !tracks.isEmpty else { return }
        orderingTask = Task { [weak self, sortOrder, tracks] in
            guard let result = try? await sortOrder.sortedInBackground(tracks), !Task.isCancelled else { return }
            self?.objectWillChange.send()
            self?.orderedTracks = result
            self?.lastFilterResult = nil
            self?.orderingTask = nil
        }
    }

    deinit { orderingTask?.cancel() }

    func waitForOrdering() async { await orderingTask?.value }

    private var completeMembership: Bool?
    // Keep just the current projection. Header and layout updates can reuse it
    // until the track order, search text, or offline membership changes.
    private var lastFilterResult: (availableIDs: Set<Int>?, tracks: [Track])?
    @Published private(set) var privileges: [Int: TrackPrivilege] = [:]
    @Published var isLoading = true
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var filter = "" {
        didSet { if oldValue != filter { lastFilterResult = nil } }
    }
    private(set) var loadedScope: String?
    private var recommendationReplacements: [Int: Track] = [:]
    private var removedTrackIDs: Set<Int> = []
    private var membershipRevision = 0
    private var loadGeneration = 0
    private let detailLoader: (Int) async throws -> NeteaseAPI.PlaylistDetailResponse
    private let tracksLoader: ([Int]) async throws -> NeteaseAPI.SongDetailResponse
    private let snapshots: PlaylistSnapshotStore?
    private let accountScope: @MainActor () -> String?
    private let sortDefaults: UserDefaults?
    private var sortPreferenceKey: String { "playlist.sort.\(playlistID)" }

    init(playlistID: Int,
         sortDefaults: UserDefaults? = nil,
         snapshots: PlaylistSnapshotStore? = .shared,
         accountScope: @escaping @MainActor () -> String? = { AccountStore.shared.offlineScope },
         detailLoader: @escaping (Int) async throws -> NeteaseAPI.PlaylistDetailResponse = { try await NeteaseAPI.playlistDetail(id: $0) },
         tracksLoader: @escaping ([Int]) async throws -> NeteaseAPI.SongDetailResponse = { try await NeteaseAPI.songDetails(ids: $0) }) {
        self.playlistID = playlistID
        self.detailLoader = detailLoader
        self.tracksLoader = tracksLoader
        self.snapshots = snapshots
        self.accountScope = accountScope
        self.sortDefaults = sortDefaults
        if let value = sortDefaults?.string(forKey: sortPreferenceKey),
           let savedOrder = PlaylistTrackSort(rawValue: value) {
            sortOrder = savedOrder
        }
    }

    var canDownloadAll: Bool {
        guard let detail, !isLoading, !isLoadingMore, !tracks.isEmpty else { return false }
        if let completeMembership { return completeMembership }
        let complete = detail.hasCompleteMembership(for: tracks)
        completeMembership = complete
        return complete
    }

    var filteredTracks: [Track] {
        filteredTracks(availableIDs: nil)
    }

    func filteredTracks(availableIDs: Set<Int>?) -> [Track] {
        if let lastFilterResult, lastFilterResult.availableIDs == availableIDs { return lastFilterResult.tracks }
        let orderedTracks = sortOrder == .addedNewestFirst ? tracks : (orderedTracks ?? [])
        let search = PlaylistTrackSearch(filter)
        guard availableIDs != nil || !search.isEmpty else {
            lastFilterResult = nil
            return orderedTracks
        }
        let result = orderedTracks.filter { track in
            if let availableIDs, !availableIDs.contains(track.id) { return false }
            return search.matches(track)
        }
        lastFilterResult = (availableIDs, result)
        return result
    }

    func load(allowNetwork: Bool = true, summary: PlaylistSummary? = nil, background: Bool = false) async {
        loadGeneration += 1
        let generation = loadGeneration
        let scope = accountScope()
        if loadedScope != scope {
            detail = nil
            tracks = []
            if !privileges.isEmpty { privileges = [:] }
            recommendationReplacements = [:]
            loadedScope = scope
        }
        removedTrackIDs = []
        isLoading = tracks.isEmpty
        isLoadingMore = false
        errorMessage = nil
        defer { if generation == loadGeneration { isLoading = false; isLoadingMore = false } }
        // Without an account scope (the profile is still loading, or failed to)
        // there is no snapshot to read or write; the network still answers.
        if let scope, let snapshots,
           let saved = await snapshots.load(id: playlistID, scope: scope, cacheResult: !background) {
            guard valid(generation, scope: scope) else { return }
            var saved = applyingRecommendations(to: saved)
            if !removedTrackIDs.isEmpty { saved.remove(removedTrackIDs) }
            display(saved, keepingVisibleOrder: true)
            isLoading = false
            if background {
                // Library sync validates every playlist, including large,
                // already-fresh snapshots whose membership must be scanned.
                let needsRefresh = await Task.detached(priority: .utility) { [saved] in
                    saved.needsBackgroundRefresh(summary: summary)
                }.value
                if !needsRefresh { return }
            }
        }
        guard valid(generation, scope: scope) else { return }
        if detail == nil, let summary { detail = PlaylistDetail(summary: summary) }
        guard allowNetwork else { return }
        var token: UUID?
        if let scope, let snapshots {
            token = await snapshots.beginRefresh(id: playlistID, scope: scope, background: background)
            if token == nil { return }
        }
        await refresh(generation: generation, scope: scope, token: token, background: background)
        if let snapshots, let scope, let token {
            await snapshots.finishRefresh(id: playlistID, scope: scope, token: token)
        }
    }

    private func refresh(generation: Int, scope: String?, token: UUID?, background: Bool) async {
        do {
            let response = try await detailLoader(playlistID)
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            var loaded = response.playlist
            if loaded.trackIds.isEmpty, !loaded.tracks.isEmpty {
                loaded.trackIds = loaded.tracks.map { TrackIDRef(id: $0.id) }
            }
            // A truncated membership response cannot remove the tail of a saved list.
            if loaded.trackIds.count < loaded.trackCount, !tracks.isEmpty {
                errorMessage = String(localized: "歌单数据不完整，请重试")
                return
            }
            let pages = PlaylistPages(.init(detail: loaded, privileges: [:]))
            var revision = membershipRevision
            var initial = await pages.prepare(retaining: tracks, privileges: privileges, incoming: response.privileges,
                                              removed: removedTrackIDs, replacements: recommendationReplacements)
            guard valid(generation, scope: scope) else { return }
            while revision != membershipRevision {
                revision = membershipRevision
                initial = await pages.applyEdits(removed: removedTrackIDs, replacements: recommendationReplacements)
                guard valid(generation, scope: scope) else { return }
            }
            display(initial, keepingVisibleOrder: true)
            isLoading = false
            try await loadRemainingTracks(pages, initial: initial, revision: revision, generation: generation, scope: scope,
                                          token: token, background: background)
        } catch {
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            errorMessage = error is OfflineAudioError
                ? String(localized: "无法加载歌单，请重试") : error.localizedDescription
        }
    }

    private func display(_ snapshot: PlaylistSnapshot, keepingVisibleOrder: Bool = false) {
        detail = snapshot.detail
        publishTracks(snapshot.detail.tracks, keepingVisibleOrder: keepingVisibleOrder)
        if privileges != snapshot.privileges { privileges = snapshot.privileges }
    }

    private func loadRemainingTracks(_ pages: PlaylistPages, initial: PlaylistSnapshot, revision: Int, generation: Int, scope: String?,
                                     token: UUID?, background: Bool) async throws {
        var revision = revision
        var dirty = false
        var accepted = 0
        var presented = 0
        var checkpoint = 1

        // Each checkpoint contains all accepted pages. While the store writes
        // one, only the newest waiting value needs to be retained.
        let (checkpoints, submission) = AsyncStream<PlaylistSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let writer = Task { [snapshots] in
            guard let snapshots, let scope, let token else { submission.finish(); return }
            for await value in checkpoints {
                try? await snapshots.save(value, scope: scope, token: token)
            }
        }
        submission.yield(initial)

        func project(persist: Bool) async {
            var value = await pages.checkpoint()
            if generation == loadGeneration, scope == accountScope() {
                var edited = false
                while revision != membershipRevision, generation == loadGeneration, scope == accountScope() {
                    revision = membershipRevision
                    value = await pages.applyEdits(removed: removedTrackIDs, replacements: recommendationReplacements)
                    edited = true
                }
                if generation == loadGeneration, scope == accountScope() {
                    if let detail { value.detail.subscribed = detail.subscribed }
                    if edited {
                        display(value)
                    } else if presented != accepted {
                        publishTracks(value.detail.tracks, keepingVisibleOrder: true)
                        if privileges != value.privileges { privileges = value.privileges }
                    }
                    presented = accepted
                }
            }
            if persist {
                dirty = false
                submission.yield(value)
            }
        }

        var fetchError: Error?
        do {
            while let ids = await pages.nextIDs() {
                guard await current(generation, scope: scope, token: token, background: background) else { break }
                if !isLoadingMore { isLoadingMore = true }
                let response: NeteaseAPI.SongDetailResponse
                if ids.isEmpty {
                    // A duplicate later in membership was fulfilled by an earlier page.
                    response = .init(songs: [], privileges: nil)
                } else {
                    response = try await tracksLoader(ids)
                }
                guard await current(generation, scope: scope, token: token, background: background) else { break }
                let readyToPresent = await pages.accept(response.songs, privileges: response.privileges, displayed: tracks.count)
                dirty = true
                accepted += 1
                if accepted == checkpoint {
                    await project(persist: true)
                    checkpoint *= 4
                } else if revision != membershipRevision || (!background && readyToPresent) {
                    await project(persist: false)
                }
            }
        } catch {
            fetchError = error
        }
        if dirty { await project(persist: true) }
        // This independent writer also drains when the page's task is cancelled.
        submission.finish()
        await writer.value
        if let fetchError { throw fetchError }
    }

    private func valid(_ generation: Int, scope: String?) -> Bool {
        generation == loadGeneration && !Task.isCancelled && scope == accountScope()
    }

    private func current(_ generation: Int, scope: String?, token: UUID?, background: Bool) async -> Bool {
        guard valid(generation, scope: scope) else { return false }
        // Each visible caller finishes its own list. The newest refresh alone
        // may save the shared snapshot; superseded background work can stop.
        if background, let snapshots, let scope, let token,
           !(await snapshots.isCurrent(id: playlistID, scope: scope, token: token)) { return false }
        return valid(generation, scope: scope)
    }

    func remove(_ track: Track) async {
        membershipRevision += 1
        removedTrackIDs.insert(track.id)
        tracks.removeAll { $0.id == track.id }
        detail?.removeTracks([track.id])
        privileges[track.id] = nil
        if let scope = loadedScope, scope == accountScope() {
            try? await snapshots?.remove(trackID: track.id, playlistID: playlistID, scope: scope)
        }
    }

    private func applyingRecommendations(to snapshot: PlaylistSnapshot) -> PlaylistSnapshot {
        var snapshot = snapshot
        for (id, replacement) in recommendationReplacements {
            snapshot.replaceRecommendation(id, with: replacement)
        }
        return snapshot
    }

    @discardableResult
    func replaceRecommendation(_ rejected: Track, with replacement: Track) -> Task<Void, Never>? {
        guard tracks.replaceRecommendation(rejected, with: replacement) else { return nil }
        membershipRevision += 1
        // A replacement occupies the same position in membership as in the
        // visible list, so subsequent pages and offline loads preserve it.
        for (id, previous) in recommendationReplacements where previous.id == rejected.id {
            recommendationReplacements[id] = replacement
        }
        recommendationReplacements[rejected.id] = replacement
        if var detail {
            detail.tracks = tracks
            let snapshot = applyingRecommendations(to: .init(detail: detail, privileges: privileges))
            self.detail = snapshot.detail
            if privileges != snapshot.privileges { privileges = snapshot.privileges }
        }
        guard let snapshots, let scope = loadedScope, scope == accountScope() else { return nil }
        return Task {
            guard scope == accountScope() else { return }
            try? await snapshots.replaceRecommendation(trackID: rejected.id, with: replacement,
                                                       playlistID: playlistID, scope: scope)
        }
    }
}

/// One loader owns the membership walk and accepted pages. Fetch order can
/// differ from playlist order, and a saved list can already contain the tail.
private actor PlaylistPages {
    private var snapshot: PlaylistSnapshot
    private var known: [Int: Track] = [:]
    private var initiallyLoaded: Set<Int> = []
    private var attempted: Set<Int> = []
    private var cursor = 0
    private var prefix: [Track] = []
    private var consumedInitial = 0
    private var pageEnd = 0

    init(_ snapshot: PlaylistSnapshot) { self.snapshot = snapshot }

    func prepare(retaining previous: [Track], privileges previousPrivileges: [Int: TrackPrivilege],
                 incoming: [TrackPrivilege]?, removed: Set<Int>, replacements: [Int: Track]) -> PlaylistSnapshot {
        snapshot.savedAt = .now
        for track in previous { known[track.id] = track }
        for track in snapshot.detail.tracks { known[track.id] = track }
        let members = Set(snapshot.detail.trackIds.lazy.map(\.id))
        snapshot.privileges = previousPrivileges.filter { members.contains($0.key) }
        for privilege in incoming ?? [] where members.contains(privilege.id) { snapshot.privileges[privilege.id] = privilege }
        return applyEdits(removed: removed, replacements: replacements)
    }

    // Rebuild offsets only for a real membership edit while a page is in flight.
    func applyEdits(removed: Set<Int>, replacements: [Int: Track]) -> PlaylistSnapshot {
        snapshot.detail.tracks = snapshot.detail.trackIds.compactMap { known[$0.id] }
        for (id, replacement) in replacements { snapshot.replaceRecommendation(id, with: replacement) }
        if !removed.isEmpty { snapshot.remove(removed) }
        if !removed.isEmpty || !replacements.isEmpty {
            known = Dictionary(snapshot.detail.tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        }
        initiallyLoaded = Set(known.keys)
        cursor = snapshot.detail.trackIds.firstIndex { known[$0.id] == nil } ?? snapshot.detail.trackIds.count
        prefix = cursor == snapshot.detail.tracks.count ? snapshot.detail.tracks : Array(snapshot.detail.tracks.prefix(cursor))
        consumedInitial = cursor
        return snapshot
    }

    func nextIDs() -> [Int]? {
        let members = snapshot.detail.trackIds
        guard cursor < members.count else { return nil }
        var ids: [Int] = []
        pageEnd = cursor
        while pageEnd < members.count, ids.count < 500 {
            let id = members[pageEnd].id
            if known[id] == nil, attempted.insert(id).inserted { ids.append(id) }
            pageEnd += 1
        }
        return ids
    }

    func accept(_ songs: [Track], privileges: [TrackPrivilege]?, displayed: Int) -> Bool {
        snapshot.savedAt = .now
        let span = snapshot.detail.trackIds[cursor..<pageEnd]
        let requested = Set(span.lazy.map(\.id))
        for song in songs where requested.contains(song.id) { known[song.id] = song }
        for ref in span {
            if let song = known[ref.id] { prefix.append(song) }
            if initiallyLoaded.contains(ref.id) { consumedInitial += 1 }
        }
        cursor = pageEnd
        for privilege in privileges ?? [] where requested.contains(privilege.id) {
            snapshot.privileges[privilege.id] = privilege
        }
        let count = prefix.count + snapshot.detail.tracks.count - consumedInitial
        // The native view holds its published array. Grow by a fraction of
        // that array before sharing the next buffer, bounding total COW work.
        return count - displayed >= max(500, displayed / 4)
    }

    func checkpoint() -> PlaylistSnapshot {
        var value = snapshot
        value.detail.tracks = prefix
        if consumedInitial < snapshot.detail.tracks.count {
            value.detail.tracks.append(contentsOf: snapshot.detail.tracks[consumedInitial...])
        }
        return value
    }
}
