import SwiftUI

/// Fixed rows keep every collection at the same coordinates, including pages
/// with a short title, no description, or fewer available actions.
struct SongCollectionHeader<Artwork: View, Metadata: View, Summary: View, Actions: View>: View {
    let title: String
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var metadata: () -> Metadata
    @ViewBuilder var summary: () -> Summary
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        SongCollectionHeaderLayout {
            artwork()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 30)
                    .help(title)
                    .accessibilityIdentifier("collection-header-title")
                metadata()
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 16)
                    .padding(.top, 6)
                summary()
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 20)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions()
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 32)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("song-collection-header")
    }
}

/// Move the same action views below the cover in a narrow column, preserving
/// the AppKit field editor and its selection across window resizes.
struct SongCollectionHeaderLayout: Layout {
    static func coverSide(for width: CGFloat) -> CGFloat { width >= 552 ? 112 : 76 }
    private static func contentHeight(for width: CGFloat) -> CGFloat { coverSide(for: width) == 112 ? 112 : 120 }
    static let topInset: CGFloat = 16
    static let bottomInset: CGFloat = 14

    /// Table and grid can reserve the exact height before their hosting view is attached.
    static func pageHeight(for viewportWidth: CGFloat) -> CGFloat {
        topInset + contentHeight(for: viewportWidth - 2 * Theme.Layout.contentInset) + bottomInset
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 552
        return CGSize(width: width, height: Self.contentHeight(for: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let side = Self.coverSide(for: bounds.width)
        let compact = side < 112
        let leading = side + (compact ? 12 : 16)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: side, height: side))
        subviews[1].place(at: CGPoint(x: bounds.minX + leading, y: bounds.minY), anchor: .topLeading,
                          proposal: .init(width: max(0, bounds.width - leading), height: 76))
        let actionLeading = compact ? 0 : leading
        subviews[2].place(at: CGPoint(x: bounds.minX + actionLeading, y: bounds.maxY - 32), anchor: .topLeading,
                          proposal: .init(width: max(0, bounds.width - actionLeading), height: 32))
    }
}

/// Library pages share the same grid; their category controls occupy the
/// description row instead of adding height above the first item.
struct SongCollectionPageHeading<Summary: View, Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    @ViewBuilder var summary: () -> Summary
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        SongCollectionHeader(title: title) {
            ZStack {
                Theme.accent.opacity(0.1)
                Image(systemName: systemImage)
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(Theme.accent)
            }
            .accessibilityHidden(true)
        } metadata: {
            Text(subtitle ?? "")
        } summary: {
            summary()
        } actions: {
            actions()
        }
    }
}

private extension EnvironmentValues {
    @Entry var collectionPrimaryWidth: CGFloat = 128
}

struct SongCollectionActionStyle: ButtonStyle {
    var prominent = false
    var iconOnly = false
    var width: CGFloat? = nil
    @Environment(\.collectionPrimaryWidth) private var primaryWidth
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, iconOnly ? 0 : 12)
            .frame(width: iconOnly ? 32 : width.map { min($0, primaryWidth) }, height: 32)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(prominent ? Theme.accent : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .animation(AppAnimation.quick, value: configuration.isPressed)
    }
}

/// Every action owns a fixed slot. Missing controls reserve the same space so
/// switching collection types never moves another button or the search editor.
struct SongCollectionActionRow<Primary: View, Secondary: View, Tertiary: View, Search: View>: View {
    var searchWidth: CGFloat = 180
    @ViewBuilder var primary: () -> Primary
    @ViewBuilder var secondary: () -> Secondary
    @ViewBuilder var tertiary: () -> Tertiary
    @ViewBuilder var search: () -> Search

    var body: some View {
        GeometryReader { proxy in
            let primaryWidth: CGFloat = proxy.size.width < 416 ? 96 : 128
            HStack(spacing: 8) {
                primary()
                    .environment(\.collectionPrimaryWidth, primaryWidth)
                    .frame(width: primaryWidth, height: 32, alignment: .leading)
                secondary().frame(width: 32, height: 32)
                tertiary().frame(width: 32, height: 32)
                Spacer(minLength: 0)
                search().frame(width: min(searchWidth, max(0, proxy.size.width - primaryWidth - 96)), height: 32)
            }
        }
        .frame(height: 32)
    }
}

private struct CollectionPlaybackHint: ViewModifier {
    @ObservedObject private var shortcuts = ShortcutManager.shared

    func body(content: Content) -> some View {
        let binding = shortcuts.shortcut(for: .playCurrentPlaylist)
        let title = String(localized: "播放当前歌单")
        let hint = binding.key.isEmpty ? title : "\(title)  \(binding.displayString)"
        content
            .controlHint(hint)
            .accessibilityHint(hint)
    }
}

extension View {
    func songCollectionHeaderPadding() -> some View {
        padding(.horizontal, Theme.Layout.contentInset)
            .padding(.top, SongCollectionHeaderLayout.topInset)
            .padding(.bottom, SongCollectionHeaderLayout.bottomInset)
    }

    func collectionPlaybackHint() -> some View {
        modifier(CollectionPlaybackHint())
    }
}
