import Foundation
import Testing
@testable import KumoneCore

struct InstrumentalLyricsTests {
    @Test func markerAndCreditsIdentifyTheRecordingAndRetainItsComposers() throws {
        let lrc = """
        [00:00.00]作词 : 无
        [00:00.30] 作曲：Rei
        [00:00.40]作曲：Min
        [00:00.50]作曲：Rei
        [00:00.60]编曲：Aya
        [00:00.70]
        [00:01.00]纯音乐，请欣赏
        """
        let lyrics = try parse(lrc: lrc)
        #expect(lyrics.isInstrumental)
        #expect(lyrics.instrumental?.composer == "Rei / Min")
        #expect(lyrics.lines.isEmpty)
    }

    @Test func missingComposerLeavesTheRecordingUncredited() throws {
        let lyrics = try parse(lrc: "[00:00]作曲 : 无\n[00:03]纯音乐, 请欣赏")
        #expect(lyrics.isInstrumental)
        #expect(lyrics.instrumental?.composer == nil)
    }

    @Test func standaloneMarkerCanUseAComposerFromStructuredCredits() throws {
        let metadata = #"{"t":0,"c":[{"tx":"作曲："},{"tx":"Rei"}]}"#
        let lyrics = try parse(lrc: "纯音乐，请您欣赏", yrc: metadata)
        #expect(lyrics.instrumental?.composer == "Rei")
    }

    @Test func unavailableLyricsAndOrdinaryWordsAreDistinctFromAnInstrumental() throws {
        for json in ["{}", #"{"nolyric":true}"#, #"{"uncollected":true}"#] {
            let response = try JSONDecoder().decode(LyricResponse.self, from: Data(json.utf8))
            #expect(!LyricsParser.parse(response).isInstrumental)
        }
        for lrc in ["", "[00:00]作曲：Someone", "[00:00]这是纯音乐，请欣赏",
                    "[00:00]纯音乐，请欣赏\n[00:02]We sing together",
                    "[00:00]纯音乐，请欣赏\nWe sing together"] {
            #expect(try !parse(lrc: lrc).isInstrumental)
        }
    }

    @Test func wordTimedTranscriptionCanConfirmOrContradictTheMarker() throws {
        let marked = try parse(yrc: "[0,1000](0,1000,0)纯音乐，请欣赏")
        #expect(marked.isInstrumental)
        let sung = try parse(lrc: "[00:00]纯音乐，请欣赏", yrc: "[0,1000](0,1000,0)Hello")
        #expect(!sung.isInstrumental)
        #expect(sung.lines.map(\.text) == ["Hello"])
    }

    private func parse(lrc: String? = nil, yrc: String? = nil) throws -> ParsedLyrics {
        var body: [String: [String: String]] = [:]
        if let lrc { body["lrc"] = ["lyric": lrc] }
        if let yrc { body["yrc"] = ["lyric": yrc] }
        let data = try JSONEncoder().encode(body)
        return LyricsParser.parse(try JSONDecoder().decode(LyricResponse.self, from: data))
    }
}
