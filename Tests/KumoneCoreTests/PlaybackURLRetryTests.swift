import Foundation
import Testing
@testable import KumoneCore

private final class PlaybackURLProtocol: URLProtocol, @unchecked Sendable {
    enum Outcome {
        case failure(URLError.Code)
        case response(status: Int = 200, body: String)
    }

    private final class Script: @unchecked Sendable {
        let lock = NSLock()
        var outcomes: [Outcome] = []
        var calls = 0
    }

    private static let script = Script()

    static func configure(_ outcomes: [Outcome]) -> NeteaseClient {
        script.lock.withLock {
            script.outcomes = outcomes
            script.calls = 0
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return NeteaseClient(configuration: configuration, persistsCookies: false)
    }

    static var calls: Int { script.lock.withLock { script.calls } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let outcome = Self.script.lock.withLock {
            Self.script.calls += 1
            return Self.script.outcomes.isEmpty ? .failure(.badServerResponse) : Self.script.outcomes.removeFirst()
        }
        switch outcome {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .response(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@Suite("Playback URL retry", .serialized)
struct PlaybackURLRetryTests {
    private static let playable = #"{"code":200,"data":[{"id":7,"url":"https://cdn.example/7.mp3","level":"standard"}]}"#

    @Test(arguments: [
        PlaybackURLProtocol.Outcome.failure(.networkConnectionLost),
        .failure(.timedOut),
        .response(status: 503, body: "")
    ])
    fileprivate func retriesTransientFailureOnce(outcome: PlaybackURLProtocol.Outcome) async throws {
        let client = PlaybackURLProtocol.configure([outcome, .response(body: Self.playable)])
        let source = try await NeteaseAPI.playbackURL(id: 7, level: "standard", using: client, retryDelay: .zero)
        #expect(source?.url == "https://cdn.example/7.mp3")
        #expect(PlaybackURLProtocol.calls == 2)
    }

    @Test func reportsTheFailureWhenTheRetryAlsoFails() async {
        let client = PlaybackURLProtocol.configure([.failure(.timedOut), .response(status: 503, body: "")])
        do {
            _ = try await NeteaseAPI.playbackURL(id: 7, level: "standard", using: client, retryDelay: .zero)
            Issue.record("Expected the final HTTP error")
        } catch NeteaseAPIError.http(let status) {
            #expect(status == 503)
        } catch {
            Issue.record(error)
        }
        #expect(PlaybackURLProtocol.calls == 2)
    }

    @Test func fallsBackToStandardWhenTheRequestedQualityIsUnavailable() async throws {
        let client = PlaybackURLProtocol.configure([
            .response(body: #"{"code":200,"data":[{"id":7,"url":null}]}"#),
            .response(body: Self.playable)
        ])
        let source = try await NeteaseAPI.playbackURL(id: 7, level: "hires", using: client, retryDelay: .zero)
        #expect(source?.level == "standard")
        #expect(PlaybackURLProtocol.calls == 2)
    }

    @Test func cancellingPreparationPreventsTheRetryAndQualityFallback() async throws {
        let client = PlaybackURLProtocol.configure([.failure(.timedOut), .response(body: Self.playable)])
        let preparation = Task {
            try await NeteaseAPI.playbackURL(id: 7, level: "hires", using: client, retryDelay: .seconds(5))
        }
        for _ in 0..<200 where PlaybackURLProtocol.calls == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        preparation.cancel()
        await #expect(throws: CancellationError.self) { _ = try await preparation.value }
        #expect(PlaybackURLProtocol.calls == 1)
    }

    @Test(arguments: [
        PlaybackURLProtocol.Outcome.failure(.notConnectedToInternet),
        .response(body: #"{"code":-460,"message":"Request refused"}"#)
    ])
    fileprivate func doesNotRetryOfflineOrAServiceRefusal(outcome: PlaybackURLProtocol.Outcome) async {
        let client = PlaybackURLProtocol.configure([outcome, .response(body: Self.playable)])
        await #expect(throws: (any Error).self) {
            _ = try await NeteaseAPI.playbackURL(id: 7, level: "standard", using: client, retryDelay: .zero)
        }
        #expect(PlaybackURLProtocol.calls == 1)
    }
}
