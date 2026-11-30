import AppKit
import Combine
import SwiftUI

struct NativeTrackPresentation: Equatable {
    let track: Track
    let index: Int
    let style: TrackRowStyle
    let trailingText: String?
    let isCurrent: Bool
    let isPlaying: Bool
    let isLiked: Bool
    let isSelected: Bool
    let isSelecting: Bool
    let isPlayable: Bool
    let unavailableReason: String?
    let download: TrackDownloadState.Value
    let progress: Double?
}

/// The same ordered tracks back drawing, menus, selection and the playback queue.
/// Index-based actions also work when the same song appears twice.
@MainActor
struct NativeTrackSource {
    let list: TrackListView
    private let account: AccountStore
    private let scope: String?
    private let loggedIn: Bool
    private let vipType: Int
    private let selected: Set<Int>?
    private let locale: Locale
    private let enabled: Bool
    private let open: (Destination) -> Void
    private let login: () -> Void
    private let collectionPresenter: TrackCollectionPresenter?

    init(list: TrackListView, account: AccountStore, environment: EnvironmentValues) {
        self.list = list
        self.account = account
        scope = account.offlineScope
        loggedIn = account.isLoggedIn
        vipType = account.vipType
        selected = list.selection?.wrappedValue
        locale = environment.locale
        enabled = environment.isEnabled
        open = environment.openDestination
        login = environment.openLogin
        collectionPresenter = environment.trackCollectionPresenter
    }

    func hasSameContent(as other: Self) -> Bool {
        // Never walk the full queue to decide whether to refresh a few realized
        // cells. An independently rebuilt array may have edited metadata at the same ID.
        let sameTracks = list.tracks.withUnsafeBufferPointer { lhs in
            other.list.tracks.withUnsafeBufferPointer { rhs in lhs.count == rhs.count && lhs.baseAddress == rhs.baseAddress }
        }
        return sameTracks && list.style == other.list.style && list.privileges == other.list.privileges
            && list.offlineOnly == other.list.offlineOnly && scope == other.scope && loggedIn == other.loggedIn
            && vipType == other.vipType && selected == other.selected && locale == other.locale && enabled == other.enabled
            && list.trailingText == nil && other.list.trailingText == nil
    }

    func presentation(at index: Int) -> NativeTrackPresentation {
        let track = list.tracks[index]
        let snapshot = DownloadManager.shared.downloadSnapshot(for: track.id, scope: scope)
        let state = snapshot.value
        let player = PlayerService.shared
        let current = player.currentTrack?.id == track.id
        let playable = list.offlineOnly || state.isOffline ? TrackPlayability.playable
            : track.playability(privilege: list.privileges[track.id], isLoggedIn: loggedIn, vipType: vipType)
        let reason = state.needsNetwork ? String(localized: "此歌曲需要联网播放") : playable.reason
        return NativeTrackPresentation(track: track, index: list.style == .albumTrack && track.trackNo > 0 ? track.trackNo : index + 1,
            style: list.style, trailingText: list.trailingText?(index), isCurrent: current, isPlaying: current && player.isPlaying,
            isLiked: account.isLiked(track.id), isSelected: selected?.contains(track.id) == true, isSelecting: selected != nil,
            isPlayable: enabled && reason == nil, unavailableReason: reason, download: state, progress: snapshot.fraction)
    }

    @discardableResult
    func activate(at index: Int) -> Bool {
        guard canAct(at: index) else { return false }
        let item = presentation(at: index)
        if item.download.needsNetwork {
            ToastCenter.shared.show(String(localized: "此歌曲需要联网播放"))
            return false
        }
        return item.isPlayable && list.play(in: account, startAt: index)
    }

    func toggleSelection(at index: Int) {
        guard enabled, account.offlineScope == scope, list.tracks.indices.contains(index), let selection = list.selection else { return }
        let id = list.tracks[index].id
        if selection.wrappedValue.contains(id) { selection.wrappedValue.remove(id) }
        else { selection.wrappedValue.insert(id) }
    }

    func toggleLike(at index: Int) {
        guard canAct(at: index) else { return }
        let id = list.tracks[index].id
        Task { if account.offlineScope == scope { await account.toggleLike(trackID: id) } }
    }

    func openArtist(_ id: Int) {
        if enabled && selected == nil && id > 0 { open(.artist(id)) }
    }

    func openAlbum(at index: Int) {
        guard canAct(at: index) else { return }
        let id = list.tracks[index].album.id
        if id > 0 { open(.album(id)) }
    }

    private func canAct(at index: Int) -> Bool {
        enabled && selected == nil && account.offlineScope == scope && list.tracks.indices.contains(index)
    }

    func download(at index: Int, in window: NSWindow?) {
        guard canAct(at: index) else { return }
        let track = list.tracks[index]
        let state = DownloadManager.shared.downloadSnapshot(for: track.id, scope: scope).value
        if state.isDownloaded && state.status?.isInProgress != true && state.status?.canResume != true {
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "要移除此下载吗？")
            alert.addButton(withTitle: String(localized: "移除下载")).hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "取消")).keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { removeDownload(track) }
            }
            return
        }
        guard account.isLoggedIn else { login(); return }
        if let id = state.jobID, state.status?.isInProgress == true {
            runDownload(track) { await $0.cancel(id) }
        } else {
            startDownload(track, jobID: state.jobID)
        }
    }

    private func startDownload(_ track: Track, jobID: UUID? = nil) {
        guard account.offlineScope == scope else { return }
        guard account.isLoggedIn else { login(); return }
        MeteredDownloadCenter.shared.request(bulk: false, count: 1, network: DownloadManager.shared.network) { metered in
            runDownload(track) { downloads in
                if let jobID { await downloads.resume(jobID, allowsMetered: metered) }
                else { await downloads.enqueue(track: track, quality: account.playbackQuality.rawValue, allowsMetered: metered) }
            }
        }
    }

    private func removeDownload(_ track: Track) {
        runDownload(track) { downloads in
            let removed = await downloads.deleteLocalAudio(trackIDs: [track.id])
            if !removed && account.offlineScope == scope {
                ToastCenter.shared.show(String(localized: "部分下载未能移除，请重试"))
            }
        }
    }

    private func runDownload(_ track: Track, action: @escaping (DownloadManager) async -> Void) {
        let downloads = DownloadManager.shared
        guard downloads.accountScope == scope, account.offlineScope == scope else { return }
        NativeTrackOperation.run(.download, track: track.id, scope: scope) {
            guard downloads.accountScope == scope, account.offlineScope == scope else { return }
            await action(downloads)
        }
    }

    func downloadMenu(at index: Int) -> NSMenu? {
        guard canAct(at: index) else { return nil }
        let track = list.tracks[index]
        let state = DownloadManager.shared.downloadSnapshot(for: track.id, scope: scope).value
        guard let jobID = state.jobID, let status = state.status else { return nil }
        let menu = NSMenu()
        if status.isInProgress && status != .verifying {
            menu.command(String(localized: "暂停下载")) { runDownload(track) { await $0.pause(jobID) } }
        } else if status.canResume {
            menu.command(String(localized: "继续下载")) { startDownload(track, jobID: jobID) }
        }
        menu.command(String(localized: "停止下载")) { runDownload(track) { await $0.cancel(jobID) } }
        return menu
    }

    func menu(at index: Int, onClose: @escaping () -> Void) -> NSMenu? {
        guard canAct(at: index) else { return nil }
        // AppKit may discard an empty context menu before asking its delegate
        // for items. This method runs only when the user requests this song's menu.
        let menu = TrackContextMenu(onClose: onClose)
        populate(menu, at: index)
        return menu
    }

    private func populate(_ menu: NSMenu, at index: Int) {
        let item = presentation(at: index)
        let track = item.track
        menu.command(String(localized: "播放"), enabled: item.isPlayable) { activate(at: index) }
        addDownloadActions(to: menu, track: track)
        menu.command(String(localized: "下一首播放")) { PlayerService.shared.addToPlayNext(track) }
        menu.addItem(.separator())
        menu.command(item.isLiked ? String(localized: "从「我喜欢」中移除") : String(localized: "添加到「我喜欢」")) {
            toggleLike(at: index)
        }
        menu.command(String(localized: "收藏到歌单…")) { collectionPresenter?.track = track }
        if let playlist = list.removableFromPlaylistID {
            menu.command(String(localized: "从歌单中删除")) {
                Task {
                    guard account.offlineScope == scope else { return }
                    do {
                        try await NeteaseAPI.playlistTracks(op: "del", playlistID: playlist, trackIDs: [track.id])
                        guard account.offlineScope == scope else { return }
                        list.onRemoved?(track)
                        ToastCenter.shared.show(String(localized: "已从歌单中删除"))
                    } catch { ToastCenter.shared.show(error.localizedDescription) }
                }
            }
        }
        if !item.isLiked, list.recommendationContext != nil, let replace = list.onRecommendationReduced {
            let available = !NativeTrackOperation.isRunning(.recommendation, track: track.id, scope: scope)
            menu.command(String(localized: "减少推荐"), enabled: available) {
                NativeTrackOperation.run(.recommendation, track: track.id, scope: scope) {
                    guard account.offlineScope == scope else { return }
                    do {
                        let replacement = try await NeteaseAPI.dislikeRecommendedSong(id: track.id)
                        guard account.offlineScope == scope else { return }
                        replace(track, replacement)
                        ToastCenter.shared.show(String(localized: "已减少推荐"))
                    } catch { ToastCenter.shared.show(error.localizedDescription) }
                }
            }
        }
        menu.addItem(.separator())
        if track.album.id > 0 {
            menu.command(String(localized: "查看专辑")) { openAlbum(at: index) }
        }
        for artist in track.artists.filter({ $0.id > 0 && !$0.name.isEmpty }).prefix(3) {
            menu.command(String(localized: "查看歌手：\(artist.name)")) { openArtist(artist.id) }
        }
        menu.addItem(.separator())
        menu.command(String(localized: "复制链接")) {
            Platform.copyToPasteboard(string: "https://music.163.com/#/song?id=\(track.id)")
            ToastCenter.shared.show(String(localized: "链接已复制"))
        }
    }

    private func addDownloadActions(to menu: NSMenu, track: Track) {
        guard DownloadManager.shared.accountScope == scope, let job = DownloadManager.shared.jobsByTrackID[track.id] else {
            menu.command(String(localized: "下载")) { startDownload(track) }
            return
        }
        if job.status == .complete {
            menu.command(String(localized: "移除下载")) { removeDownload(track) }
        } else if job.status.isInProgress {
            if job.status != .verifying {
                menu.command(String(localized: "暂停下载")) { runDownload(track) { await $0.pause(job.id) } }
            }
            menu.command(String(localized: "取消下载")) { runDownload(track) { await $0.cancel(job.id) } }
        } else if job.status.canResume {
            menu.command(String(localized: "继续下载")) { startDownload(track, jobID: job.id) }
        } else {
            menu.command(String(localized: "下载")) { startDownload(track) }
        }
    }
}

/// Cell reuse cannot unlock an in-flight operation on the same account and song.
@MainActor
private struct NativeTrackOperation: Hashable {
    enum Kind: Hashable { case download, recommendation }
    let kind: Kind
    let track: Int
    let scope: String?
    private static var active: Set<Self> = []

    static func isRunning(_ kind: Kind, track: Int, scope: String?) -> Bool {
        active.contains(Self(kind: kind, track: track, scope: scope))
    }

    static func run(_ kind: Kind, track: Int, scope: String?, action: @escaping () async -> Void) {
        let key = Self(kind: kind, track: track, scope: scope)
        guard active.insert(key).inserted else { return }
        Task {
            defer { active.remove(key) }
            await action()
        }
    }
}

private final class TrackContextMenu: NSMenu, NSMenuDelegate {
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(title: "")
        autoenablesItems = false
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func menuDidClose(_ menu: NSMenu) {
        // A menu tracks the pointer in its own event loop. Resample once the
        // underlying window can receive events again, even if the mouse is still.
        DispatchQueue.main.async(execute: onClose)
    }
}

extension NSView {
    /// A floating panel can cover a song without changing the document's visibleRect.
    func trackHoverLocation(at windowPoint: NSPoint) -> NSPoint? {
        let local = convert(windowPoint, from: nil)
        guard visibleRect.contains(local), let root = window?.contentView else { return nil }
        let point = root.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = root.hitTest(point), hit === self || hit.isDescendant(of: self) else { return nil }
        return local
    }
}

private final class TrackCommandItem: NSMenuItem {
    private let performAction: () -> Void

    init(title: String, performAction: @escaping () -> Void) {
        self.performAction = performAction
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func invoke() { performAction() }
}

private extension NSMenu {
    func command(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        let item = TrackCommandItem(title: title, performAction: action)
        item.isEnabled = enabled
        addItem(item)
    }
}
