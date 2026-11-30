import Observation
import SwiftUI

/// Only explicitly retained downloads belong here; automatic caches stay private.
struct DownloadedMusicView: View {
    var collectionID: String?
    private let downloads = DownloadManager.shared
    @AppStorage("playlist.songLayout.downloaded") private var songLayout: PlaylistDisplayLayout = .list
    @AppStorage("playlist.sort.downloaded") private var sortOrder: PlaylistTrackSort = .addedNewestFirst
    @State private var filter = ""
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int> = []
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var removalScope: String?
    @State private var isRemoving = false
    @State private var display = DownloadedMusicDisplay()

    var body: some View {
        let library = downloads.library
        let collection = collectionID.flatMap { library.collection(id: $0) }
        let pageTitle = collection?.name ?? String(localized: "已下载")
        let content = library.content
        let source = DownloadedMusicDisplay.Source(revision: content.revision, scope: library.accountScope,
                                                    collectionID: collectionID, collection: collection)
        let request = DownloadedMusicDisplay.OrderRequest(source: source, sort: sortOrder)
        let isLoading = !library.isReady && library.errorMessage == nil
        let results = display.results(content, request: request, query: filter)
        let visible = isLoading ? [] : results.tracks
        let visibleIDs = isLoading ? [] : results.ids
        let trackList = TrackListView(tracks: visible, style: .playlistCompact, source: .none,
                                      selection: isSelecting ? $selectedIDs : nil, offlineOnly: true)
        PlaylistSongBrowser(layout: songLayout, trackList: trackList, hasSearchField: !isSelecting) { playAll in
            SongCollectionPageHeading(
                title: pageTitle,
                subtitle: isSelecting ? String(localized: "已选择 \(selectedIDs.count) 首")
                    : String(localized: "已下载 \(results.totalCount) 首"),
                systemImage: "arrow.down"
            ) {
                EmptyView()
            } actions: {
                if isSelecting {
                    // Keep the current search results while the search field is hidden.
                    selectionActions(ids: visibleIDs)
                } else {
                    PlaylistSongActions(playAll: playAll, layout: $songLayout, sortOrder: $sortOrder,
                                        filter: $filter, hasExtraAction: true) {
                        DownloadQueueButton(library: library)
                    } extra: {
                        selectionToggleButton(hasTracks: !visible.isEmpty)
                    }
                }
            }
            .songCollectionHeaderPadding()
        } footer: {
            VStack(alignment: .leading, spacing: 14) {
                if isLoading || results.isOrdering {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                } else if let error = library.errorMessage, results.totalCount == 0 {
                    EmptyStateView(icon: "exclamationmark.triangle", title: "无法读取下载", subtitle: LocalizedStringKey(error))
                        .frame(minHeight: 300)
                } else if results.totalCount == 0 {
                    EmptyStateView(icon: "arrow.down.circle", title: "还没有下载歌曲")
                        .frame(minHeight: 300)
                } else if visible.isEmpty {
                    EmptyStateView(icon: "magnifyingglass", title: "没有匹配的歌曲")
                        .frame(minHeight: 300)
                }
                PlayerClearanceSpacer()
            }
        }
        .disabled(isRemoving)
        // NavigationStack keeps its previous page behind this destination.
        // Give the music page a surface so transparent scroll content cannot
        // show the previous list through a saved-collection page.
        .background(Platform.windowBackgroundColor)
        .navigationTitle(pageTitle)
        .task { await downloads.start(); await downloads.refreshLibrary() }
        .task(id: request) { await display.prepareOrdering(request) }
        .onChange(of: results.isOrdering ? nil : visibleIDs) { _, ids in
            guard let ids else { return }
            selectedIDs.formIntersection(ids)
            if ids.isEmpty { isSelecting = false }
        }
        .onChange(of: source.scope) {
            filter = ""
            selectedIDs = []
            isSelecting = false
            confirmRemoval = false
            pendingRemoval = []
            removalScope = nil
        }
        .alert("移除所选的 \(pendingRemoval.count) 首下载？", isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeSelection() }
            Button("取消", role: .cancel) {}
        } message: { Text("歌曲仍会保留在歌单中。") }
    }

    private func selectionActions(ids: Set<Int>) -> some View {
        let candidates = selectedIDs.intersection(ids)
        let allSelected = !ids.isEmpty && candidates == ids
        return SongCollectionActionRow {
            Button(allSelected ? String(localized: "取消全选") : String(localized: "全选")) {
                selectedIDs = allSelected ? [] : ids
            }
            .buttonStyle(SongCollectionActionStyle(prominent: true, width: 128))
            .keyboardShortcut("a", modifiers: .command)
            .accessibilityIdentifier("select-all-downloads")
        } secondary: {
            Button(role: .destructive) {
                pendingRemoval = candidates
                removalScope = downloads.accountScope
                confirmRemoval = true
            } label: {
                Image(systemName: "trash").foregroundStyle(.red)
            }
            .buttonStyle(SongCollectionActionStyle(iconOnly: true))
            .disabled(candidates.isEmpty)
            .accessibilityLabel("移除下载")
            .help("移除下载")
            .accessibilityIdentifier("remove-selected-downloads")
        } tertiary: {
            selectionToggleButton(hasTracks: !ids.isEmpty)
        } search: {
            Color.clear
        }
    }

    private func removeSelection() {
        let ids = pendingRemoval, scope = removalScope
        guard !ids.isEmpty, downloads.accountScope == scope else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            guard downloads.accountScope == scope else { return }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            guard downloads.accountScope == scope else { return }
            selectedIDs.subtract(ids)
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(String(localized: "部分下载未能移除，请重试")) }
        }
    }

    private func selectionToggleButton(hasTracks: Bool) -> some View {
        Button {
            selectedIDs = []
            isSelecting.toggle()
        } label: {
            Image(systemName: isSelecting ? "checkmark" : "checkmark.circle")
        }
        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
        .disabled(!isSelecting && !hasTracks)
        .accessibilityLabel(isSelecting ? String(localized: "完成") : String(localized: "选择"))
        .help(isSelecting ? String(localized: "完成") : String(localized: "选择"))
        .accessibilityIdentifier("select-downloads")
    }
}

private struct DownloadQueueButton: View {
    let library: DownloadLibrary
    @Environment(\.openDestination) private var openDestination

    var body: some View {
        let pendingCount = library.pendingCount
        Button {
            openDestination(.downloadTasks)
        } label: {
            Image(systemName: "arrow.down.circle")
        }
        .buttonStyle(SongCollectionActionStyle(iconOnly: true))
        .accessibilityLabel("下载任务")
        .help(pendingCount > 0 ? String(localized: "下载任务") + " · \(pendingCount)" : String(localized: "下载任务"))
    }
}

/// The page reuses the order while the search changes and keeps the last result
/// through selection changes. Cache lifetime follows the individual page.
@MainActor @Observable
private final class DownloadedMusicDisplay {
    struct Source: Equatable {
        let revision: Int
        let scope: String?
        let collectionID: String?
        let collection: DownloadCollection?
    }

    struct OrderRequest: Equatable {
        let source: Source
        let sort: PlaylistTrackSort
    }

    struct Results {
        let tracks: [Track]
        let ids: Set<Int>
        let totalCount: Int
        var isOrdering = false
    }

    @ObservationIgnored private var source: (key: Source, tracks: [Track])?
    @ObservationIgnored private var result: (sort: PlaylistTrackSort, query: String, results: Results)?
    // Store indexes so each visited sort retains just its order, not another song list.
    private var ordering: (source: Source?, indices: [PlaylistTrackSort: [Int]]) = (nil, [:])

    func results(_ content: DownloadLibrary.Content, request: OrderRequest, query: String) -> Results {
        let tracks: [Track]
        if let source, source.key == request.source {
            tracks = source.tracks
        } else {
            let key = request.source
            tracks = key.collectionID == nil ? content.tracks : key.collection.map { content.songs(in: $0) } ?? []
            source = (key, tracks)
            result = nil
        }

        guard !tracks.isEmpty else { return Results(tracks: [], ids: [], totalCount: 0) }
        let search = PlaylistTrackSearch(query)
        if let result, result.sort == request.sort, result.query == search.query { return result.results }
        let visible: [Track]
        if request.sort == .addedNewestFirst {
            visible = search.filtered(tracks)
        } else {
            guard ordering.source == request.source, let indices = ordering.indices[request.sort] else {
                return Results(tracks: [], ids: [], totalCount: tracks.count, isOrdering: true)
            }
            visible = indices.compactMap { search.matches(tracks[$0]) ? tracks[$0] : nil }
        }
        let results = Results(tracks: visible, ids: Set(visible.lazy.map(\.id)), totalCount: tracks.count)
        result = (request.sort, search.query, results)
        return results
    }

    func prepareOrdering(_ request: OrderRequest) async {
        guard !Task.isCancelled, let source, source.key == request.source else { return }
        if ordering.source != request.source { ordering = (request.source, [:]) }
        guard request.sort != .addedNewestFirst, !source.tracks.isEmpty, ordering.indices[request.sort] == nil else { return }
        let tracks = source.tracks
        guard let indices = try? await request.sort.sortedInBackground(Array(tracks.indices), by: { tracks[$0] }),
              !Task.isCancelled, self.source?.key == request.source, ordering.source == request.source else { return }
        ordering.indices[request.sort] = indices
    }
}

/// Secondary download controls follow the music pages' spacing and row styling.
struct DownloadTasksView: View {
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var confirmCancelAll = false
    @State private var showsMoreActions = false
    @State private var highlightedAction: MoreAction?

    private enum MoreAction: Hashable {
        case retry, cancel
    }

    var body: some View {
        let jobs = downloads.pendingJobs
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AdaptiveStack(horizontalMinimum: 440, spacing: 12) {
                    Text("任务：\(jobs.count)")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        taskButton(
                            "全部暂停", icon: "pause.fill",
                            enabled: jobs.contains {
                                [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status)
                            }
                        ) {
                            Task { await downloads.pauseAll() }
                        }
                        taskButton(
                            "继续全部", icon: "play.fill", enabled: jobs.contains { $0.status.canResume }
                        ) {
                            let count = downloads.pendingJobs.filter { $0.status.canResume }.count
                            MeteredDownloadCenter.shared.request(bulk: true, count: count, network: downloads.network) {
                                metered in
                                Task { await downloads.resumeAll(allowsMetered: metered) }
                            }
                        }
                        Button { showsMoreActions.toggle() } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 30, height: 30)
                                .background(.primary.opacity(0.06), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .noFocusRing()
                        .popover(isPresented: $showsMoreActions, arrowEdge: .bottom) {
                            moreActions
                        }
                        .fixedSize()
                        .accessibilityLabel("更多下载操作")
                        .disabled(jobs.isEmpty)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                .padding(.top, 12)

                if jobs.isEmpty {
                    EmptyStateView(icon: "arrow.down.circle", title: "暂无下载任务")
                        .frame(minHeight: 300)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(jobs.filter { $0.status.isWorking } + jobs.filter { !$0.status.isWorking }) { job in
                            DownloadTaskRow(job: job, manager: downloads, progress: downloads.progress.state(for: job.id),
                                            network: downloads.network)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("下载任务")
        .task { await downloads.start() }
        .alert("取消未完成的下载？", isPresented: $confirmCancelAll) {
            Button("取消下载", role: .destructive) {
                Task { await downloads.cancelAll() }
            }
            Button("保留任务", role: .cancel) {}
        } message: { Text("已完成的下载会保留。") }
    }

    private var moreActions: some View {
        VStack(alignment: .leading, spacing: 2) {
            PopupRow(isHighlighted: highlightedAction == .retry,
                     onHover: { if $0 { highlightedAction = .retry } },
                     action: { perform(.retry) }) {
                Text("重试失败任务")
            }
            PopupRow(isHighlighted: highlightedAction == .cancel,
                     onHover: { if $0 { highlightedAction = .cancel } },
                     action: { perform(.cancel) }) {
                Text("取消未完成任务").foregroundStyle(.red)
            }
        }
        .padding(8)
        .frame(width: 230)
        .onAppear { highlightedAction = nil }
        .popupKeyboardNavigation(items: [MoreAction.retry, .cancel], highlighted: $highlightedAction,
                                 onSelect: perform, onDismiss: { showsMoreActions = false })
        .popupSurface()
    }

    private func perform(_ action: MoreAction) {
        // Close the popup before presenting a confirmation or metered-network prompt.
        showsMoreActions = false
        switch action {
        case .retry:
            let count = downloads.pendingJobs.filter {
                [.failed, .unavailable].contains($0.status)
            }.count
            MeteredDownloadCenter.shared.request(
                bulk: true, count: count, network: downloads.network
            ) { metered in
                Task { await downloads.resumeAll(failedOnly: true, allowsMetered: metered) }
            }
        case .cancel:
            confirmCancelAll = true
        }
    }

    private func taskButton(_ title: LocalizedStringKey, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
    }
}

private struct DownloadTaskRow: View {
    let job: DownloadJob
    let manager: DownloadManager
    let progress: DownloadJobProgress
    let network: DownloadNetworkState
    @State private var isHovering = false
    @ScaledMetric(relativeTo: .body) private var artworkSize: CGFloat = 42
    private var waitsForWiFi: Bool {
        job.status == .waitingNetwork && network.connected && !network.permits(job)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CachedAsyncImage(url: job.track.album.picUrl?.resizedImageURL(160), animated: false)
                .frame(width: artworkSize, height: artworkSize)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.track.name).font(.body.weight(.medium)).lineLimit(1)
                        Text(job.track.artistNames).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if job.status.canResume {
                        control(job.status == .paused ? "play.fill" : "arrow.clockwise", title: "继续下载") {
                            MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: manager.network) { metered in
                                Task { await manager.resume(job.id, allowsMetered: metered) }
                            }
                        }
                    } else if [.queued, .resolving, .downloading].contains(job.status) {
                        control("pause.fill", title: "暂停下载") { Task { await manager.pause(job.id) } }
                    }
                    control("xmark", title: "取消下载") { Task { await manager.cancel(job.id) } }
                }
                DownloadTaskProgress(job: job, waitsForWiFi: waitsForWiFi, progress: progress)
                if waitsForWiFi {
                    Button("使用当前网络下载") { Task { await manager.resume(job.id, allowsMetered: true) } }
                        .font(.system(size: 11.5)).buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
            .fill(isHovering ? Color.primary.opacity(0.06) : .clear))
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
    }

    private func control(_ icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.callout.weight(.medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.pressable)
        .foregroundStyle(.secondary)
        .accessibilityLabel(title)
    }
}

private struct DownloadTaskProgress: View {
    let job: DownloadJob
    let waitsForWiFi: Bool
    @ObservedObject var progress: DownloadJobProgress

    var body: some View {
        let received = progress.value?.received ?? job.receivedBytes
        let expected = progress.value?.expected ?? job.expectedBytes
        VStack(alignment: .leading, spacing: 6) {
            if [.downloading, .waitingNetwork, .paused].contains(job.status), expected > 0 {
                ProgressView(value: min(1, Double(received) / Double(expected)))
                    .tint(Theme.accent).controlSize(.small)
            }
            AdaptiveStack(horizontalMinimum: 380, spacing: 4) {
                Text(job.errorMessage ?? (waitsForWiFi ? String(localized: "等待 Wi-Fi") : job.status.label))
                if expected > 0 {
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file))")
                        .monospacedDigit()
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct TrackDownloadActions: View {
    let track: Track
    var showsIcons = false
    @ObservedObject private var downloads = DownloadManager.shared
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.openLogin) private var openLogin

    private var job: DownloadJob? { downloads.jobsByTrackID[track.id] }

    var body: some View {
        if let job, job.status == .complete {
            Button(role: .destructive) { Task { await downloads.deleteLocalAudio(trackID: track.id) } } label: {
                actionLabel("移除下载", systemImage: "trash")
            }
        } else if let job, [.queued, .resolving, .downloading, .verifying, .waitingNetwork].contains(job.status) {
            if job.status != .verifying {
                Button { Task { await downloads.pause(job.id) } } label: { actionLabel("暂停下载", systemImage: "pause") }
            }
            Button(role: .destructive) { Task { await downloads.cancel(job.id) } } label: {
                actionLabel("取消下载", systemImage: "xmark")
            }
        } else if let job, job.status.canResume {
            Button { resume(job) } label: { actionLabel("继续下载", systemImage: "play") }
        } else {
            Button { enqueue() } label: { actionLabel("下载", systemImage: "arrow.down.circle") }
        }
    }

    @ViewBuilder
    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        if showsIcons { Label(title, systemImage: systemImage) }
        else { Text(title) }
    }

    private func resume(_ job: DownloadJob) {
        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network) { metered in
            Task { await downloads.resume(job.id, allowsMetered: metered) }
        }
    }

    private func enqueue() {
        guard account.isLoggedIn else { openLogin(); return }
        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: downloads.network) { metered in
            Task { await downloads.enqueue(track: track, quality: account.playbackQuality.rawValue, allowsMetered: metered) }
        }
    }
}

struct DownloadCollectionButton: View {
    let tracks: [Track]
    let owner: String
    let name: String
    var enabled = true
    var compact = false
    var usesCollectionStyle = false
    @ObservedObject private var downloads = DownloadManager.shared
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.openLogin) private var openLogin
    @Environment(\.openDestination) private var openDestination
    @State private var isSubmitting = false
    @State private var confirmRemoval = false
    @State private var pendingRemoval: Set<Int> = []
    @State private var removalScope: String?
    @State private var isRemoving = false

    private var collectionJobs: [DownloadJob] { downloads.jobs.filter { $0.owners.contains(owner) } }
    private var downloadedIDs: Set<Int> {
        downloads.downloadedTrackIDs.intersection(tracks.lazy.map(\.id))
    }
    private var removalTitle: String {
        owner.hasPrefix("album:") ? String(localized: "要移除此专辑的所有下载吗？") : String(localized: "要移除此歌单的所有下载吗？")
    }
    private var removalAction: String {
        owner.hasPrefix("album:") ? String(localized: "移除专辑下载") : String(localized: "移除歌单下载")
    }
    private func isResumable(_ job: DownloadJob) -> Bool { job.status.canResume && job.status != .waitingNetwork }

    private func title(isActive: Bool, canResume: Bool, isComplete: Bool) -> String {
        if isActive || isSubmitting { return String(localized: "停止下载") }
        if canResume { return String(localized: "继续下载") }
        if isComplete { return removalAction }
        return String(localized: "下载全部")
    }

    var body: some View {
        let jobs = collectionJobs
        let ids = Set(tracks.lazy.map(\.id))
        let saved = downloads.downloadedTrackIDs.intersection(ids)
        let isActive = jobs.contains { $0.status.isInProgress }
        let canPause = isActive && jobs.contains { [.queued, .resolving, .downloading, .waitingNetwork].contains($0.status) }
        let canResume = jobs.contains(where: isResumable)
        let hasDownloads = !saved.isEmpty
        let isComplete = !ids.isEmpty && ids.count == saved.count
        let title = title(isActive: isActive, canResume: canResume, isComplete: isComplete)
        let fraction = isActive || isSubmitting
            ? CollectionDownloadFraction(ids: ids, saved: saved, jobs: jobs, progress: downloads.progress)
            : nil
        return Button(action: activate) {
            CollectionDownloadIcon(isActive: isActive || isSubmitting, isComplete: isComplete && !canResume && !isActive,
                                   fraction: fraction, progress: downloads.progress,
                                   size: compact && !usesCollectionStyle ? 21 : 19,
                                   symbolSize: compact && !usesCollectionStyle ? 16 : 14)
                .foregroundStyle(Theme.accent)
                .frame(width: usesCollectionStyle ? 32 : compact ? 38 : 34,
                       height: usesCollectionStyle ? 32 : compact ? 38 : 34)
                .background(.primary.opacity(0.06), in: RoundedRectangle(
                    cornerRadius: usesCollectionStyle ? 8 : compact ? 19 : 17
                ))
                .contentShape(RoundedRectangle(cornerRadius: usesCollectionStyle ? 8 : compact ? 19 : 17))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
        .accessibilityIdentifier("collection-download-\(owner)")
        .help(title)
        .disabled(isSubmitting || isRemoving || (!isActive && !canResume && (!enabled || tracks.isEmpty)))
        .alert(removalTitle, isPresented: $confirmRemoval) {
            Button("移除下载", role: .destructive) { removeDownloads() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("其他歌单中的相同歌曲也会移除下载。")
        }
        .onChange(of: downloads.accountScope) { _ in
            confirmRemoval = false
            pendingRemoval = []
        }
        .contextMenu {
            if canPause {
                Button("暂停下载") {
                    Task { [scope = downloads.accountScope] in
                        guard downloads.accountScope == scope else { return }
                        await downloads.pauseCollection(owner)
                    }
                }
            }
            if canResume {
                Button("继续下载") {
                    let count = collectionJobs.filter { $0.status.canResume }.count
                    MeteredDownloadCenter.shared.request(bulk: true, count: count, network: downloads.network) { metered in
                        Task { [scope = downloads.accountScope] in
                            guard downloads.accountScope == scope else { return }
                            await downloads.resumeCollection(owner, allowsMetered: metered)
                        }
                    }
                }
            }
            if isActive || canResume {
                Button("停止下载") {
                    Task { [scope = downloads.accountScope] in
                        guard downloads.accountScope == scope else { return }
                        await downloads.cancelCollection(owner)
                    }
                }
            }
            if hasDownloads {
                Button(removalAction, role: .destructive) { requestRemoval() }
            }
            Button("下载任务") { openDestination(.downloadTasks) }
        }
    }

    private func activate() {
        guard !isSubmitting, !isRemoving else { return }
        let jobs = collectionJobs
        let isActive = jobs.contains { $0.status.isInProgress }
        if !isActive && !jobs.contains(where: isResumable) && !tracks.isEmpty
            && tracks.allSatisfy({ downloads.downloadedTrackIDs.contains($0.id) }) {
            requestRemoval()
            return
        }
        guard account.isLoggedIn else { openLogin(); return }
        if isActive {
            isSubmitting = true
            Task { [scope = downloads.accountScope] in
                defer { isSubmitting = false }
                guard downloads.accountScope == scope else { return }
                await downloads.cancelCollection(owner)
            }
            return
        }
        MeteredDownloadCenter.shared.request(bulk: true, count: tracks.count, network: downloads.network) { metered in
            isSubmitting = true
            Task { [scope = downloads.accountScope] in
                defer { isSubmitting = false }
                guard downloads.accountScope == scope else { return }
                await downloads.resumeCollection(owner, allowsMetered: metered)
                guard downloads.accountScope == scope else { return }
                await downloads.enqueue(tracks: tracks, owner: owner, name: name,
                                        quality: account.playbackQuality.rawValue, allowsMetered: metered)
            }
        }
    }

    private func requestRemoval() {
        pendingRemoval = downloadedIDs
        guard !pendingRemoval.isEmpty else { return }
        removalScope = downloads.accountScope
        confirmRemoval = true
    }

    private func removeDownloads() {
        let ids = pendingRemoval, scope = removalScope
        guard !ids.isEmpty, downloads.accountScope == scope, !isRemoving else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            guard downloads.accountScope == scope else { return }
            let succeeded = await downloads.deleteLocalAudio(trackIDs: ids)
            guard downloads.accountScope == scope else { return }
            pendingRemoval = []
            if !succeeded { ToastCenter.shared.show(String(localized: "部分下载未能移除，请重试")) }
        }
    }
}

@MainActor
private struct CollectionDownloadFraction {
    private let trackCount: Int
    private let fixedTotal: Double
    private var transfers: [(job: DownloadJob, saved: Double)] = []

    init(ids: Set<Int>, saved: Set<Int>, jobs: [DownloadJob], progress: DownloadProgress) {
        trackCount = ids.count
        var savedWithoutJobs = saved.count
        var fixedJobTotal = 0.0
        var seen: Set<Int> = []
        for job in jobs {
            let id = job.track.id
            // Jobs are newest first, so each song uses the collection's newest job.
            guard ids.contains(id), seen.insert(id).inserted else { continue }
            let isSaved = saved.contains(id)
            let savedValue = isSaved ? 1.0 : 0.0
            if isSaved { savedWithoutJobs -= 1 }
            // Queued and finished jobs contribute once. Only a live attempt can change between catalog updates.
            if job.attempt != nil && [.resolving, .downloading, .waitingNetwork].contains(job.status) {
                transfers.append((job, savedValue))
            } else {
                fixedJobTotal += progress.fraction(for: job) ?? savedValue
            }
        }
        fixedTotal = Double(savedWithoutJobs) + fixedJobTotal
    }

    func value(using progress: DownloadProgress) -> Double? {
        let total = transfers.reduce(fixedTotal) { total, entry in
            total + (progress.fraction(for: entry.job) ?? entry.saved)
        }
        return total > 0 ? total / Double(trackCount) : nil
    }
}

private struct CollectionDownloadIcon: View {
    let isActive: Bool
    let isComplete: Bool
    let fraction: CollectionDownloadFraction?
    @ObservedObject var progress: DownloadProgress
    let size: CGFloat
    let symbolSize: CGFloat

    var body: some View {
        // Keep the icon's identity stable so its completion transition still runs.
        DownloadButtonIcon(isActive: isActive, isComplete: isComplete, progress: fraction?.value(using: progress),
                           size: size, symbolSize: symbolSize, completedSymbol: "checkmark")
    }
}
