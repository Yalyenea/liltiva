import SwiftUI

/// One text layout preserves readable names when a collaboration has many
/// artists. Separate buttons would each compress to a letter or two.
struct ArtistLinks: View {
    let artists: [ArtistRef]
    var font: Font = .system(size: 11.5)
    var color: Color = .secondary
    let onOpenArtist: (Int) -> Void

    private var names: String {
        artists.filter { !$0.name.isEmpty }.map(\.name).joined(separator: " / ")
    }

    private var linkedNames: AttributedString {
        var result = AttributedString()
        for artist in artists where !artist.name.isEmpty {
            if !result.characters.isEmpty { result.append(AttributedString(" / ")) }
            var name = AttributedString(artist.name)
            if artist.id > 0 { name.link = URL(string: "liltiva://artist/\(artist.id)") }
            result.append(name)
        }
        return result
    }

    @ViewBuilder var body: some View {
        if artists.count <= 1 {
            // A single artist needs one hit target. Rich text would build and
            // measure an attributed link for every newly visible song.
            let artist = artists.first
            let label = Text(verbatim: artist?.name ?? "")
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
            if let artist, artist.id > 0, !artist.name.isEmpty {
                Button { onOpenArtist(artist.id) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityRemoveTraits(.isButton)
                    .accessibilityAddTraits(.isLink)
                    .help(artist.name)
            } else if let artist {
                label.help(artist.name)
            } else {
                label
            }
        } else {
            multipleArtists
        }
    }

    private var multipleArtists: some View {
        Text(linkedNames)
            .font(font)
            .foregroundStyle(color)
            .tint(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(names)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "liltiva", url.host == "artist",
                      let id = Int(url.lastPathComponent), id > 0 else { return .discarded }
                onOpenArtist(id)
                return .handled
            })
    }
}
