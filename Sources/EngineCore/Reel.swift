import Foundation

public struct ReelSettings: Codable, Equatable {
    public var presenterTrack: UUID
    public var foregroundTrack: UUID

    public init(presenterTrack: UUID, foregroundTrack: UUID) {
        self.presenterTrack = presenterTrack
        self.foregroundTrack = foregroundTrack
    }
}

public struct ReelReview: Codable {
    public struct Crossing: Codable {
        public let startFrame: Int
        public let endFrame: Int
        public let clip: UUID
    }

    public let durationFrames: Int
    public let maxPresenterFraction: Double
    public let longestUncoveredSeconds: Double
    public let crossings: [Crossing]
}

extension Rect {
    // Share the renderer's even-pixel placement before clip-relative motion.
    func pixelFrame(on canvas: Canvas) -> CGRect {
        let w = Double(canvas.width), h = Double(canvas.height)
        func even(_ value: Double) -> Int { Int(value.rounded()) / 2 * 2 }
        return CGRect(x: even(x * w), y: even(y * h),
                      width: max(2, even(width * w)), height: max(2, even(height * h)))
    }
}

public enum Reels {
    static let captionBand = Rect(0.075, 0.755, 0.79, 0.09)

    public static func check(_ sequence: Sequence, snapshot: Snapshot, store: Store,
                             control: RenderControl = RenderControl()) throws -> ReelReview {
        try snapshot.project.validate()
        guard let settings = sequence.reel else {
            throw StudioError.invalid("Set the presenter and foreground tracks for this Reel first.")
        }
        let tracks = sequence.tracks.filter(\.enabled)
        let presenter = tracks.firstIndex { $0.id == settings.presenterTrack && $0.role == .video }
        let foreground = tracks.firstIndex { $0.id == settings.foregroundTrack && $0.role == .video }
        guard sequence.canvas == .portrait, let presenter, let foreground, foreground > presenter, tracks.dropFirst(foreground + 1).allSatisfy({ $0.role != .video }) else {
            throw StudioError.invalid("Use a 1080 × 1920 sequence with the enabled foreground video track above the presenter.")
        }

        func clips(on track: UUID) -> [Clip] {
            sequence.clips.filter { $0.track == track }.sorted { $0.start < $1.start }
        }
        let host = clips(on: settings.presenterTrack)
        let cover = clips(on: settings.foregroundTrack)
        guard let master = host.first?.asset,
              host.allSatisfy({ $0.asset == master && $0.reelFace != nil && $0.appearance.fit == .cover }),
              host.first?.start == 0, host.last?.end == sequence.duration,
              zip(host, host.dropFirst()).allSatisfy({ $0.end == $1.start }) else {
            throw StudioError.invalid("Use one uninterrupted presenter master and map the face in every presenter clip.")
        }
        let otherPictures = Set(tracks.filter { $0.role == .video && $0.id != settings.presenterTrack }.map(\.id))
        guard sequence.clips.allSatisfy({ $0.asset != master || !otherPictures.contains($0.track) }) else {
            throw StudioError.invalid("The Reel uses the presenter source on another picture track.")
        }
        let captionTracks = Set(tracks.filter { $0.role == .caption }.map(\.id))
        let captions = sequence.clips.filter { captionTracks.contains($0.track) }.sorted { $0.start < $1.start }
        guard !captions.isEmpty, captions.allSatisfy({
            $0.appearance == Appearance() && ($0.motion?.isEmpty ?? true)
        }), zip(captions, captions.dropFirst()).allSatisfy({ $0.end <= $1.start }) else {
            throw StudioError.invalid("Use a single caption at a time with default placement and motion. The Reel renderer places captions in the safe area.")
        }
        // Full coverage has to come from verified opaque pixels. Alpha assets can
        // still be used elsewhere in the edit, but cannot qualify a face crossing.
        for id in Set(cover.compactMap(\.asset)) {
            try control.check()
            guard let asset = snapshot.project.assets[id], asset.kind == .video else {
                throw StudioError.invalid("The Reel foreground track needs moving video.")
            }
            let file = try store.media(for: asset)
            let stream = try MediaTools.probe(file, monitor: control).video
            let opaqueFormats = ["yuv420p", "yuv422p", "yuv444p", "yuvj420p", "nv12", "yuv420p10le", "yuv422p10le"]
            guard try MediaTools.sha256(file) == id,
                  let stream, let format = stream.pix_fmt, opaqueFormats.contains(format),
                  stream.side_data_list?.contains(where: { ($0.rotation ?? 0) != 0 }) != true else {
                throw StudioError.invalid("For a verified foreground crossing, use an unchanged opaque video plate without rotation.")
            }
        }
        guard cover.allSatisfy({ $0.appearance.fit == .cover }) else {
            throw StudioError.invalid("Fill the foreground clip's frame so transparent padding cannot count as a crossing.")
        }
        return try measure(sequence, host: host, cover: cover, captions: captions, control: control)
    }

    private static func measure(_ sequence: Sequence, host: [Clip], cover: [Clip], captions: [Clip],
                                control: RenderControl) throws -> ReelReview {
        let canvas = sequence.canvas, rate = sequence.rate
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        let captionBox = captionBand.pixelFrame(on: canvas)
        var hostIndex = 0, coverIndex = 0, captionIndex = 0
        var start: Int?
        var crossingClip: Clip?
        var firstCoveredFace: CGRect?
        var lastCoveredFace: CGRect?
        var crossings: [ReelReview.Crossing] = []
        var lastCrossingEnd = 0
        var largest = 0.0, longest = 0.0

        func closeCrossing(at end: Int) throws {
            guard let first = start, let clip = crossingClip,
                  let firstFace = firstCoveredFace, let lastFace = lastCoveredFace else { return }
            let frames = end - first
            guard (frames * rate.denominator) >= rate.numerator,
                  (frames * rate.denominator) <= 2 * rate.numerator else {
                throw StudioError.invalid("Foreground face coverage at frame \(first) must last 1–2 seconds.")
            }
            guard first > clip.start, end < clip.end, let motion = clip.motion,
                  motion.contains(where: { channel in
                      channel.property != .opacity && Set(channel.points.map(\.value)).count > 1
                  }),
                  !positioned(clip, frame: first - 1, canvas: canvas).insetBy(dx: 1, dy: 1).contains(firstFace),
                  !positioned(clip, frame: end, canvas: canvas).insetBy(dx: 1, dy: 1).contains(lastFace) else {
                throw StudioError.invalid("Foreground at frame \(first) must move across the face and move away within the same shot.")
            }
            let uncovered = first - lastCrossingEnd
            longest = max(longest, rate.seconds(uncovered))
            guard uncovered * rate.denominator <= 5 * rate.numerator else {
                throw StudioError.invalid("Presenter is unobstructed for more than 5 seconds before frame \(first).")
            }
            crossings.append(.init(startFrame: first, endFrame: end, clip: clip.id))
            lastCrossingEnd = end
        }

        for frame in 0..<sequence.duration {
            if frame.isMultiple(of: 256) { try control.check() }
            while frame >= host[hostIndex].end { hostIndex += 1 }
            let presenter = host[hostIndex]
            let placement = positioned(presenter, frame: frame, canvas: canvas)
            let fraction = placement.width * placement.height / (bounds.width * bounds.height)
            largest = max(largest, fraction)
            guard fraction <= 0.5 else {
                throw StudioError.invalid("Presenter occupies more than 50% of the Reel at frame \(frame).")
            }
            guard bounds.contains(placement), fullyOpaque(presenter, frame: frame) else {
                throw StudioError.invalid("The presenter layer must stay on the canvas at full opacity at frame \(frame).")
            }
            let relative = presenter.reelFace!
            let face = CGRect(x: placement.minX + placement.width * relative.x,
                              y: placement.minY + placement.height * relative.y,
                              width: placement.width * relative.width, height: placement.height * relative.height)
            while captionIndex < captions.count && captions[captionIndex].end <= frame { captionIndex += 1 }
            if captionIndex < captions.count && captions[captionIndex].start <= frame && face.intersects(captionBox) {
                throw StudioError.invalid("The Reel caption area intersects the marked face at frame \(frame).")
            }
            while coverIndex < cover.count && cover[coverIndex].end <= frame { coverIndex += 1 }
            var current: Clip?
            if coverIndex < cover.count {
                let candidate = cover[coverIndex]
                if candidate.start <= frame, fullyOpaque(candidate, frame: frame),
                   positioned(candidate, frame: frame, canvas: canvas).insetBy(dx: 1, dy: 1).contains(face) {
                    current = candidate
                }
            }
            if current?.id != crossingClip?.id {
                try closeCrossing(at: frame)
                crossingClip = current
                start = current == nil ? nil : frame
                firstCoveredFace = current == nil ? nil : face
            }
            lastCoveredFace = current == nil ? nil : face
        }
        try closeCrossing(at: sequence.duration)
        let tail = sequence.duration - lastCrossingEnd
        guard tail * rate.denominator <= 5 * rate.numerator else {
            throw StudioError.invalid("The presenter is unobstructed for more than 5 seconds at the end of the Reel.")
        }
        return ReelReview(durationFrames: sequence.duration, maxPresenterFraction: largest,
                          longestUncoveredSeconds: max(longest, rate.seconds(tail)), crossings: crossings)
    }

    private static func positioned(_ clip: Clip, frame: Int, canvas: Canvas) -> CGRect {
        let local = Double(frame - clip.start)
        func offset(_ property: MotionProperty) -> Double {
            clip.motion?.first { $0.property == property }?.sample(at: local) ?? 0
        }
        return clip.appearance.frame.pixelFrame(on: canvas)
            .offsetBy(dx: floor(offset(.offsetX) * Double(canvas.width)),
                      dy: floor(offset(.offsetY) * Double(canvas.height)))
    }

    private static func fullyOpaque(_ clip: Clip, frame: Int) -> Bool {
        let local = frame - clip.start
        let motion = clip.motion?.first { $0.property == .opacity }?.sample(at: Double(local)) ?? 1
        return clip.appearance.opacity == 1 && motion == 1 && local >= clip.appearance.fadeIn
            && clip.duration - local >= clip.appearance.fadeOut
    }
}
