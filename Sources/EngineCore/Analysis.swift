import Foundation

public struct SignalEvent: Codable, Equatable {
    public enum Kind: String, Codable { case silence, black }
    public let kind: Kind
    public let start: Double
    public let end: Double
}

public struct SignalReport: Codable, Equatable {
    public let source: String
    public let duration: Double
    public let silence: [SignalEvent]
    public let black: [SignalEvent]
    public let silenceFloorDB: Double
    public let minimumInterval: Double
}

public enum Analysis {
    public static func signals(_ source: URL, minimum: Double = 0.25, floor: Double = -45,
                               control: RenderControl = RenderControl()) throws -> SignalReport {
        guard (0.02...5).contains(minimum), (-90 ... -10).contains(floor),
              MediaTools.extensions.contains(source.pathExtension.lowercased()) else {
            throw StudioError.invalid("Select supported media and valid analysis thresholds.")
        }
        let metadata = try MediaTools.probe(source, monitor: control)
        guard let duration = metadata.duration, duration.isFinite, duration > 0 else {
            throw StudioError.invalid("Signal analysis requires timed media.")
        }
        let options = ["-nostdin", "-hide_banner", "-nostats", "-v", "info", "-protocol_whitelist", "file,pipe",
                       "-format_whitelist", MediaTools.demuxers, "-i", source.path]
        let silence: [SignalEvent]
        if metadata.audio != nil {
            let report = try MediaTools.run("ffmpeg", options + ["-map", "0:a:0", "-vn",
                "-af", "silencedetect=noise=\(floor)dB:d=\(minimum)", "-f", "null", "-"], monitor: control)
            silence = audioEvents(String(decoding: report, as: UTF8.self), duration: duration)
        } else { silence = [] }

        let black: [SignalEvent]
        if metadata.video != nil {
            let report = try MediaTools.run("ffmpeg", options + ["-map", "0:V:0", "-an",
                "-vf", "blackdetect=d=\(minimum):pic_th=0.98", "-f", "null", "-"], monitor: control)
            black = matches(#"black_start:([0-9.]+)\s+black_end:([0-9.]+)"#, in: String(decoding: report, as: UTF8.self))
                .compactMap { parts in
                    guard let start = Double(parts[0]), let end = Double(parts[1]), end > start else { return nil }
                    return SignalEvent(kind: .black, start: start, end: end)
                }
        } else { black = [] }
        return SignalReport(source: source.lastPathComponent, duration: duration, silence: silence, black: black,
                            silenceFloorDB: floor, minimumInterval: minimum)
    }

    private static func audioEvents(_ output: String, duration: Double) -> [SignalEvent] {
        let events = matches(#"silence_(start|end):\s*([0-9.]+)"#, in: output)
        var start: Double?
        var result: [SignalEvent] = []
        for event in events {
            guard let time = Double(event[1]) else { continue }
            if event[0] == "start" { start = time }
            else if let begin = start, time > begin {
                result.append(SignalEvent(kind: .silence, start: begin, end: time))
                start = nil
            }
        }
        if let start, duration > start { result.append(SignalEvent(kind: .silence, start: start, end: duration)) }
        return result
    }

    private static func matches(_ pattern: String, in source: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).map { match in
            (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: source).map { String(source[$0]) } }
        }
    }
}
