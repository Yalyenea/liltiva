import SwiftUI

struct InstrumentalNowPlayingView<AlbumPresentation: View>: View {
    let track: Track
    let credits: ParsedLyrics.Instrumental
    let size: CGSize
    let showsTurntable: Bool
    let onOpenDestination: (Destination) -> Void
    @ViewBuilder let albumPresentation: (CGFloat) -> AlbumPresentation

    var body: some View {
        let wide = size.width >= 680 && size.width > size.height
        let width = max(0, min(960, size.width - (wide ? 80 : 40)))
        // The turntable includes its tonearm above the disc. Reserve that
        // height before sizing the artwork in a short, stacked window.
        let stageHeight = showsTurntable ? 1.24 : 1.0
        let stageWidth = showsTurntable ? 1.16 : 1.28
        let artworkSize = max(64, min(360, width * (wide ? 0.48 : 0.91) / stageWidth,
                                      (size.height - (wide ? 42 : 165)) / stageHeight))
        Group {
            if wide {
                HStack(spacing: min(64, width * 0.062)) {
                    artwork(artworkSize)
                    details(centered: false)
                        .frame(maxWidth: 380, alignment: .leading)
                }
            } else {
                VStack(spacing: size.height > 460 ? 26 : 14) {
                    artwork(artworkSize)
                    details(centered: true)
                }
            }
        }
        .frame(maxWidth: width)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("instrumental-now-playing")
    }

    @ViewBuilder
    private func artwork(_ side: CGFloat) -> some View {
        if showsTurntable {
            albumPresentation(side)
        } else {
            // Leave the LP partly visible behind its sleeve. The exposed
            // grooves frame the actual cover without adding a second image.
            ZStack(alignment: .leading) {
                VinylRecordView(artworkImage: nil, size: side * 0.94)
                    .offset(x: side * 0.32)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                albumPresentation(side)
            }
            .frame(width: side * 1.28, height: side, alignment: .leading)
        }
    }

    private func details(centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            Text("纯音乐")
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.72))
            Text(verbatim: track.name)
                .font(.system(size: centered ? 28 : 38, weight: .medium, design: .serif))
                .foregroundStyle(.white)
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(2)
                .help(track.name)
                .padding(.top, centered ? 5 : 10)
            if credits.composer != nil || track.artists.contains(where: { !$0.name.isEmpty }) {
                HStack(spacing: 8) {
                    if let composer = credits.composer {
                        Text("作曲").foregroundStyle(.white.opacity(0.65))
                        Text(verbatim: composer)
                            .lineLimit(1)
                            .help(composer)
                    } else {
                        Text("歌手").foregroundStyle(.white.opacity(0.65))
                        ArtistLinks(artists: track.artists, font: .system(size: 14),
                                    color: .white.opacity(0.9)) { id in
                            onOpenDestination(.artist(id))
                        }
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.top, centered ? 5 : 8)
            }
            InstrumentalPlaybackTime()
                .padding(.top, centered ? 12 : 23)
        }
    }
}

/// Keep clock ticks local to the time label. The persistent player bar owns
/// seeking, so reading the position here does not add a second scrubber.
private struct InstrumentalPlaybackTime: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var clock = PlayerService.shared.clock

    var body: some View {
        HStack(spacing: 7) {
            Text(verbatim: Formatters.duration(clock.progress))
                .foregroundStyle(.white.opacity(0.85))
            if player.duration > 0 {
                Text(verbatim: "/")
                Text(verbatim: Formatters.duration(player.duration))
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.white.opacity(0.65))
        .accessibilityElement(children: .combine)
    }
}
