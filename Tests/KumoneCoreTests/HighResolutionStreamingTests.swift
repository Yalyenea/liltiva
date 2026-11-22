import AVFoundation
import Foundation
import Testing
import Darwin
@testable import KumoneCore

/// A cold network source whose tail is withheld until the test has heard from
/// the decoder. Fast localhost transfers alone cannot prove progressive startup.
private final class GatedAudioServer: @unchecked Sendable {
    private let socketFD: Int32
    private let tail = DispatchSemaphore(value: 0)
    private let gateCount: Int
    let url: URL

    init(data: Data, cuts: [Int]? = nil) throws {
        let cuts = cuts ?? [min(data.count / 2, 262_144)]
        gateCount = cuts.count
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0, listen(fd, 1) == 0 else { close(fd); throw POSIXError(.EIO) }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &size) }
        }
        socketFD = fd
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/cold.flac")!
        let gate = tail
        DispatchQueue.global().async {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            var yes: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var request = [UInt8](repeating: 0, count: 8192)
            guard read(client, &request, request.count) > 0 else { return }
            func send(_ bytes: Data) {
                bytes.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let n = write(client, raw.baseAddress! + offset, raw.count - offset)
                        if n <= 0 { return }
                        offset += n
                    }
                }
            }
            send(Data("HTTP/1.1 200 OK\r\nContent-Type: audio/flac\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n".utf8))
            var start = 0
            for end in cuts + [data.count] {
                send(data.subdata(in: start..<end))
                start = end
                if end < data.count, gate.wait(timeout: .now() + 15) != .success { return }
            }
        }
    }
    func releaseTail() { tail.signal() }
    func stop() {
        for _ in 0..<gateCount { tail.signal() }
        shutdown(socketFD, SHUT_RDWR)
        close(socketFD)
    }
}

@Suite("High-resolution progressive startup", .serialized)
struct HighResolutionStreamingTests {
    @Test(arguments: [4, 12]) @MainActor
    func underrunWaitsForAReserveAndKeepsThePlaybackClockStill(seconds: Int) async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".tmp/stream-underrun-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let caf = try Fixtures.writeCAF(seconds: Double(seconds), sampleRate: 96_000, channels: 2,
                                       name: "underrun-\(seconds)") { frame in
            Float(sin(Double(frame) * 0.047) * 0.25 + sin(Double(frame) * 0.113) * 0.1)
        }
        let flac = try ProgressiveLoaderFLACTests.flacFixture(from: caf, name: "underrun-\(seconds)")
        let payload = try Data(contentsOf: flac)
        // Withhold the transfer after roughly two seconds of audio, then
        // deliver only one more second before allowing the rest through.
        let server = try GatedAudioServer(data: payload,
            cuts: [payload.count * 2 / seconds, payload.count * 3 / seconds])
        defer { server.stop() }
        let engine = PlaybackEngine()
        engine.outputVolume = 0
        var events: [PlaybackEngineEvent] = []
        let consumer = Task { @MainActor in
            for await event in engine.events { events.append(event) }
        }
        defer { consumer.cancel(); engine.stop() }
        func wait(_ predicate: () -> Bool) async throws -> Bool {
            let deadline = Date().addingTimeInterval(Double(seconds) + 5)
            while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
            return predicate()
        }
        func resumeCount() -> Int {
            events.filter { if case .streamResumed = $0 { return true }; return false }.count
        }
        engine.startStreaming(from: server.url, formatHint: "flac",
                              writingTo: root.appendingPathComponent("audio.part"), preserveSampleRate: true)
        engine.play(from: 0)
        try #require(try await wait { events.contains { if case .streamStalled = $0 { return true }; return false } })
        let stalledPosition = engine.position
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(engine.position - stalledPosition) < 0.05, "buffering must not advance the song clock")
        let resumes = resumeCount()
        server.releaseTail()
        try #require(try await wait { engine.scheduledBufferCount > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(resumeCount() == resumes, "one short fragment must not immediately restart a stalled stream")
        #expect(abs(engine.position - stalledPosition) < 0.05)
        server.releaseTail()
        #expect(try await wait { events.contains { if case .finished = $0 { return true }; return false } })
        #expect(resumeCount() == resumes + 1)
        #expect(!events.contains { if case .streamFailed = $0 { return true }; return false })
        #expect(abs(engine.position - Double(seconds)) < 0.1)
    }

    @Test(arguments: [96_000.0, 192_000.0])
    func decodesOriginalRateBeforeDownloadCompletes(rate: Double) throws {
        // Several frequencies retain enough encoded data that withholding the
        // second half really separates first audio from download completion.
        let caf = try Fixtures.writeCAF(seconds: 8, sampleRate: rate, channels: 2,
                                        name: "progressive-hires-\(Int(rate))") { frame in
            Float(sin(Double(frame) * 0.047) * 0.25 + sin(Double(frame) * 0.113) * 0.1)
        }
        let flac = try ProgressiveLoaderFLACTests.flacFixture(from: caf, name: "progressive-hires-\(Int(rate))")
        let payload = try Data(contentsOf: flac)
        let server = try GatedAudioServer(data: payload)
        defer { server.stop() }
        let queue = DispatchQueue(label: "hires-stream-test")
        let loader = ProgressiveLoader(remoteURL: server.url, formatHint: "flac",
            partURL: Fixtures.dir.appendingPathComponent("hires-\(Int(rate)).part"),
            output: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!,
            queue: queue, preserveSampleRate: true)
        final class Result: @unchecked Sendable {
            var rate: Double = 0
            var frames: Int64 = 0
            var mirrored = false
            var error: Error?
            var formatArrived = false
            var bufferBeforeFormat = false
        }
        let result = Result()
        let first = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        loader.onFormat = { format in result.rate = format.sampleRate; result.formatArrived = true }
        loader.onBuffer = { buffer in
            if !result.formatArrived { result.bufferBeforeFormat = true }
            if result.frames == 0 { first.signal() }
            result.frames += Int64(buffer.frameLength)
        }
        loader.onMirrorCompleted = { _ in result.mirrored = true }
        loader.onError = { error in result.error = error; first.signal(); completed.signal() }
        loader.onCompleted = { completed.signal() }
        loader.start()
        defer { loader.cancel() }
        #expect(first.wait(timeout: .now() + 10) == .success)
        queue.sync {
            #expect(result.error == nil)
            #expect(result.frames > 0)
            #expect(result.rate == rate)
            #expect(!result.bufferBeforeFormat)
            #expect(!result.mirrored, "first audio must not wait for the complete file")
        }
        server.releaseTail()
        #expect(completed.wait(timeout: .now() + 10) == .success)
        queue.sync {
            #expect(result.error == nil)
            #expect(result.mirrored)
            #expect(result.frames == Int64(rate * 8))
        }
    }
}
