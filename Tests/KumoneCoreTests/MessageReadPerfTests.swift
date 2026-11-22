import Foundation
import Testing
@testable import KumoneCore

private final class MessageReadProtocol: URLProtocol, @unchecked Sendable {
    static let conversations = "/weapi/msg/private/users"
    static let history = "/weapi/msg/private/history"
    static let comments = "/weapi/v1/user/comments/1"
    static let counts = "/weapi/pl/count"

    private final class Script: @unchecked Sendable {
        let lock = NSLock()
        var replies: [String: [String]] = [:]
        var paths: [String] = []
    }

    private static let script = Script()

    static func configure(_ replies: [String: [String]]) -> NeteaseClient {
        script.lock.withLock {
            script.replies = replies
            script.paths = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        let client = NeteaseClient(configuration: configuration, persistsCookies: false)
        client.setCookies(["MUSIC_U": "synthetic-message-read-session"])
        return client
    }

    static var paths: [String] { script.lock.withLock { script.paths } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body = Self.script.lock.withLock {
            Self.script.paths.append(url.path)
            return Self.script.replies[url.path]?.isEmpty == false
                ? Self.script.replies[url.path]?.removeFirst() : nil
        }
        guard let body else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Bulk message reads", .serialized)
struct MessageReadPerfTests {
    private func page(_ peers: [(id: Int, unread: Int)], more: Bool) -> String {
        let rows = peers.map { peer in
            """
            {"fromUser":{"userId":\(peer.id)},"toUser":{"userId":1},
             "lastMsgTime":1700000000000,"newMsgCount":\(peer.unread)}
            """
        }
        return """
        {"code":200,"msgs":[\(rows.joined(separator: ","))],"more":\(more)}
        """
    }

    @Test(arguments: [false, true])
    func serverCountDecidesWhetherToScanPastTheFirstPage(deepScanNeeded: Bool) async throws {
        typealias API = MessageReadProtocol
        let first = page([(2, 2), (3, 1)], more: true)
        let history = #"{"code":200,"msgs":[],"more":false}"#
        let clear = #"{"code":200,"msg":0,"comment":0,"forward":0,"notice":0,"follow":2}"#
        let remaining = #"{"code":200,"msg":1,"comment":0,"forward":0,"notice":0,"follow":2}"#
        let client = API.configure([
            API.conversations: deepScanNeeded
                ? [first, page([(2, 0), (3, 0)], more: true), page([(4, 1)], more: false)]
                : [first],
            API.history: Array(repeating: history, count: deepScanNeeded ? 3 : 2),
            API.comments: [#"{"code":200,"comments":[],"more":false}"#],
            API.counts: deepScanNeeded ? [remaining, clear] : [clear],
        ])
        let session = try #require(client.authenticationFingerprint)
        let result: MessageCounts = try await NeteaseAPI.readAllMessages(ownerID: 1,
            counts: .init(msg: 3, comment: 1, forward: 0, notice: 0, follow: 2), session: session, using: client)

        #expect(result.messageTotal == 0 && result.follow == 2)
        let paths = API.paths
        let firstCheck = try #require(paths.firstIndex(of: API.counts))
        #expect(paths[..<firstCheck].filter { $0 == API.conversations }.count == 1)
        #expect(paths[..<firstCheck].filter { $0 == API.history }.count == 2)
        #expect(paths.filter { $0 == API.conversations }.count == (deepScanNeeded ? 3 : 1))
        #expect(paths.filter { $0 == API.history }.count == (deepScanNeeded ? 3 : 2))
        #expect(paths.filter { $0 == API.counts }.count == (deepScanNeeded ? 2 : 1))
        #expect(paths.filter { $0 == API.comments }.count == 1 && paths.last == API.counts)
    }
}
