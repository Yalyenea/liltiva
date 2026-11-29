import Combine
import Foundation

@MainActor
final class PlaylistContent: ObservableObject {
    let playlistID: Int
    @Published var detail: PlaylistDetail? {
        didSet { completeMembership = nil }
    }
    @Published var tracks: [Track] = [] {
        didSet {
            completeMembership = nil
            orderedTracks = sortOrder.sorted(tracks)
        }
    }
    @Published var sortOrder: PlaylistTrackSort = .addedNewestFirst {
        didSet {
            orderedTracks = sortOrder.sorted(tracks)
            if sortOrder == .addedNewestFirst {
                sortDefaults?.removeObject(forKey: sortPreferenceKey)
            } else {
                sortDefaults?.set(sortOrder.rawValue, forKey: sortPreferenceKey)
            }
        }
    }
    private var orderedTracks: [Track] = [] {
        didSet { lastFilterResult = nil }
    }
    private var completeMembership: Bool?
    // Keep just the current projection. Header and layout updates can reuse it
    // until the track order, search text, or offline membership changes.
    private var lastFilterResult: (availableIDs: Set<Int>?, tracks: [Track])?
    @Published var privileges: [Int: TrackPrivilege] = [:]
    @Published var isLoading = true
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var filter = "" {
        didSet { if oldValue != filter { lastFilterResult = nil } }
    }
    private(set) var loadedScope: String?
    private var reducedRecommendationIDs: Set<Int> = []
    private var recommendationReplacements: [Int: Track] = [:]
    private var removedTrackIDs: Set<Int> = []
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
            privileges = [:]
            reducedRecommendationIDs = []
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
            let saved = applyingRecommendations(to: saved)
            detail = saved.detail
            tracks = saved.detail.tracks
            privileges = saved.privileges
            isLoading = false
            if background, !saved.needsBackgroundRefresh(summary: summary) { return }
        }
        guard valid(generation, scope: scope) else { return }
        if detail == nil, let summary { detail = PlaylistDetail(summary: summary) }
        guard allowNetwork else { return }
        var token: UUID?
        if let scope, let snapshots {
            token = await snapshots.beginRefresh(id: playlistID, scope: scope, background: background)
            if token == nil { return }
        }
        defer {
            if let snapshots, let scope, let token {
                Task { await snapshots.finishRefresh(id: playlistID, scope: scope, token: token) }
            }
        }
        do {
            let response = try await detailLoader(playlistID)
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            var loaded = response.playlist
            // Some responses include songs but omit membership IDs. Preserve
            // that order without treating a partial response as a complete list.
            if loaded.trackIds.isEmpty, !loaded.tracks.isEmpty {
                loaded.trackIds = loaded.tracks.map { TrackIDRef(id: $0.id) }
            }
            loaded = applyingRecommendations(to: .init(detail: loaded, privileges: [:])).detail
            // A truncated membership response cannot remove the tail of a saved list.
            if loaded.trackIds.count < loaded.trackCount, !tracks.isEmpty {
                errorMessage = String(localized: "歌单数据不完整，请重试")
                return
            }
            if !removedTrackIDs.isEmpty {
                loaded.tracks.removeAll { removedTrackIDs.contains($0.id) }
                loaded.trackIds.removeAll { removedTrackIDs.contains($0.id) }
                loaded.trackCount = loaded.trackIds.count
            }
            let known = Dictionary((tracks + loaded.tracks).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            loaded.tracks = loaded.trackIds.compactMap { known[$0.id] }
            detail = loaded
            tracks = loaded.tracks.filter { !reducedRecommendationIDs.contains($0.id) }
            let ids = Set(loaded.trackIds.map(\.id))
            merge(privileges: response.privileges, retaining: ids)
            isLoading = false
            await save(snapshotForPersistence(), scope: scope, token: token)
            try await loadRemainingTracks(generation: generation, scope: scope, token: token, background: background)
        } catch {
            guard await current(generation, scope: scope, token: token, background: background) else { return }
            errorMessage = error is OfflineAudioError
                ? String(localized: "无法加载歌单，请重试") : error.localizedDescription
        }
    }

    private func loadRemainingTracks(generation: Int, scope: String?, token: UUID?, background: Bool) async throws {
        guard let detail, tracks.count < detail.trackIds.count else { return }
        isLoadingMore = true
        let loadedIDs = Set(tracks.map(\.id))
        let remaining = detail.trackIds.map(\.id).filter { !loadedIDs.contains($0) && !reducedRecommendationIDs.contains($0) }
        let pageSize = 500
        var pending: PlaylistSnapshot?
        // Each checkpoint writes the whole snapshot. Space them out as the
        // snapshot grows, and flush the most recent accepted page when done.
        var checkpointPage = 1
        do {
            for (page, start) in stride(from: 0, to: remaining.count, by: pageSize).enumerated() {
                guard await current(generation, scope: scope, token: token, background: background) else { break }
                let end = min(start + pageSize, remaining.count)
                let response = try await tracksLoader(Array(remaining[start..<end]))
                guard await current(generation, scope: scope, token: token, background: background) else { break }
                let known = Dictionary((tracks + response.songs).map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                tracks = (self.detail?.trackIds ?? []).compactMap { known[$0.id] }
                    .filter { !reducedRecommendationIDs.contains($0.id) && !removedTrackIDs.contains($0.id) }
                merge(privileges: response.privileges)
                if token != nil { pending = snapshotForPersistence() }
                if page + 1 == checkpointPage {
                    await save(pending, scope: scope, token: token)
                    pending = nil
                    checkpointPage *= 4
                }
            }
        } catch {
            await save(pending, scope: scope, token: token)
            throw error
        }
        await save(pending, scope: scope, token: token)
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

    private func snapshotForPersistence() -> PlaylistSnapshot? {
        guard var detail else { return nil }
        detail.tracks = tracks
        return PlaylistSnapshot(detail: detail, privileges: privileges)
    }

    private func save(_ snapshot: PlaylistSnapshot?, scope: String?, token: UUID?) async {
        // The captured value belonged to this refresh when accepted. The
        // store's token also guards a final flush after cancellation.
        guard let snapshots, let scope, let token, let snapshot else { return }
        try? await snapshots.save(snapshot, scope: scope, token: token)
    }

    private func merge(privileges list: [TrackPrivilege]?, retaining ids: Set<Int>? = nil) {
        // Publish a complete response once. Mutating the @Published dictionary
        // per song notifies every observer and can copy a retained dictionary
        // for each of the 500 entries in a page.
        var merged = ids.map { ids in privileges.filter { ids.contains($0.key) } } ?? privileges
        for privilege in list ?? [] {
            merged[privilege.id] = privilege
        }
        if merged != privileges { privileges = merged }
    }

    func remove(_ track: Track) async {
        removedTrackIDs.insert(track.id)
        tracks.removeAll { $0.id == track.id }
        detail?.tracks.removeAll { $0.id == track.id }
        detail?.trackIds.removeAll { $0.id == track.id }
        detail?.trackCount = detail?.trackIds.count ?? 0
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
        // A replacement occupies the same position in membership as in the
        // visible list, so subsequent pages and offline loads preserve it.
        for (id, previous) in recommendationReplacements where previous.id == rejected.id {
            recommendationReplacements[id] = replacement
        }
        recommendationReplacements[rejected.id] = replacement
        reducedRecommendationIDs.insert(rejected.id)
        if var detail {
            detail.tracks = tracks
            let snapshot = applyingRecommendations(to: .init(detail: detail, privileges: privileges))
            self.detail = snapshot.detail
            privileges = snapshot.privileges
        }
        guard let snapshots, let scope = loadedScope, scope == accountScope() else { return nil }
        return Task {
            guard scope == accountScope() else { return }
            try? await snapshots.replaceRecommendation(trackID: rejected.id, with: replacement,
                                                       playlistID: playlistID, scope: scope)
        }
    }
}
