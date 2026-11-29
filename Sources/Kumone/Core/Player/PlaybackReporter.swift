import Foundation
import os

@MainActor
final class PlaybackReporter {
    private struct Listening {
        let trackID: Int
        let sourceID: Int
        let session: String
        let renderedAtStart: TimeInterval
        var startRequest: Task<Void, Never>?
    }

    private static let log = Logger(subsystem: "im.missuo.Kumone", category: "scrobble")
    private var listening: Listening?
    private var requests: [UUID: Task<Void, Never>] = [:]

    var hasSession: Bool { listening != nil }
    var isWaitingForAudio: Bool { listening.map { $0.startRequest == nil } ?? false }
    var pendingRequests: [Task<Void, Never>] { Array(requests.values) }

    func begin(trackID: Int, sourceID: Int, session: String, at renderedDuration: TimeInterval) {
        listening = Listening(trackID: trackID, sourceID: sourceID, session: session,
                              renderedAtStart: renderedDuration)
    }

    func observeAudio(at renderedDuration: TimeInterval) {
        guard var listening, listening.startRequest == nil, renderedDuration > listening.renderedAtStart else { return }
        let trackID = listening.trackID
        let sourceID = listening.sourceID
        let session = listening.session
        listening.startRequest = send("startplay", seconds: 0) {
            try await NeteaseAPI.scrobbleStart(trackID: trackID, sourceID: sourceID, session: session)
        }
        self.listening = listening
    }

    func finish(at renderedDuration: TimeInterval) {
        // A short play can finish between two progress ticks.
        observeAudio(at: renderedDuration)
        guard let listening else { return }
        self.listening = nil
        let seconds = Int(max(0, renderedDuration - listening.renderedAtStart))
        guard seconds > 0 else { return }
        send("play", seconds: seconds) {
            // A fast skip can end before the independent start request returns.
            await listening.startRequest?.value
            try await NeteaseAPI.scrobbleFinish(trackID: listening.trackID, sourceID: listening.sourceID,
                                                seconds: seconds, session: listening.session)
        }
    }

    func discardSession() { listening = nil }

    @discardableResult
    private func send(_ action: String, seconds: Int, request: @escaping () async throws -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.requests.removeValue(forKey: id) }
            do {
                try await request()
                Self.log.notice("\(action, privacy: .public) seconds=\(seconds, privacy: .public) code=200")
            } catch is CancellationError {
                // The login can change while a song or an earlier request is in flight.
            } catch NeteaseAPIError.business(let code, _) {
                Self.log.error("\(action, privacy: .public) rejected code=\(code, privacy: .public)")
            } catch NeteaseAPIError.needLogin {
                Self.log.error("\(action, privacy: .public) requires login code=301")
            } catch NeteaseAPIError.http(let status) {
                Self.log.error("\(action, privacy: .public) failed HTTP \(status, privacy: .public)")
            } catch {
                let failure = error as NSError
                Self.log.error("\(action, privacy: .public) failed \(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
            }
        }
        requests[id] = task
        return task
    }
}
