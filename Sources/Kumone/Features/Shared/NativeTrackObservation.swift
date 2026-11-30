import Combine
import Foundation

/// Watches the playback cursor and the realized songs only. Coalescing on the
/// next main turn also lets @Published finish committing its new property value.
@MainActor
final class NativeTrackObservation {
    enum Layout { case table, grid }

    private let layout: Layout
    private let onChange: (Set<Int>) -> Void
    private var global: Set<AnyCancellable> = []
    private var tracked: [Int: DownloadObservation] = [:]
    private var observedIDs: Set<Int> = []
    private var pending: Set<Int> = []
    private var scheduled = false

    private struct DownloadObservation {
        let state: TrackDownloadState
        let value: AnyCancellable
        let progress: AnyCancellable?
    }

    init(layout: Layout = .table, onChange: @escaping (Set<Int>) -> Void) {
        self.layout = layout
        self.onChange = onChange
    }

    func setTrackIDs(_ ids: Set<Int>) {
        guard ids != observedIDs else { return }
        for id in observedIDs.subtracting(ids) {
            tracked.removeValue(forKey: id)
            DownloadManager.shared.releaseUnusedTrackState(for: id)
        }
        for id in ids.subtracting(observedIDs) {
            let state = DownloadManager.shared.trackState(for: id)
            // @Published sends before assignment. A card only redraws when offline playability changes.
            let value = state.$value.dropFirst().sink { [weak self, weak state] next in
                guard let self, let state else { return }
                if self.layout == .table || next.isOffline != state.value.isOffline || next.needsNetwork != state.value.needsNetwork {
                    self.invalidate(id)
                }
            }
            let progress = layout == .table
                ? state.progress.$fraction.dropFirst().sink { [weak self] _ in self?.invalidate(id) }
                : nil
            tracked[id] = DownloadObservation(state: state, value: value, progress: progress)
        }
        observedIDs = ids
        if ids.isEmpty {
            global.removeAll()
            pending.removeAll()
        } else if global.isEmpty {
            observeGlobalChanges()
        }
    }

    private func observeGlobalChanges() {
        let player = PlayerService.shared
        player.$currentTrack.dropFirst().sink { [weak self] next in
            let oldID = player.currentTrack?.id
            guard oldID != next?.id else { return }
            if let oldID { self?.invalidate(oldID) }
            if let newID = next?.id { self?.invalidate(newID) }
        }.store(in: &global)
        player.$isPlaying.dropFirst().sink { [weak self] _ in
            if let id = player.currentTrack?.id { self?.invalidate(id) }
        }.store(in: &global)
        guard layout == .table else { return }
        let account = AccountStore.shared
        account.$likedTrackIDs.dropFirst().sink { [weak self] next in
            guard let self else { return }
            for id in self.tracked.keys where account.isLiked(id) != next.contains(id) { self.invalidate(id) }
        }.store(in: &global)
    }

    private func invalidate(_ id: Int) {
        guard tracked[id] != nil else { return }
        pending.insert(id)
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            let changed = self.pending.filter { self.tracked[$0] != nil }
            self.pending.removeAll(keepingCapacity: true)
            if !changed.isEmpty { self.onChange(changed) }
        }
    }
}
