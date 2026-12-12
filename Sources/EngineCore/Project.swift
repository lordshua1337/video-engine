import Foundation

public enum StudioError: LocalizedError {
    case invalid(String)
    case conflict(String)
    case io(String)
    case canceled

    public var errorDescription: String? {
        switch self {
        case let .invalid(reason), let .conflict(reason), let .io(reason): return reason
        case .canceled: return "The operation was canceled."
        }
    }
}

public struct Rate: Codable, Equatable {
    public var numerator: Int
    public var denominator: Int
    public static let fps25 = Rate(25)

    public init(_ numerator: Int, _ denominator: Int = 1) {
        self.numerator = numerator
        self.denominator = denominator
    }

    public var valid: Bool {
        [(24, 1), (25, 1), (30, 1), (48, 1), (50, 1), (60, 1),
         (24_000, 1001), (30_000, 1001), (60_000, 1001)].contains {
            $0.0 == numerator && $0.1 == denominator
         }
    }
    public var value: Double { Double(numerator) / Double(denominator) }
    public var expression: String { "\(numerator)/\(denominator)" }
    public func seconds(_ frame: Int) -> Double { Double(frame) / value }
    public func samples(_ frame: Int, sampleRate: Int = 48_000) -> Int {
        Int(Int64(frame) * Int64(sampleRate) * Int64(denominator) / Int64(numerator))
    }
}

public struct Canvas: Codable, Equatable {
    public var width: Int
    public var height: Int
    public init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    public var valid: Bool {
        (64...8192).contains(width) && (64...8192).contains(height) &&
        width.isMultiple(of: 2) && height.isMultiple(of: 2)
    }
    public static let landscape = Canvas(1920, 1080)
    public static let portrait = Canvas(1080, 1920)
}

public struct Rect: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(_ x: Double = 0, _ y: Double = 0, _ width: Double = 1, _ height: Double = 1) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public static let full = Rect()
    public var valid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && x >= 0 && y >= 0 &&
            width >= 0.02 && height >= 0.02 && x + width <= 1.000001 && y + height <= 1.000001
    }
}

public enum Role: String, Codable, CaseIterable { case video, audio, caption }
public enum Fill: String, Codable, CaseIterable { case contain, cover }
public enum AssetKind: String, Codable { case video, audio, image }
public enum AssetOrigin: String, Codable, CaseIterable { case captured, imported, generated, simulation }

public struct Asset: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var file: String
    public var kind: AssetKind
    public var origin: AssetOrigin
    public var duration: Double?
    public var hasVideo: Bool
    public var hasAudio: Bool
    public var width: Int?
    public var height: Int?
    public var bytes: Int64
    public var credit: String

    public init(id: String, name: String, file: String, kind: AssetKind, origin: AssetOrigin,
                duration: Double?, hasVideo: Bool, hasAudio: Bool, width: Int?, height: Int?, bytes: Int64, credit: String) {
        self.id = id; self.name = name; self.file = file; self.kind = kind; self.origin = origin
        self.duration = duration; self.hasVideo = hasVideo; self.hasAudio = hasAudio
        self.width = width; self.height = height; self.bytes = bytes; self.credit = credit
    }
}

public struct Track: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var role: Role
    public var locked: Bool
    public var enabled: Bool
    public init(_ name: String, _ role: Role, id: UUID = UUID(), locked: Bool = false, enabled: Bool = true) {
        self.id = id; self.name = name; self.role = role; self.locked = locked; self.enabled = enabled
    }
}

public struct Appearance: Codable, Equatable {
    public var frame: Rect = .full
    public var crop: Rect = .full
    public var fit: Fill = .contain
    public var opacity: Double = 1
    public var brightness: Double = 0
    public var contrast: Double = 1
    public var saturation: Double = 1
    public var fadeIn: Int = 0
    public var fadeOut: Int = 0
    public init() {}

    func valid(duration: Int) -> Bool {
        frame.valid && crop.valid && (0...1).contains(opacity) &&
        (-1...1).contains(brightness) && (0.05...3).contains(contrast) &&
        (0...3).contains(saturation) && fadeIn >= 0 && fadeOut >= 0 &&
        fadeIn <= duration && fadeOut <= duration && fadeIn <= duration - fadeOut
    }
}

public struct Clip: Codable, Equatable, Identifiable {
    public var id: UUID
    public var track: UUID
    public var asset: String?
    public var text: String?
    public var start: Int
    public var duration: Int
    public var source: Double
    public var playbackRate: Double
    public var gain: Double
    public var appearance: Appearance
    public var link: UUID?
    public var motion: [MotionChannel]?
    public var reelFace: Rect?

    public init(id: UUID = UUID(), track: UUID, asset: String? = nil, text: String? = nil,
                start: Int, duration: Int, source: Double = 0, playbackRate: Double = 1,
                gain: Double = 1, appearance: Appearance = Appearance(), link: UUID? = nil, motion: [MotionChannel]? = nil, reelFace: Rect? = nil) {
        self.id = id; self.track = track; self.asset = asset; self.text = text
        self.start = start; self.duration = duration; self.source = source
        self.playbackRate = playbackRate; self.gain = gain; self.appearance = appearance; self.link = link; self.motion = motion; self.reelFace = reelFace
    }

    public var end: Int { start + duration }
}

public struct Marker: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable, CaseIterable { case cue, chapter, note, question }
    public var id: UUID
    public var frame: Int
    public var name: String
    public var kind: Kind
    public init(_ name: String, at frame: Int, kind: Kind = .cue, id: UUID = UUID()) {
        self.id = id; self.frame = frame; self.name = name; self.kind = kind
    }
}

public struct Editorial: Codable, Equatable {
    public var brief: String = ""
    public var research: String = ""
    public var script: String = ""
    public var notes: String = ""
    public init() {}
}

public struct Sequence: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var canvas: Canvas
    public var rate: Rate
    public var tracks: [Track]
    public var clips: [Clip]
    public var markers: [Marker]
    public var reel: ReelSettings?

    public init(_ name: String = "Main sequence", canvas: Canvas = .landscape, rate: Rate = .fps25,
                id: UUID = UUID(), tracks: [Track] = [Track("Picture", .video), Track("Graphics", .video),
                                                       Track("Dialogue", .audio), Track("Captions", .caption)]) {
        self.id = id; self.name = name; self.canvas = canvas; self.rate = rate
        self.tracks = tracks; clips = []; markers = []; reel = nil
    }
    public var duration: Int { clips.map(\.end).max() ?? 0 }
}

public struct Project: Codable, Equatable {
    public var schema: Int = 1
    public var id: UUID
    public var name: String
    public var editorial: Editorial
    public var assets: [String: Asset]
    public var sequences: [Sequence]

    public init(_ name: String, id: UUID = UUID(), sequence: Sequence = Sequence()) {
        self.id = id; self.name = name; editorial = Editorial(); assets = [:]; sequences = [sequence]
    }

    public static let frameLimit = 2_592_000

    public func validate() throws {
        guard schema == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 160, !sequences.isEmpty,
              Set(sequences.map(\.id)).count == sequences.count else {
            throw StudioError.invalid("The project identity, schema, or sequence collection is invalid.")
        }
        for (id, asset) in assets {
            let fileParts = asset.file.split(separator: ".", omittingEmptySubsequences: false)
            guard id == asset.id, id.utf8.count == 64, id.allSatisfy({ "0123456789abcdef".contains($0) }),
                  fileParts.count == 2, fileParts[0] == id,
                  !fileParts[1].isEmpty, fileParts[1].count <= 12,
                  fileParts[1].allSatisfy({ "abcdefghijklmnopqrstuvwxyz0123456789".contains($0) }),
                  asset.bytes > 0, (asset.duration ?? 0).isFinite else {
                throw StudioError.invalid("An asset reference is invalid.")
            }
        }
        for shot in sequences {
            let maximumFrames = min(Self.frameLimit, Int(12 * 60 * 60 * (shot.rate.valid ? shot.rate.value : 1)))
            guard !shot.name.isEmpty, shot.name.count <= 160, shot.canvas.valid, shot.rate.valid,
                  shot.tracks.count <= 128, shot.clips.count <= 20_000,
                  Set(shot.tracks.map(\.id)).count == shot.tracks.count,
                  Set(shot.clips.map(\.id)).count == shot.clips.count,
                  Set(shot.markers.map(\.id)).count == shot.markers.count else {
                throw StudioError.invalid("A sequence has an invalid format, identifier, or size.")
            }
            let tracks = Dictionary(uniqueKeysWithValues: shot.tracks.map { ($0.id, $0) })
            for clip in shot.clips {
                guard let track = tracks[clip.track], (0...maximumFrames).contains(clip.start),
                      clip.duration > 0, clip.duration <= maximumFrames - clip.start,
                      clip.source.isFinite, clip.source >= 0, (0.125...8).contains(clip.playbackRate),
                      (0...4).contains(clip.gain), clip.appearance.valid(duration: clip.duration),
                      clip.reelFace.map({ $0.valid && track.role == .video }) ?? true else {
                    throw StudioError.invalid("A clip has invalid timing or controls.")
                }
                if let motion = clip.motion, !motion.isEmpty {
                    guard track.role != .audio, Set(motion.map(\.property)).count == motion.count,
                          motion.allSatisfy({ $0.validate(duration: clip.duration) }) else {
                        throw StudioError.invalid("A clip's motion must use distinct channels and ordered normalized keyframes.")
                    }
                }
                if track.role == .caption {
                    guard let title = clip.text, !title.isEmpty, title.utf8.count <= 4096, clip.asset == nil else {
                        throw StudioError.invalid("A caption needs readable text and no media input.")
                    }
                    continue
                }
                guard clip.text == nil, let id = clip.asset, let asset = assets[id],
                      (track.role == .video ? asset.hasVideo : asset.hasAudio) else {
                    throw StudioError.invalid("A clip references media incompatible with its track.")
                }
                if let duration = asset.duration, asset.kind != .image {
                    let sourceEnd = clip.source + shot.rate.seconds(clip.duration) * clip.playbackRate
                    guard sourceEnd <= duration + min(0.04, shot.rate.seconds(1)) else {
                        throw StudioError.invalid("A clip reaches beyond its available source media.")
                    }
                }
            }
            for track in shot.tracks where track.role != .audio {
                let items = shot.clips.filter { $0.track == track.id }.sorted { $0.start < $1.start }
                guard zip(items, items.dropFirst()).allSatisfy({ $0.0.end <= $0.1.start }) else {
                    throw StudioError.invalid("Clips overlap on the same picture or caption track. Use a separate layer.")
                }
            }
            guard shot.markers.allSatisfy({ (0...maximumFrames).contains($0.frame) && !$0.name.isEmpty }) else {
                throw StudioError.invalid("A sequence marker is invalid.")
            }
        }
    }
}
