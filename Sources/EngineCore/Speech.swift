import Foundation

public struct SpeechSegment: Codable, Equatable {
    public var startMilliseconds: Int
    public var endMilliseconds: Int
    public var text: String

    public init(startMilliseconds: Int, endMilliseconds: Int, text: String) {
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
    }
}

public struct Transcript: Codable, Equatable {
    public var sourceSHA256: String
    public var modelSHA256: String
    public var binarySHA256: String
    public var language: String
    public var segments: [SpeechSegment]

    public init(sourceSHA256: String, modelSHA256: String, binarySHA256: String, language: String, segments: [SpeechSegment]) {
        self.sourceSHA256 = sourceSHA256; self.modelSHA256 = modelSHA256; self.binarySHA256 = binarySHA256
        self.language = language; self.segments = segments
    }

    public func matches(_ text: String) throws -> [SpeechSegment] {
        let query = Self.words(text)
        guard !query.isEmpty, query.count <= 30 else {
            throw StudioError.invalid("Search for between one and 30 words.")
        }
        let words = segments.enumerated().flatMap { index, segment in
            Self.words(segment.text).map { (word: $0, segment: index) }
        }
        guard words.count >= query.count else { return [] }
        var results: [SpeechSegment] = []
        var seen = Set<String>()
        for index in 0...(words.count - query.count) where words[index].word == query[0] {
            let range = index..<(index + query.count)
            if zip(range, query).allSatisfy({ words[$0.0].word == $0.1 }) {
                let first = words[index].segment, last = words[range.upperBound - 1].segment
                let key = "\(first):\(last)"
                if seen.insert(key).inserted {
                    results.append(SpeechSegment(startMilliseconds: segments[first].startMilliseconds,
                                                 endMilliseconds: segments[last].endMilliseconds,
                                                 text: segments[first...last].map(\.text).joined(separator: " ")))
                }
            }
        }
        return results
    }

    public func captionEdits(in sequence: Sequence, from clipID: UUID, to trackID: UUID) throws -> [Edit] {
        guard let clip = sequence.clips.first(where: { $0.id == clipID }),
              clip.asset == sourceSHA256, clip.playbackRate > 0,
              sequence.tracks.contains(where: { $0.id == clip.track && $0.role == .audio }),
              sequence.tracks.contains(where: { $0.id == trackID && $0.role == .caption && !$0.locked }) else {
            throw StudioError.invalid("Choose the transcribed audio clip and an unlocked caption track.")
        }
        let rate = sequence.rate.value
        let lower = clip.source
        let upper = clip.source + Double(clip.duration) * clip.playbackRate / rate
        var result: [Edit] = []
        var cursor = clip.start
        for segment in segments.sorted(by: { $0.startMilliseconds < $1.startMilliseconds }) {
            let first = max(lower, Double(segment.startMilliseconds) / 1000)
            let last = min(upper, Double(segment.endMilliseconds) / 1000)
            guard last > first else { continue }
            let from = max(cursor, clip.start + Int(((first - lower) * rate / clip.playbackRate).rounded()))
            let to = min(clip.end, clip.start + Int(((last - lower) * rate / clip.playbackRate).rounded()))
            let tokens = segment.text.split(whereSeparator: \.isWhitespace)
            guard to > from, !tokens.isEmpty else { continue }
            // Segment timestamps are model observations. The breaks inside a
            // segment are proportional estimates and remain editable.
            var boundaries = [0]
            for step in stride(from: 7, to: tokens.count, by: 7) { boundaries.append(step) }
            boundaries.append(tokens.count)
            for (begin, finish) in zip(boundaries, boundaries.dropFirst()) {
                let left = from + (to - from) * begin / tokens.count
                let right = from + (to - from) * finish / tokens.count
                if right > left {
                    let caption = Clip(track: trackID, text: tokens[begin..<finish].joined(separator: " "),
                                       start: left, duration: right - left)
                    result.append(.insert(sequence.id, caption))
                }
            }
            cursor = to
        }
        guard !result.isEmpty else { throw StudioError.invalid("No transcript segments overlap the chosen audio range.") }
        return result
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
            .map { $0.replacingOccurrences(of: "’", with: "'") }
    }
}

public enum Speech {
    private struct WhisperOutput: Decodable {
        struct Entry: Decodable {
            struct Offsets: Decodable { let from: Int; let to: Int }
            let offsets: Offsets
            let text: String
        }
        let transcription: [Entry]
    }

    public static func transcribe(_ source: URL, executable: URL, model: URL, language: String = "en",
                                  control: RenderControl = RenderControl()) throws -> Transcript {
        guard MediaTools.extensions.contains(source.pathExtension.lowercased()),
              (2...3).contains(language.count),
              language.allSatisfy({ $0.isASCII && $0.isLowercase }),
              FileManager.default.isExecutableFile(atPath: executable.path),
              try model.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw StudioError.invalid("Supply approved media, a local Whisper executable and model, and a language code.")
        }
        let input = try MediaTools.probe(source, monitor: control)
        guard input.audio != nil, let duration = input.duration, (0.25...1800).contains(duration) else {
            throw StudioError.invalid("Transcribe one timed audio range from 0.25 seconds up to 30 minutes.")
        }
        let stage = URL.temporaryDirectory.appendingPathComponent("video-engine-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let wave = stage.appendingPathComponent("speech.wav")
        try MediaTools.run("ffmpeg", ["-v", "error", "-nostdin", "-protocol_whitelist", "file,pipe", "-format_whitelist",
                                     MediaTools.demuxers, "-i", source.path, "-map", "0:a:0", "-ar", "16000", "-ac", "1",
                                     "-c:a", "pcm_s16le", wave.path], monitor: control)
        let result = stage.appendingPathComponent("transcript")
        try MediaTools.run(executable, ["-m", model.path, "-f", wave.path, "-l", language, "-t", "4",
                                        "-oj", "-of", result.path, "-np", "-ng"], cwd: stage, monitor: control)
        let data = try Data(contentsOf: result.appendingPathExtension("json"))
        let output = try StudioJSON.decode(WhisperOutput.self, from: data)
        let expected = Int((duration * 1000).rounded(.up))
        var segments: [SpeechSegment] = []
        for part in output.transcription {
            let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard part.offsets.from >= 0, part.offsets.to > part.offsets.from,
                  part.offsets.from < expected, !text.isEmpty else { continue }
            segments.append(SpeechSegment(startMilliseconds: part.offsets.from,
                                          endMilliseconds: min(part.offsets.to, expected), text: text))
        }
        segments.sort { $0.startMilliseconds < $1.startMilliseconds }
        return Transcript(sourceSHA256: try MediaTools.sha256(source), modelSHA256: try MediaTools.sha256(model),
                          binarySHA256: try MediaTools.sha256(executable), language: language, segments: segments)
    }
}
