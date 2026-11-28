import AppKit
import SwiftUI

extension BackgroundTrackNotice {
    func shouldPresent(_ change: PlaybackTrackChange, applicationIsActive: Bool,
                       floatingPlayerIsPresented: Bool) -> Bool {
        !applicationIsActive && !floatingPlayerIsPresented && allows(userInitiated: change.userInitiated)
    }
}

/// A passive overlay on the display the listener is using, including full-screen Spaces.
@MainActor
final class BackgroundTrackHUD: NSPanel {
    private var dismissal: Task<Void, Never>?
    private let host: NSHostingView<BackgroundTrackCard>

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(track: Track) {
        host = NSHostingView(rootView: BackgroundTrackCard(track: track))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 264, height: 60),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        host.sizingOptions = []
        contentView = host
    }

    func show(_ track: Track) {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        host.rootView = BackgroundTrackCard(track: track)
        let bounds = screen.visibleFrame
        setFrameTopLeftPoint(NSPoint(x: bounds.maxX - frame.width - 16, y: bounds.maxY - 12))
        orderFrontRegardless()

        // A quick second skip gets a full reading interval in the same panel.
        dismissal?.cancel()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        orderOut(nil)
    }
}

private struct BackgroundTrackCard: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: track.name)
                    .font(.system(size: 14, weight: .semibold))
                if !track.artistNames.isEmpty {
                    Text(verbatim: track.artistNames)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
