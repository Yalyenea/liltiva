import Foundation

/// Local checkpoints write one complete session. Pre-session files are read only
/// for migration; their queue is never written alongside the current format.
struct PlaybackState: Codable {
    let session: PlaybackSession?
    let recentContexts: [PlayContext]?
    /// The offline filter describes this device's library. A remote playback
    /// session carries the resulting track list but resolves its own sources.
    let preferLocalAudio: Bool
    let legacy: Legacy?

    struct Legacy: Decodable {
        let queue: [Track]
        let currentID: Int?
        let shuffle: Bool
        let queueOrder: String?
    }

    init(session: PlaybackSession?, recentContexts: [PlayContext], preferLocalAudio: Bool = false) {
        self.session = session
        self.recentContexts = recentContexts
        self.preferLocalAudio = preferLocalAudio
        legacy = nil
    }

    private enum CodingKeys: String, CodingKey {
        case session, recentContexts, preferLocalAudio, queue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try container.decodeIfPresent(PlaybackSession.self, forKey: .session)
        recentContexts = try container.decodeIfPresent([PlayContext].self, forKey: .recentContexts)
        preferLocalAudio = try container.decodeIfPresent(Bool.self, forKey: .preferLocalAudio) ?? false
        legacy = session == nil && container.contains(.queue) ? try Legacy(from: decoder) : nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(session, forKey: .session)
        try container.encodeIfPresent(recentContexts, forKey: .recentContexts)
        if preferLocalAudio { try container.encode(true, forKey: .preferLocalAudio) }
    }
}
