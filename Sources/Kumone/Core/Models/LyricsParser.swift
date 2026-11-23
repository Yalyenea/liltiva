import Foundation

/// One timed word (or short run) inside a verbatim (yrc) lyric line.
struct LyricWord: Hashable {
    let text: String
    let start: TimeInterval
    let duration: TimeInterval
    var end: TimeInterval { start + duration }
}

struct LyricLine: Identifiable, Hashable {
    let id: Int
    let time: TimeInterval
    let text: String
    var translation: String?
    var romaji: String?
    /// Base text split so each reading sits over the kanji it belongs to.
    /// Nil when there is nothing to annotate.
    var furigana: [RubySegment]?
    /// Per-word timings for karaoke highlighting; nil when only line-level
    /// (lrc) timing is available.
    var words: [LyricWord]?
}

struct ParsedLyrics: Hashable {
    struct Instrumental: Hashable {
        let composer: String?
    }

    var lines: [LyricLine] = []
    var instrumental: Instrumental?
    var contributor: String?
    var translationContributor: String?

    var isInstrumental: Bool { instrumental != nil }
    var isEmpty: Bool { lines.isEmpty }

    /// Index of the active line for a playback position.
    func activeIndex(at time: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, result: Int? = nil
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

enum LyricsParser {
    /// Parses an LRC body into (time, text) pairs. Handles multiple timestamps
    /// per line and both `.` / `:` millisecond separators.
    static func parseLRC(_ lrc: String) -> [(time: TimeInterval, text: String)] {
        var result: [(TimeInterval, String)] = []
        let timeTag = #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let matches = line.matches(of: timeTag)
            guard !matches.isEmpty else { continue }
            guard let lastMatch = matches.last else { continue }
            let content = String(line[lastMatch.range.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            for match in matches {
                let min = Double(match.output.1) ?? 0
                let sec = Double(match.output.2) ?? 0
                var frac = 0.0
                if let msStr = match.output.3, let ms = Double(msStr) {
                    frac = ms / pow(10, Double(msStr.count))
                }
                result.append((min * 60 + sec + frac, content))
            }
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// Parses NetEase verbatim `yrc` lyrics: each content line is
    /// `[lineStartMs,lineDurMs](wStartMs,wDurMs,0)word(...)word…`. JSON metadata
    /// (credits) lines at the top don't match the `[num,num]` head and are
    /// skipped.
    static func parseYRC(_ yrc: String) -> [LyricLine] {
        let lineTag = #/^\[(\d+),(\d+)\]/#
        let wordTag = #/\((\d+),(\d+),\d+\)([^(]*)/#
        var lines: [LyricLine] = []
        var idx = 0
        for raw in yrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let head = line.firstMatch(of: lineTag) else { continue }
            let lineStart = (Double(head.output.1) ?? 0) / 1000
            var words: [LyricWord] = []
            var text = ""
            for w in line.matches(of: wordTag) {
                let start = (Double(w.output.1) ?? 0) / 1000
                let duration = (Double(w.output.2) ?? 0) / 1000
                let piece = String(w.output.3)
                words.append(LyricWord(text: piece, start: start, duration: duration))
                text += piece
            }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !words.isEmpty else { continue }
            lines.append(LyricLine(id: idx, time: lineStart, text: trimmed, words: words))
            idx += 1
        }
        return lines
    }

    static func parse(_ response: LyricResponse) -> ParsedLyrics {
        var out = ParsedLyrics()
        out.contributor = response.lyricUser?.nickname
        out.translationContributor = response.transUser?.nickname

        let raw = response.lrc?.lyric ?? ""
        var main = parseLRC(raw)
        let yrc = response.yrc?.lyric ?? ""
        let yrcLines = parseYRC(yrc)
        // A missing transcription and an explicitly instrumental recording have
        // different presentations. Check both transcriptions for sung lines.
        if raw.contains("纯音乐") || yrcLines.contains(where: { isInstrumentalMarker($0.text) }) {
            let untimedLines = raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.hasPrefix("[") && !$0.hasPrefix("{") }
            if let instrumental = instrumentalCredits(in: main.map(\.text) + yrcLines.map(\.text) + untimedLines,
                                                       metadata: [raw, yrc]) {
                out.instrumental = instrumental
                return out
            }
        }
        main.removeAll { $0.text.range(of: #"^作(词|曲)\s*[:：]\s*无$"#, options: .regularExpression) != nil }

        var lines = main.enumerated().map { idx, pair in
            LyricLine(id: idx, time: pair.time, text: pair.text)
        }
        // Prefer verbatim (word-by-word) lines when the song has them.
        if !yrcLines.isEmpty { lines = yrcLines }

        func merge(_ body: String?, into keyPath: WritableKeyPath<LyricLine, String?>) {
            guard let body, !body.isEmpty else { return }
            let secondary = parseLRC(body).filter { !$0.text.isEmpty }
            guard !secondary.isEmpty else { return }
            for i in lines.indices {
                // Nearest secondary line within 0.3s: verbatim (yrc) line times
                // can differ from the lrc-based translation/romaji by a few ms.
                var best: (delta: TimeInterval, text: String)?
                for (time, text) in secondary {
                    let delta = abs(time - lines[i].time)
                    if best == nil || delta < best!.delta { best = (delta, text) }
                }
                if let best, best.delta < 0.3 {
                    lines[i][keyPath: keyPath] = best.text
                }
            }
        }

        merge(response.ytlrc?.lyric ?? response.tlyric?.lyric, into: \.translation)
        merge(response.yromalrc?.lyric ?? response.romalrc?.lyric, into: \.romaji)

        // Readings are only meaningful for Japanese lyrics: fill the romaji
        // gaps Netease left, annotate the kanji, and drop stray annotations on
        // everything else. Both are done here rather than in the view so a line
        // is analysed once per track instead of once per frame.
        if RomajiTranscriber.isJapanese(lines.map(\.text)) {
            for i in lines.indices {
                if lines[i].romaji == nil {
                    lines[i].romaji = RomajiTranscriber.transcribe(lines[i].text)
                }
                lines[i].furigana = Furigana.segments(for: lines[i].text)
            }
        } else {
            for i in lines.indices {
                lines[i].romaji = nil
            }
        }

        out.lines = lines
        return out
    }

    private static func isInstrumentalMarker(_ text: String) -> Bool {
        text.wholeMatch(of: #/纯音乐\s*[,，]\s*请您?欣赏。?/#) != nil
    }

    private static func instrumentalCredits(in texts: [String], metadata: [String]) -> ParsedLyrics.Instrumental? {
        guard texts.contains(where: isInstrumentalMarker) else { return nil }
        var composers: [String] = []
        func include(_ role: String, _ name: String) {
            if role == "作曲", !name.isEmpty, name != "无", !composers.contains(name) {
                composers.append(name)
            }
        }
        for text in texts where !text.isEmpty && !isInstrumentalMarker(text) {
            guard let (role, name) = credit(in: text) else { return nil }
            include(role, name)
        }
        // NetEase also places credits in JSON lines, outside the timed body.
        struct CreditLine: Decodable {
            struct Part: Decodable { let tx: String }
            let c: [Part]
        }
        for body in metadata {
            for line in body.split(whereSeparator: \.isNewline) where line.first == "{" {
                guard let data = try? JSONDecoder().decode(CreditLine.self, from: Data(line.utf8)),
                      let (role, name) = credit(in: data.c.map(\.tx).joined()) else { continue }
                include(role, name)
            }
        }
        return .init(composer: composers.isEmpty ? nil : composers.joined(separator: " / "))
    }

    private static func credit(in text: String) -> (role: String, name: String)? {
        guard let match = text.wholeMatch(of: #/(作曲|作词|编曲|制作人|演奏|指挥|混音|录音|母带)\s*[:：]\s*(.*)/#)
        else { return nil }
        return (String(match.1), String(match.2).trimmingCharacters(in: .whitespaces))
    }
}
