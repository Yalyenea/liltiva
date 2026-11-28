import SwiftUI

struct PlayerBar: View {
    @Binding var showsVolume: Bool
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var shortcuts = ShortcutManager.shared
    @ObservedObject private var floatingPlayer = FloatingPlayerController.shared
    @Environment(\.openLogin) private var openLogin
    @State private var showsSoundEffects = false
    @State private var soundEffectsHeight: CGFloat = 440
    @State private var showsQuality = false
    @State private var addToPlaylistTrack: Track?
    @State private var compactPanel: CompactPanel?

    private enum CompactPanel: Int, Identifiable {
        case quality, soundEffects, output
        var id: Self { self }
    }

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width < 720 {
                // Equal flexible wings keep Play at the window midpoint as the title and tools change.
                HStack(spacing: 8) {
                    Group {
                        if proxy.size.width < 480 {
                            artworkButton(size: 32)
                                .trackSwipeContent(scale: 0.4)
                        } else {
                            songInfoSection(compact: true)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    transportControls(compact: true)
                    HStack(spacing: 8) {
                        compactMenu
                        VolumeControl(showsVolume: $showsVolume)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .frame(maxHeight: .infinity)
            } else {
                // Equal side regions keep the wide transport centred independently of the title.
                let transportWidth: CGFloat = 32 * 4 + 36 + 10 * 4
                let sideWidth = min(290, (proxy.size.width - transportWidth) / 2 - 20)
                ZStack {
                    HStack(spacing: 0) {
                        songInfoSection(compact: false)
                            .frame(width: sideWidth, alignment: .leading)
                            .clipped()
                        Spacer(minLength: 0)
                        optionsSection(gap: proxy.size.width < 800 ? 2 : 6,
                                       showsQualityTitle: proxy.size.width >= 1000)
                            .frame(width: sideWidth, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    transportControls(compact: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: Theme.Layout.playerBarHeight)
        .trackSwipeNavigation()
        .background {
            if !player.showNowPlaying {
                Platform.windowBackgroundColor
            }
        }
        .background {
            if player.hasCurrentTrack {
                NowPlayingSwipeGesture(direction: .both) {
                    withAnimation(AppAnimation.smooth) { player.showNowPlaying.toggle() }
                }
            }
        }
        .overlay(alignment: .top) { ScrubberLane().offset(y: -7) }
        // Keep the sheet on the persistent bar so playback can advance underneath it.
        .sheet(item: $addToPlaylistTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    private func songInfoSection(compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            artworkButton(size: compact ? 32 : 40)
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(text: player.currentTrack?.name ?? String(localized: "未在播放"))
                    .frame(height: 17)
                    .help(player.currentTrack?.name ?? String(localized: "未在播放"))
                Text(player.currentTrack?.artistNames ?? "Liltiva")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(player.currentTrack?.artistNames ?? "Liltiva")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact, let track = player.currentTrack {
                HStack(spacing: 2) {
                    LikeButton(trackID: track.id, size: 16)

                    PlayerIconButton(icon: "rectangle.stack.badge.plus", size: 15) { addToPlaylist(track) }
                        .help("收藏到歌单…")
                        .accessibilityLabel("收藏到歌单…")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .trackSwipeContent(scale: 0.4)
    }

    private func addToPlaylist(_ track: Track) {
        guard account.isLoggedIn else { return openLogin() }
        addToPlaylistTrack = track
    }

    private func artworkButton(size: CGFloat) -> some View {
        Button {
            guard player.hasCurrentTrack else { return }
            withAnimation(AppAnimation.smooth) { player.showNowPlaying.toggle() }
        } label: {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        }
        .buttonStyle(.pressable)
        .noFocusRing()
        .help("正在播放")
        .accessibilityLabel(player.showNowPlaying ? "收起播放页" : "打开播放页")
    }

    private func transportControls(compact: Bool) -> some View {
        let diameter: CGFloat = compact ? 28 : 32
        return HStack(spacing: compact ? 4 : 10) {
            if !compact { PlaybackModeButton(diameter: diameter) }

            PlayerIconButton(icon: player.isFMMode ? "trash" : "backward.end.fill",
                             size: 17, diameter: diameter) {
                if player.isFMMode { player.fmTrash() } else { player.previous() }
            }
            .help(player.isFMMode ? "不喜欢，换一首" : "上一首")
            .accessibilityLabel(player.isFMMode ? "不喜欢，换一首" : "上一首")
            .disabled(!player.hasCurrentTrack)

            playPauseButton
                .disabled(!player.hasCurrentTrack)

            PlayerIconButton(icon: "forward.end.fill", size: 17, diameter: diameter) {
                player.next()
            }
            .help("下一首")
            .accessibilityLabel("下一首")
            .disabled(!player.hasCurrentTrack)

            if !compact {
                PlayerIconButton(icon: "list.bullet", size: 16, diameter: diameter,
                                 isActive: player.activePanel == .queue,
                                 disabled: player.isFMMode || !player.hasCurrentTrack,
                                 action: toggleQueue)
                    .controlHint(String(localized: "播放队列"))
                    .accessibilityLabel("播放队列")
            }
        }
    }

    private func toggleQueue() {
        player.activePanel = player.activePanel == .queue ? nil : .queue
    }

    private var playPauseButton: some View {
        Button { player.togglePlayPause() } label: {
            ZStack {
                Circle().fill(Theme.accent).frame(width: 36, height: 36)
                if player.isBuffering && player.isPlaying {
                    ProgressView().controlSize(.small).tint(.white).scaleEffect(0.8)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: player.isPlaying ? 0 : 1)
                        .contentTransition(.opacity)
                }
            }
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
    }

    private func optionsSection(gap: CGFloat, showsQualityTitle: Bool) -> some View {
        let diameter: CGFloat = 32
        return HStack(spacing: gap) {
            PlayerIconButton(icon: "text.bubble", size: 14, diameter: diameter,
                             isActive: player.activePanel == .comments, disabled: !player.hasCurrentTrack) {
                shortcuts.executeAction(.toggleComments)
            }
            .controlHint(commentsHint)
            .accessibilityLabel("评论")
            .accessibilityIdentifier("track-comments-button")
            qualityMenu(showsTitle: showsQualityTitle, diameter: diameter)
            soundEffectButton(diameter: diameter)
            PlayerIconButton(icon: "inset.filled.bottomthird.square", size: 16,
                             diameter: diameter, isActive: settings.showDesktopLyrics) {
                settings.showDesktopLyrics.toggle()
            }
            .controlHint(String(localized: "桌面歌词"))
            .accessibilityLabel("桌面歌词")
            PlayerIconButton(icon: "pip", size: 16, diameter: diameter,
                             isActive: floatingPlayer.isPresented, action: floatingPlayer.toggle)
                .controlHint(String(localized: "悬浮播放器"))
                .accessibilityLabel("悬浮播放器")
            RoutePickerButton(diameter: diameter, glyphSize: 16,
                              tint: .primary, background: .clear)
            VolumeControl(diameter: diameter, showsVolume: $showsVolume)
        }
    }

    private var compactMenu: some View {
        Menu {
            if let track = player.currentTrack {
                let liked = account.isLiked(track.id)
                Button {
                    Task { await account.toggleLike(trackID: track.id) }
                } label: {
                    Label(liked ? "取消喜欢" : "喜欢", systemImage: liked ? "heart.fill" : "heart")
                }
                Button("收藏到歌单…", systemImage: "rectangle.stack.badge.plus") { addToPlaylist(track) }
                Divider()
            }
            Menu("播放顺序", systemImage: "arrow.right.arrow.left") { PlaybackModeOptions() }
            Button("播放队列", systemImage: "list.bullet", action: toggleQueue)
                .disabled(player.isFMMode || !player.hasCurrentTrack)
            Button("评论", systemImage: "text.bubble") { shortcuts.executeAction(.toggleComments) }
                .disabled(!player.hasCurrentTrack)
            Divider()
            Toggle("悬浮播放器", isOn: Binding(get: { floatingPlayer.isPresented },
                                            set: { _ in floatingPlayer.toggle() }))
            Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
            Button("播放音质", systemImage: "waveform") { compactPanel = .quality }
            Button("音效", systemImage: "slider.horizontal.3") { compactPanel = .soundEffects }
            Button("输出设备", systemImage: "airplayaudio") { compactPanel = .output }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多播放选项")
        .accessibilityLabel("更多播放选项")
        .popover(item: $compactPanel, arrowEdge: .top) { panel in
            Group {
                switch panel {
                case .quality:
                    AudioQualityPanel { compactPanel = nil }
                case .soundEffects:
                    soundEffectsPanel { compactPanel = nil }
                case .output:
                    OutputDevicePanel(controller: .shared) { compactPanel = nil }
                }
            }
            .popupSurface()
        }
    }

    private var commentsHint: String {
        let title = String(localized: "评论")
        let shortcut = shortcuts.shortcut(for: .toggleComments)
        return shortcut.key.isEmpty ? title : "\(title) (\(shortcut.displayString))"
    }

    private func qualityMenu(showsTitle: Bool, diameter: CGFloat) -> some View {
        let currentQuality = player.servedQuality.flatMap(AudioQuality.init) ?? account.playbackQuality
        return Button {
            showsQuality.toggle()
        } label: {
            Group {
                if showsTitle {
                    QualityTag(text: currentQuality.displayName)
                } else {
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: diameter)
                }
            }
            .frame(height: diameter)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noFocusRing()
        .fixedSize()
        .popover(isPresented: $showsQuality, arrowEdge: .top) {
            AudioQualityPanel { showsQuality = false }
                .popupSurface()
        }
        .controlHint(currentQuality.displayName)
        .accessibilityLabel("播放音质")
        .accessibilityValue(currentQuality.displayName)
    }

    private func soundEffectButton(diameter: CGFloat) -> some View {
        Button { showsSoundEffects.toggle() } label: {
            Label("音效", systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(settings.soundEffectMode == .off ? Color.primary : Theme.accent)
                .frame(width: diameter, height: diameter)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .controlHint(player.selectedSoundEffectName)
        .accessibilityLabel("音效")
        .accessibilityIdentifier("sound-effect-menu")
        .accessibilityValue(player.selectedSoundEffectName)
        .popover(isPresented: $showsSoundEffects, arrowEdge: .top) {
            soundEffectsPanel { showsSoundEffects = false }.popupSurface()
        }
    }

    private func soundEffectsPanel(dismiss: @escaping () -> Void) -> some View {
        ScrollView {
            SoundEffectPanel(onLogin: {
                dismiss()
                openLogin()
            })
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { soundEffectsHeight = $0 }
        }
        // Expanded preferences scroll inside the panel even on short windows.
        .frame(width: 360, height: min(soundEffectsHeight, 440))
    }
}

private struct AudioQualityPanel: View {
    let dismiss: () -> Void
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @State private var highlighted: Row?

    private enum Row: Hashable {
        case quality(AudioQuality)
        case retry
    }

    private var rows: [Row] {
        account.availableAudioQualities.map(Row.quality)
            + (account.membershipRefreshFailed ? [.retry] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(account.availableAudioQualities) { quality in
                PopupRow(isSelected: account.playbackQuality == quality,
                         isHighlighted: highlighted == .quality(quality),
                         onHover: { if $0 { highlighted = .quality(quality) } },
                         action: { select(.quality(quality)) }) {
                    Text(quality.displayName)
                }
            }
            Divider().padding(.vertical, 4)
            Text(account.membershipTier.displayName)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            if account.membershipRefreshFailed {
                PopupRow(isHighlighted: highlighted == .retry,
                         onHover: { if $0 { highlighted = .retry } },
                         action: { select(.retry) }) {
                    Text("重试会员信息")
                }
            }
            if let level = player.servedQuality, let quality = AudioQuality(rawValue: level) {
                Text("当前音质：\(quality.displayName)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
        .padding(8)
        .frame(width: 230)
        .popupKeyboardNavigation(items: rows,
                                 selection: .quality(account.playbackQuality), highlighted: $highlighted,
                                 onSelect: select, onDismiss: dismiss)
    }

    private func select(_ row: Row) {
        dismiss()
        switch row {
        case .quality(let quality): player.setAudioQuality(quality)
        case .retry: Task { await account.refreshMembership() }
        }
    }
}

/// Left-click cycles the order; the native context menu offers direct selection.
private struct PlaybackModeButton: View {
    let diameter: CGFloat
    @EnvironmentObject private var player: PlayerService
    @State private var isHovering = false

    private var mode: PlaybackMode { player.playbackMode }
    private var currentTitle: String {
        if player.isStartingHeartbeat { return String(localized: "正在开启心动模式") }
        if player.isHeartbeatMode { return String(localized: "心动模式") }
        if player.isFMMode { return String(localized: "私人漫游中") }
        return mode.displayName
    }

    var body: some View {
        Button { player.cyclePlaybackMode() } label: {
            Group {
                if player.isHeartbeatMode || player.isStartingHeartbeat {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 16, weight: .medium))
                } else if player.isFMMode || mode == .shuffled {
                    Image(systemName: player.isFMMode ? "wave.3.right" : "shuffle")
                        .font(.system(size: 16, weight: .medium))
                } else {
                    arrows.stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(player.isHeartbeatMode ? Theme.accent : Color.primary)
            .frame(width: diameter, height: diameter)
            .background(.primary.opacity(isHovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .fixedSize()
        .frame(width: diameter, height: diameter)
        .noFocusRing()
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
        .accessibilityLabel("播放顺序")
        .accessibilityValue(currentTitle)
        .accessibilityIdentifier("playback-order-button")
        .controlHint(String(localized: "播放顺序：\(currentTitle)"))
        .contextMenu { PlaybackModeOptions() }
    }

    private var arrows: Path {
        Path { path in
            switch mode {
            case .ordered:
                for row in [CGFloat(5), CGFloat(13)] {
                    path.move(to: CGPoint(x: 2, y: row))
                    path.addLine(to: CGPoint(x: 16, y: row))
                    path.move(to: CGPoint(x: 13, y: row - 3))
                    path.addLine(to: CGPoint(x: 16, y: row))
                    path.addLine(to: CGPoint(x: 13, y: row + 3))
                }
            case .repeatOne:
                path.move(to: CGPoint(x: 2, y: 7))
                path.addQuadCurve(to: CGPoint(x: 5, y: 4), control: CGPoint(x: 2, y: 4))
                path.addLine(to: CGPoint(x: 16, y: 4))
                path.move(to: CGPoint(x: 13, y: 1))
                path.addLine(to: CGPoint(x: 16, y: 4))
                path.addLine(to: CGPoint(x: 13, y: 7))
                path.move(to: CGPoint(x: 16, y: 11))
                path.addQuadCurve(to: CGPoint(x: 13, y: 14), control: CGPoint(x: 16, y: 14))
                path.addLine(to: CGPoint(x: 2, y: 14))
                path.move(to: CGPoint(x: 5, y: 11))
                path.addLine(to: CGPoint(x: 2, y: 14))
                path.addLine(to: CGPoint(x: 5, y: 17))
                path.move(to: CGPoint(x: 8, y: 8))
                path.addLine(to: CGPoint(x: 9.5, y: 6.5))
                path.addLine(to: CGPoint(x: 9.5, y: 11.5))
                path.move(to: CGPoint(x: 8, y: 11.5))
                path.addLine(to: CGPoint(x: 11, y: 11.5))
            case .shuffled:
                break // These modes use their system symbols above.
            }
        }
    }
}

private struct PlaybackModeOptions: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin

    var body: some View {
        ForEach(PlaybackMode.allCases, id: \.self) { mode in
            Toggle(mode.displayName, isOn: Binding(
                get: { !player.isHeartbeatMode && !player.isFMMode && player.playbackMode == mode },
                set: { _ in player.setPlaybackMode(mode) }))
                .disabled(player.isFMMode)
        }
        Divider()
        Toggle("心动模式", isOn: Binding(
            get: { player.isHeartbeatMode },
            set: { _ in
                guard account.isLoggedIn else { return openLogin() }
                player.play(context: .heartbeat)
            }))
            .disabled(player.isStartingHeartbeat)
            .accessibilityIdentifier("heartbeat-playback-option")
    }
}

// MARK: - Icon button

struct PlayerIconButton: View {
    let icon: String
    var size: CGFloat = 14
    var diameter: CGFloat = 32
    var isActive = false
    var disabled = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(isActive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
                .frame(width: diameter, height: diameter)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(backgroundColor)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .noFocusRing()
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
    }

    private var backgroundColor: Color {
        let base: Color = colorScheme == .dark ? .white : .black
        if isHovering, !disabled { return base.opacity(0.08) }
        return .clear
    }
}

// MARK: - Like button

struct LikeButton: View {
    let trackID: Int
    var size: CGFloat = 13
    var diameter: CGFloat = 32

    @EnvironmentObject private var account: AccountStore

    var body: some View {
        let liked = account.isLiked(trackID)
        PlayerIconButton(
            icon: liked ? "heart.fill" : "heart", size: size, diameter: diameter,
            isActive: liked
        ) {
            Task { await account.toggleLike(trackID: trackID) }
        }
        .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
    }
}

// MARK: - Scrubber

struct ScrubberLane: View {
    var showsTrack = true
    var onScrub: ((TimeInterval?) -> Void)? = nil

    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock
    @Environment(\.colorScheme) private var colorScheme

    @State private var hoverFraction: Double?
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var isHovering: Bool { hoverFraction != nil }
    private var trackHeight: CGFloat {
        isHovering || isDragging ? 4 : 3
    }

    private var fraction: Double {
        guard player.duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : clock.progress
        return min(max(value / player.duration, 0), 1)
    }

    var body: some View {
        track
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Formatters.duration(isDragging ? dragProgress : clock.progress)) / \(Formatters.duration(player.duration))")
        .accessibilityAdjustableAction { direction in
            guard player.duration > 0 else { return }
            switch direction {
            case .increment: player.seek(to: min(player.duration, clock.progress + 5))
            case .decrement: player.seek(to: max(0, clock.progress - 5))
            @unknown default: break
            }
        }
        .onDisappear {
            hoverFraction = nil
            // Releasing the view mid-drag must also release the audio clock.
            if isDragging { endScrub() }
        }
    }

    private var track: some View {
        GeometryReader { geo in
            let width = geo.size.width
            Group {
                if showsTrack {
                    bar(width: width)
                } else {
                    Color.clear
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard player.duration > 0, width > 0 else { return }
                        isDragging = true
                        player.isScrubbing = true
                        dragProgress = min(max(value.location.x / width, 0), 1) * player.duration
                        onScrub?(dragProgress)
                    }
                    .onEnded { _ in
                        guard isDragging else { return }
                        player.seek(to: dragProgress)
                        endScrub()
                    }
            )
            .onContinuousHover { phase in
                guard showsTrack else { return }
                switch phase {
                case .active(let location):
                    guard width > 0 else { return }
                    // Preview the pointer's time without moving playback;
                    // seeking remains exclusive to a click or drag.
                    hoverFraction = min(max(location.x / width, 0), 1)
                case .ended:
                    hoverFraction = nil
                }
            }
        }
        .frame(height: showsTrack ? 14 : 8)
        .animation(AppAnimation.quick, value: isHovering)
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDragging)
    }

    private func bar(width: CGFloat) -> some View {
        let previewFraction = isDragging ? fraction : (hoverFraction ?? fraction)
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(colorScheme == .dark ? Color.white.opacity(0.18) : .black.opacity(0.15))
                .frame(height: trackHeight)
            Capsule()
                .fill(Theme.accent)
                .frame(width: width * fraction, height: trackHeight)
            Circle()
                .fill(.white)
                .frame(width: thumbDiameter, height: thumbDiameter)
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                .offset(x: max(0, min(width - thumbDiameter, width * fraction - thumbDiameter / 2)))
                .opacity(isHovering || isDragging ? 1 : 0)
        }
        .frame(maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            if (isHovering || isDragging), player.duration > 0 {
                Text("\(Formatters.duration(previewFraction * player.duration)) / \(Formatters.duration(player.duration))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .panelSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                    .visualEffect { content, layout in
                        let previewWidth = layout.size.width
                        // Keep the fitted label centred on the pointer and inside the lane.
                        return content.offset(
                            x: max(4, min(width - previewWidth - 4, width * previewFraction - previewWidth / 2)),
                            y: -30
                        )
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    private func endScrub() {
        isDragging = false
        player.isScrubbing = false
        onScrub?(nil)
    }

    private var thumbDiameter: CGFloat {
        isDragging ? 12 : (isHovering ? 10 : 8)
    }
}

// MARK: - Vertical volume

struct VolumeControl: View {
    var diameter: CGFloat = 32
    var isExpanded = false
    @Binding var showsVolume: Bool
    @EnvironmentObject private var player: PlayerService
    @State private var dragStartVolume: Float?

    var body: some View {
        VStack(spacing: 4) {
            if isExpanded { verticalVolume }
            if showsVolume && !isExpanded {
                Color.clear.frame(width: diameter, height: diameter)
            } else {
                PlayerIconButton(icon: volumeIcon, size: 16, diameter: diameter) {
                    showsVolume.toggle()
                }
                .controlHint(String(localized: "音量"), isPresented: showsVolume ? false : nil)
                .accessibilityLabel("音量")
                .accessibilityValue("\(Int(player.volume * 100))%")
                .accessibilityIdentifier("volume-button")
                .gesture(volumeDrag)
            }
        }
        .fixedSize()
        .background {
            if !isExpanded {
                GeometryReader { proxy in
                    Color.clear.preference(key: VolumeSwipeBoundsKey.self,
                                           value: proxy.frame(in: .named(VolumeSwipeBoundsKey.coordinateSpace)))
                }
            }
        }
    }

    private var verticalVolume: some View {
        GeometryReader { geo in
            let travel = geo.size.height - 10
            ZStack(alignment: .bottom) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule().fill(.primary.opacity(0.8))
                    .frame(height: travel * CGFloat(player.volume))
            }
            .frame(width: 4, height: travel)
            .overlay(alignment: .bottom) {
                Circle().fill(.primary).frame(width: 8, height: 8)
                    .offset(y: 4 - travel * CGFloat(player.volume))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    player.volume = Float(min(max(1 - (value.location.y - 5) / travel, 0), 1))
                })
        }
        .frame(width: diameter, height: 96)
        .padding(.vertical, 4)
        .panelSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.small))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("音量")
        .accessibilityValue("\(Int(player.volume * 100))%")
        .accessibilityIdentifier("volume-slider")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.volume = min(1, player.volume + 0.05)
            case .decrement: player.volume = max(0, player.volume - 0.05)
            @unknown default: break
            }
        }
    }

    private var volumeDrag: some Gesture {
        // The vertical slider sets volume directly; sliding the icon adjusts it
        // relatively so revealing the control never makes the volume jump.
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                if dragStartVolume == nil { dragStartVolume = player.volume }
                if let dragStartVolume {
                    player.volume = Self.volume(afterSliding: value.translation.width, from: dragStartVolume)
                }
            }
            .onEnded { _ in dragStartVolume = nil }
    }

    static func volume(afterSliding distance: CGFloat, from volume: Float) -> Float {
        min(max(volume + Float(distance / 240), 0), 1)
    }

    private var volumeIcon: String {
        switch player.volume {
        case 0: return "speaker.slash"
        case ..<0.4: return "speaker.wave.1"
        case ..<0.75: return "speaker.wave.2"
        default: return "speaker.wave.3"
        }
    }
}
