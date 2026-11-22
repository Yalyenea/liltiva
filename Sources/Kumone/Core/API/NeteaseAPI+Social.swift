import Foundation

extension NeteaseAPI {
    /// Social data belongs to a particular login, including renewed logins to
    /// the same account. Reject late results before any view can display them.
    private static func socialRequest<T: Decodable>(_ type: T.Type, _ path: String,
        _ payload: [String: Any] = [:], using client: NeteaseClient = .shared,
        expectedSession: String? = nil) async throws -> T {
        guard let session = client.authenticationFingerprint else { throw NeteaseAPIError.needLogin }
        let data = try await client.weapi(path, payload, expectedAuthentication: expectedSession ?? session)
        guard session == client.authenticationFingerprint else { throw CancellationError() }
        return try client.decoded(type, from: data)
    }

    static func userOverview(uid: Int, using client: NeteaseClient = .shared) async throws -> UserOverview {
        try await socialRequest(UserOverview.self, "/v1/user/detail/\(uid)", using: client)
    }

    static func socialUsers(uid: Int, followers: Bool, cursor: Int?, using client: NeteaseClient = .shared) async throws -> SocialPage<UserProfile> {
        struct Response: Decodable { let follow: [UserProfile]?; let followeds: [UserProfile]?; let more: Bool }
        let offset = cursor ?? 0, limit = 30
        let path = followers ? "/user/getfolloweds/\(uid)" : "/user/getfollows/\(uid)"
        let response = try await socialRequest(Response.self, path,
            ["userId": uid, "offset": offset, "limit": limit, "order": true, "time": "0", "getcounts": "true"], using: client)
        let items = followers ? response.followeds : response.follow
        guard let items else { throw NeteaseAPIError.decoding("Missing user list") }
        return .init(items: items, nextCursor: response.more && !items.isEmpty ? offset + items.count : nil)
    }

    static func socialPlaylists(uid: Int, cursor: Int?, using client: NeteaseClient = .shared) async throws -> SocialPage<PlaylistSummary> {
        let offset = cursor ?? 0
        let response = try await socialRequest(UserPlaylistsResponse.self, "/user/playlist",
            ["uid": uid, "offset": offset, "limit": 60, "includeVideo": false], using: client)
        return .init(items: response.playlist,
                     nextCursor: response.more == true && !response.playlist.isEmpty ? offset + response.playlist.count : nil)
    }

    static func socialEvents(uid: Int?, cursor: Int?, using client: NeteaseClient = .shared) async throws -> SocialPage<SocialEvent> {
        struct Response: Decodable { let events: [SocialEvent]?; let event: [SocialEvent]?; let more: Bool; let lasttime: Int }
        let payload: [String: Any] = uid != nil
            ? ["time": cursor ?? -1, "limit": 30, "getcounts": true, "total": false, "fromRN": "true"]
            : ["lasttime": cursor ?? -1, "pagesize": 30]
        let path = uid.map { "/event/get/\($0)" } ?? "/v1/event/get"
        let response = try await socialRequest(Response.self, path, payload, using: client)
        guard let items = uid != nil ? response.events : response.event else { throw NeteaseAPIError.decoding("Missing events") }
        return .init(items: items, nextCursor: response.more && !items.isEmpty ? response.lasttime : nil)
    }

    static func privateConversations(ownerID: Int, cursor: Int?, limit: Int = 30, using client: NeteaseClient = .shared,
                                     expectedSession: String? = nil) async throws -> SocialPage<PrivateConversation> {
        struct Response: Decodable { let msgs: [PrivateConversationRecord]; let more: Bool }
        let offset = cursor ?? 0
        let response = try await socialRequest(Response.self, "/msg/private/users",
            ["offset": offset, "limit": limit, "total": "true"], using: client, expectedSession: expectedSession)
        return .init(items: try response.msgs.map { try $0.conversation(ownerID: ownerID) },
                     nextCursor: response.more && !response.msgs.isEmpty ? offset + response.msgs.count : nil)
    }

    static func privateHistory(uid: Int, cursor: Int?, using client: NeteaseClient = .shared,
                               expectedSession: String? = nil) async throws -> SocialPage<PrivateMessage> {
        struct Response: Decodable { let msgs: [PrivateMessage]; let more: Bool }
        // Opening the latest page with time=-1 also marks the conversation read.
        // Older pages retain their timestamp cursor.
        let response = try await socialRequest(Response.self, "/msg/private/history",
            ["userId": uid, "time": cursor ?? -1, "limit": 30, "total": "true"], using: client, expectedSession: expectedSession)
        return .init(items: response.msgs, nextCursor: response.more ? response.msgs.map { Int($0.time) }.min() : nil)
    }

    static func commentMessages(uid: Int, cursor: Int?, using client: NeteaseClient = .shared,
                                expectedSession: String? = nil) async throws -> SocialPage<SocialNotification> {
        struct Response: Decodable { let comments: [CommentNotification]; let more: Bool }
        let response = try await socialRequest(Response.self, "/v1/user/comments/\(uid)",
            ["uid": uid, "beforeTime": cursor ?? -1, "limit": 30, "total": "true"], using: client, expectedSession: expectedSession)
        return .init(items: try response.comments.map { try $0.notification() },
                     nextCursor: response.more ? response.comments.map { Int($0.time) }.min() : nil)
    }

    static func mentionMessages(cursor: Int?, using client: NeteaseClient = .shared,
                                expectedSession: String? = nil) async throws -> SocialPage<SocialNotification> {
        struct Response: Decodable { let forwards: [MentionNotification]; let more: Bool }
        let offset = cursor ?? 0
        let response = try await socialRequest(Response.self, "/forwards/get",
            ["offset": offset, "limit": 30, "total": "true"], using: client, expectedSession: expectedSession)
        return .init(items: try response.forwards.map { try $0.notification() },
                     nextCursor: response.more && !response.forwards.isEmpty ? offset + response.forwards.count : nil)
    }

    static func noticeMessages(cursor: Int?, using client: NeteaseClient = .shared,
                               expectedSession: String? = nil) async throws -> SocialPage<SocialNotification> {
        struct Response: Decodable { let notices: [NoticeNotification]; let more: Bool; let lastTime: Int }
        let response = try await socialRequest(Response.self, "/msg/notices", ["time": cursor ?? -1, "limit": 30],
                                               using: client, expectedSession: expectedSession)
        return .init(items: try response.notices.map { try $0.notification() },
                     nextCursor: response.more && !response.notices.isEmpty ? response.lastTime : nil)
    }

    static func messageCounts(using client: NeteaseClient = .shared,
                              expectedSession: String? = nil) async throws -> MessageCounts {
        try await socialRequest(MessageCounts.self, "/pl/count", using: client, expectedSession: expectedSession)
    }

    static func readAllMessages(ownerID: Int, counts: MessageCounts, session: String,
                                using client: NeteaseClient = .shared) async throws -> MessageCounts {
        async let stoppedEarly = counts.msg > 0
            ? readPrivateConversations(ownerID: ownerID, unreadHint: counts.msg, session: session, client: client)
            : false
        // Open independent categories together, using the same first pages as the web message center.
        async let comments = counts.comment > 0 ? attemptRead(session: session, client: client) {
            try await commentMessages(uid: ownerID, cursor: nil, using: client, expectedSession: session)
        } : nil
        async let mentions = counts.forward > 0 ? attemptRead(session: session, client: client) {
            try await mentionMessages(cursor: nil, using: client, expectedSession: session)
        } : nil
        async let notices = counts.notice > 0 ? attemptRead(session: session, client: client) {
            try await noticeMessages(cursor: nil, using: client, expectedSession: session)
        } : nil
        let (scanStoppedEarly, _, _, _) = try await (stoppedEarly, comments, mentions, notices)

        let confirmed = try await messageCounts(using: client, expectedSession: session)
        guard scanStoppedEarly, confirmed.msg > 0 else { return confirmed }
        // The count is a hint. A remaining badge can mean older unread threads,
        // so restart from the first page in case reading changed their order.
        _ = try await readPrivateConversations(ownerID: ownerID, unreadHint: nil, session: session, client: client)
        return try await messageCounts(using: client, expectedSession: session)
    }

    private static func readPrivateConversations(ownerID: Int, unreadHint: Int?, session: String,
                                                  client: NeteaseClient) async throws -> Bool {
        var cursor: Int?
        var unreadPeers: [Int] = []
        var seen: Set<Int> = []
        var unreadRemaining = unreadHint
        var stoppedEarly = false
        // Collect before reading so a changed order cannot shift a thread across offsets.
        repeat {
            guard let page = try await attemptRead(session: session, client: client, {
                try await privateConversations(ownerID: ownerID, cursor: cursor, limit: 50,
                                               using: client, expectedSession: session)
            }) else { break }
            let newConversations = page.items.filter { seen.insert($0.id).inserted }
            guard !newConversations.isEmpty else { break }
            for conversation in newConversations where conversation.unread > 0 {
                unreadPeers.append(conversation.id)
                if let remaining = unreadRemaining { unreadRemaining = max(0, remaining - conversation.unread) }
            }
            cursor = page.nextCursor
            stoppedEarly = cursor != nil && unreadRemaining == 0
        } while cursor != nil && !stoppedEarly

        try await withThrowingTaskGroup(of: Void.self) { group in
            // Keep at most four requests in flight even with a long unread list.
            for (index, peer) in unreadPeers.enumerated() {
                if index >= 4 { _ = try await group.next() }
                group.addTask {
                    _ = try await attemptRead(session: session, client: client) {
                        try await privateHistory(uid: peer, cursor: nil, using: client, expectedSession: session)
                    }
                }
            }
            try await group.waitForAll()
        }
        return stoppedEarly
    }

    private static func attemptRead<T>(session: String, client: NeteaseClient,
                                       _ request: () async throws -> T) async throws -> T? {
        // A failed category or thread should not prevent reading the rest. The
        // caller verifies the resulting badges against the server after all requests.
        try Task.checkCancellation()
        guard client.authenticationFingerprint == session else { throw CancellationError() }
        do {
            return try await request()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
